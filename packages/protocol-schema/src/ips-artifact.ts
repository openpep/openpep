// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: Apache-2.0

import { readFileSync } from "node:fs";
import { lstat, readFile, readdir } from "node:fs/promises";
import { join } from "node:path";
import { sha256Hex } from "./canonical.js";
import { ProtocolValidationError, validationError } from "./errors.js";
import { createProtocolAjv, schemaIssues } from "./schema-validation.js";

/** IPS 2.0.1 section codes stored by the app; the first three are always present. */
export const ipsSectionCodes = [
  "11450-4", "48765-2", "10160-0", "11348-0", "8716-3", "30954-2", "47519-4",
  "11369-6", "29762-2",
] as const;
export const requiredIpsSectionCodes = ["11450-4", "48765-2", "10160-0"] as const;

export interface IpsValidationItem {
  readonly schema: "openpep/ips-validation@1";
  readonly type: "item";
  readonly version: string;
  readonly item_key: string;
  readonly section: string;
  readonly resource?: string;
  readonly narrative_only?: true;
  readonly decision: "accepted";
  readonly validated_by: string;
  readonly validated_at: string;
  readonly evidence: {
    readonly source_id: string;
    readonly path: string;
    readonly file_sha256: string;
  };
  readonly proposed_by?: { readonly model: string; readonly prompt_version?: string };
  readonly terminology?: {
    readonly system: string;
    readonly version: string;
    readonly code: string;
    readonly display: string;
    readonly mapping: string;
    readonly probability?: number;
  };
}

export interface IpsValidationPublished {
  readonly schema: "openpep/ips-validation@1";
  readonly type: "published";
  readonly version: string;
  readonly sha256: string;
  readonly previous_sha256?: string;
  readonly log_sha256: string;
  readonly published_at: string;
  readonly published_by: string;
  readonly composition_identifier: string;
}

export type IpsValidationRecord = IpsValidationItem | IpsValidationPublished;

/** What a stored Bundle declares about itself, for binding against the log. */
export interface IpsBundleHeader {
  readonly compositionIdentifier: string;
  readonly replaces: string | null;
  readonly timestamp: string;
  readonly fullUrls: ReadonlySet<string>;
  readonly practitioners: ReadonlySet<string>;
}

export interface IpsArtifactVerification {
  readonly versions: readonly string[];
  readonly records: readonly IpsValidationRecord[];
}

const ajv = createProtocolAjv();
const validateRecordSchema = ajv.compile<IpsValidationRecord>(schema("ips-validation.schema.json"));
const validateBundleSchema = ajv.compile(schema("ips-bundle.schema.json"));
const validateCompositionSchema = ajv.getSchema(
  "https://openpep.org/schemas/v1/ips-bundle.schema.json#/$defs/composition",
)!;
const maximumVersionBytes = 16 * 1024 * 1024;
const maximumLogBytes = 64 * 1024 * 1024;

function schema(name: string): object {
  return JSON.parse(readFileSync(new URL(`../../schemas/v1/${name}`, import.meta.url), "utf8")) as object;
}

/**
 * Structural checks of a stored IPS version: document Bundle, Composition first with the
 * IPS 2.0.1 Composition profile, section codes from the table with the three required ones,
 * a single `replaces` relation, no Provenance or DocumentReference, and resolvable references.
 * It is not an HL7 FHIR or IPS conformance validation.
 */
export function validateIpsBundle(bytes: Uint8Array, source = "<memory>"): IpsBundleHeader {
  let parsed: unknown;
  try {
    parsed = JSON.parse(Buffer.from(bytes).toString("utf8"));
  } catch {
    throw validationError(source, "/", "ips.bundle_json", "a versão do IPS não é JSON válido");
  }
  if (!validateBundleSchema(parsed)) {
    throw new ProtocolValidationError(schemaIssues(source, validateBundleSchema.errors ?? []));
  }
  const first = (parsed as { entry: { resource: unknown }[] }).entry[0]!.resource;
  if (!validateCompositionSchema(first)) {
    throw new ProtocolValidationError(schemaIssues(source, validateCompositionSchema.errors ?? [])
      .map((issue) => ({ ...issue, path: `/entry/0/resource${issue.path === "/" ? "" : issue.path}` })));
  }
  const bundle = parsed as {
    readonly timestamp: string;
    readonly entry: readonly { readonly fullUrl: string; readonly resource: Record<string, unknown> }[];
  };
  const composition = bundle.entry[0]!.resource as {
    readonly identifier: { readonly value: string };
    readonly relatesTo?: readonly { readonly targetIdentifier: { readonly value: string } }[];
    readonly section: readonly Record<string, unknown>[];
  };
  const fullUrls = new Set(bundle.entry.map((entry) => entry.fullUrl));
  if (fullUrls.size !== bundle.entry.length) {
    throw validationError(source, "/entry", "ips.duplicate_full_url", "o Bundle repete um fullUrl");
  }
  if (bundle.entry[0]!.fullUrl !== composition.identifier.value) {
    throw validationError(source, "/entry/0/fullUrl", "ips.composition_identifier",
      "o identificador da Composition diverge do seu fullUrl");
  }
  const codes = composition.section.map((section) =>
    ((section.code as { coding: { code: string }[] }).coding[0]!.code)
  );
  if (new Set(codes).size !== codes.length ||
      requiredIpsSectionCodes.some((code) => !codes.includes(code))) {
    throw validationError(source, "/entry/0/resource/section", "ips.required_sections",
      "as seções obrigatórias do IPS devem aparecer uma vez cada");
  }
  composition.section.forEach((section, index) => {
    const entries = section.entry;
    if (Array.isArray(entries) ? entries.length === 0 || "emptyReason" in section : false) {
      throw validationError(source, `/entry/0/resource/section/${index}`, "ips.section_entries",
        "uma seção com itens não pode declarar emptyReason, nem lista vazia");
    }
  });
  const references: string[] = [];
  collectReferences(bundle, references);
  for (const reference of references) {
    if (!fullUrls.has(reference)) {
      throw validationError(source, "/entry", "ips.dangling_reference", "uma referência não aponta para o Bundle");
    }
  }
  const practitioners = new Set<string>();
  for (const entry of bundle.entry) {
    if (entry.resource.resourceType !== "Practitioner") continue;
    const name = (entry.resource.name as { text?: unknown }[] | undefined)?.[0]?.text;
    if (typeof name === "string") practitioners.add(name);
  }
  return {
    compositionIdentifier: composition.identifier.value,
    replaces: composition.relatesTo?.[0]?.targetIdentifier.value ?? null,
    timestamp: bundle.timestamp,
    fullUrls,
    practitioners,
  };
}

function collectReferences(value: unknown, references: string[]): void {
  if (Array.isArray(value)) {
    for (const member of value) collectReferences(member, references);
  } else if (typeof value === "object" && value !== null) {
    for (const [key, member] of Object.entries(value)) {
      if (key === "reference" && typeof member === "string") references.push(member);
      else collectReferences(member, references);
    }
  }
}

/** One line of `ips/validations.ndjson`, in the app's exact encoding: sorted keys, no spaces. */
export function validateIpsValidationLine(line: string, source = "<memory>"): IpsValidationRecord {
  let parsed: unknown;
  try {
    parsed = JSON.parse(line);
  } catch {
    throw validationError(source, "/", "ips.validation_json", "a linha de validação do IPS não é JSON válido");
  }
  if (!validateRecordSchema(parsed)) {
    throw new ProtocolValidationError(schemaIssues(source, validateRecordSchema.errors ?? []));
  }
  if (sortedJson(parsed) !== line) {
    throw validationError(source, "/", "ips.validation_encoding",
      "a linha de validação do IPS não está na codificação gravada pelo aplicativo");
  }
  return parsed;
}

function sortedJson(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(sortedJson).join(",")}]`;
  if (typeof value === "object" && value !== null) {
    const record = value as Record<string, unknown>;
    return `{${Object.keys(record).sort().map((key) =>
      `${JSON.stringify(key)}:${sortedJson(record[key])}`
    ).join(",")}}`;
  }
  return JSON.stringify(value);
}

/**
 * Verifies `ips/` against its log: version files named vNNNN.json in sequence, each logged
 * version present with its SHA-256, chained to the previous version and to the preceding log
 * bytes, and bound to its Composition; no unlogged version. A regular `.DS_Store` is ignored.
 */
export async function verifyIpsArtifact(directory: string, source = "ips"): Promise<IpsArtifactVerification> {
  const entries = await managedEntries(directory, source);
  for (const name of entries) {
    if (name !== "versions" && name !== "validations.ndjson") {
      throw validationError(`${source}/${name}`, "/", "ips.unexpected_entry", "a pasta do IPS contém uma entrada desconhecida");
    }
  }
  const versions: string[] = [];
  if (entries.includes("versions")) {
    const versionsPath = join(directory, "versions");
    await requireKind(versionsPath, `${source}/versions`, "directory");
    for (const name of await managedEntries(versionsPath, `${source}/versions`)) {
      if (!/^v(?!0000)[0-9]{4}\.json$/.test(name)) {
        throw validationError(`${source}/versions/${name}`, "/", "ips.unexpected_entry",
          "a pasta de versões contém um arquivo fora do padrão vNNNN.json");
      }
      await requireKind(join(versionsPath, name), `${source}/versions/${name}`, "file");
      versions.push(name);
    }
  }
  const records: IpsValidationRecord[] = [];
  const precedingDigests: string[] = [];
  if (entries.includes("validations.ndjson")) {
    const logPath = join(directory, "validations.ndjson");
    const logSource = `${source}/validations.ndjson`;
    await requireKind(logPath, logSource, "file", maximumLogBytes);
    const bytes = await readFile(logPath);
    if (bytes.length > 0 && bytes[bytes.length - 1] !== 0x0a) {
      throw validationError(logSource, "/", "ips.validations_truncated", "a última linha das validações está incompleta");
    }
    let offset = 0;
    while (offset < bytes.length) {
      const end = bytes.indexOf(0x0a, offset);
      const line = new TextDecoder("utf-8", { fatal: true }).decode(bytes.subarray(offset, end));
      precedingDigests.push(sha256Hex(bytes.subarray(0, offset)));
      records.push(validateIpsValidationLine(line, `${logSource}:${records.length + 1}`));
      offset = end + 1;
    }
  }

  const published: { readonly sha256: string; readonly composition: string }[] = [];
  let pending: IpsValidationItem[] = [];
  for (const [index, record] of records.entries()) {
    const lineSource = `${source}/validations.ndjson:${index + 1}`;
    const expected = `v${String(published.length + 1).padStart(4, "0")}.json`;
    if (record.version !== expected) {
      throw validationError(lineSource, "/version", "ips.chain", "as validações não seguem a sequência de versões");
    }
    if (record.type === "item") {
      if (pending.some((item) => item.item_key === record.item_key)) {
        throw validationError(lineSource, "/item_key", "ips.chain", "um item aparece duas vezes na mesma versão");
      }
      pending.push(record);
      continue;
    }
    const previous = published[published.length - 1];
    if ((record.previous_sha256 ?? null) !== (previous?.sha256 ?? null) ||
        record.log_sha256 !== precedingDigests[index]) {
      throw validationError(lineSource, "/previous_sha256", "ips.chain",
        "a publicação não aponta para a versão e o log anteriores");
    }
    if (!versions.includes(record.version)) {
      throw validationError(`${source}/versions/${record.version}`, "/", "ips.missing_version",
        "uma versão publicada está ausente");
    }
    const versionPath = join(directory, "versions", record.version);
    const versionSource = `${source}/versions/${record.version}`;
    await requireKind(versionPath, versionSource, "file", maximumVersionBytes);
    const bytes = await readFile(versionPath);
    if (sha256Hex(bytes) !== record.sha256) {
      throw validationError(versionSource, "/", "ips.hash_mismatch", "a versão foi alterada depois de publicada");
    }
    const header = validateIpsBundle(bytes, versionSource);
    if (header.compositionIdentifier !== record.composition_identifier ||
        header.timestamp !== record.published_at ||
        header.replaces !== (previous?.composition ?? null) ||
        !header.practitioners.has(record.published_by) ||
        pending.some((item) => item.resource !== undefined && !header.fullUrls.has(item.resource))) {
      throw validationError(versionSource, "/", "ips.binding", "a versão diverge do registro de publicação");
    }
    published.push({ sha256: record.sha256, composition: header.compositionIdentifier });
    pending = [];
  }
  if (pending.length > 0) {
    throw validationError(`${source}/validations.ndjson`, "/", "ips.chain", "há itens validados sem a publicação da versão");
  }
  const unrecorded = versions.filter((name) =>
    !records.some((record) => record.type === "published" && record.version === name)
  );
  if (unrecorded.length > 0) {
    throw validationError(`${source}/versions/${unrecorded[0]}`, "/", "ips.unrecorded_version",
      "há uma versão sem registro de publicação");
  }
  return { versions: versions.sort(), records };
}

async function managedEntries(directory: string, source: string): Promise<string[]> {
  const names: string[] = [];
  for (const entry of await readdir(directory, { withFileTypes: true })) {
    // Same rule as the app: a regular Finder .DS_Store is ignored.
    if (entry.name === ".DS_Store" && entry.isFile()) continue;
    if (entry.isSymbolicLink()) {
      throw validationError(`${source}/${entry.name}`, "/", "filesystem.symlink", "o IPS não pode conter link simbólico");
    }
    names.push(entry.name);
  }
  return names.sort();
}

async function requireKind(path: string, source: string, kind: "file" | "directory", maximum?: number): Promise<void> {
  const metadata = await lstat(path);
  const ok = kind === "file" ? metadata.isFile() : metadata.isDirectory();
  if (!ok || metadata.isSymbolicLink()) {
    throw validationError(source, "/", kind === "file" ? "filesystem.regular_file" : "filesystem.directory",
      kind === "file" ? "era esperado um arquivo regular" : "era esperado um diretório");
  }
  if (maximum !== undefined && metadata.size > maximum) {
    throw validationError(source, "/", "ips.size", "o arquivo do IPS excede o limite de tamanho");
  }
}
