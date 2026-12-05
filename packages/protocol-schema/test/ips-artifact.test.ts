// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: Apache-2.0

import assert from "node:assert/strict";
import { cp, mkdtemp, readFile, rm, writeFile, mkdir, symlink } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import {
  ProtocolValidationError,
  validateIpsBundle,
  validateIpsValidationLine,
  verifyIpsArtifact,
} from "../src/index.js";

// Written byte for byte by the macOS app (PatientIPSArtifactTests).
const fixture = new URL("../../../../fixtures/ips-artifact-v1/valid/ips/", import.meta.url);

function rejects(action: () => unknown, rule: string): void {
  assert.throws(action, (error: unknown) =>
    error instanceof ProtocolValidationError && error.issues.some((issue) => issue.rule === rule), rule);
}

async function rejectsAsync(action: () => Promise<unknown>, rule: string): Promise<void> {
  await assert.rejects(action, (error: unknown) =>
    error instanceof ProtocolValidationError && error.issues.some((issue) => issue.rule === rule), rule);
}

test("reads both versions written by the macOS app and binds them to the log", async () => {
  const v1 = validateIpsBundle(await readFile(new URL("versions/v0001.json", fixture)));
  const v2 = validateIpsBundle(await readFile(new URL("versions/v0002.json", fixture)));
  assert.equal(v1.replaces, null);
  assert.equal(v2.replaces, v1.compositionIdentifier);
  assert.ok(v2.practitioners.has("Dra. Sintética"));
  const result = await verifyIpsArtifact(new URL(".", fixture).pathname);
  assert.deepEqual(result.versions, ["v0001.json", "v0002.json"]);
  assert.deepEqual(result.records.map((record) => record.type),
    ["item", "published", "item", "item", "item", "item", "published"]);
  // The fixture covers a decision coding with its probability and a narrative-only item.
  assert.ok(result.records.some((record) => record.type === "item" && record.terminology?.probability === 0.8));
  assert.ok(result.records.some((record) => record.type === "item" && record.narrative_only === true));
});

test("rejects Bundle shapes outside the stored IPS", async () => {
  const golden = JSON.parse(await readFile(new URL("versions/v0002.json", fixture), "utf8")) as {
    entry: { fullUrl: string; resource: Record<string, unknown> }[];
    [key: string]: unknown;
  };
  const variant = (change: (bundle: typeof golden) => void): Buffer => {
    const copy = structuredClone(golden);
    change(copy);
    return Buffer.from(JSON.stringify(copy));
  };
  const composition = (bundle: typeof golden) => bundle.entry[0]!.resource as Record<string, any>;
  const cases: readonly [Buffer, string][] = [
    [variant((bundle) => { bundle.type = "collection"; }), "schema.const"],
    [variant((bundle) => { bundle.extension = []; }), "schema.additionalProperties"],
    [variant((bundle) => { bundle.entry.reverse(); }), "schema.const"],
    [variant((bundle) => { composition(bundle).meta = { profile: ["http://example.org/Composition"] }; }), "schema.contains"],
    [variant((bundle) => { composition(bundle).relatesTo = [{ code: "appends", targetIdentifier: composition(bundle).identifier }]; }), "schema.const"],
    [variant((bundle) => { composition(bundle).section[1].code.coding[0].code = "11348-0"; }), "ips.required_sections"],
    [variant((bundle) => { composition(bundle).section.length = 2; }), "schema.minItems"],
    [variant((bundle) => { composition(bundle).section[0].code.coding[0].code = "46264-8"; }), "schema.enum"],
    [variant((bundle) => { composition(bundle).section[0].emptyReason = { text: "x" }; }), "ips.section_entries"],
    [variant((bundle) => {
      bundle.entry.push({ fullUrl: "urn:uuid:00000000-0000-8000-8000-000000000001",
        resource: { resourceType: "Provenance", id: "00000000-0000-8000-8000-000000000001" } });
    }), "schema.not"],
    [variant((bundle) => {
      bundle.entry.push({ fullUrl: "urn:uuid:00000000-0000-8000-8000-000000000002",
        resource: { resourceType: "DocumentReference", id: "00000000-0000-8000-8000-000000000002" } });
    }), "schema.not"],
    [variant((bundle) => { bundle.entry.splice(1, 1); }), "ips.dangling_reference"],
    [Buffer.from("{"), "ips.bundle_json"],
  ];
  for (const [bytes, rule] of cases) rejects(() => validateIpsBundle(bytes), rule);
});

test("validates each log line strictly in the app's encoding", async () => {
  const lines = (await readFile(new URL("validations.ndjson", fixture), "utf8")).trimEnd().split("\n");
  const item = lines[0]!, published = lines[1]!;
  assert.equal(validateIpsValidationLine(item).type, "item");
  assert.equal(validateIpsValidationLine(published).type, "published");
  const cases: readonly [string, string][] = [
    [item.replace('"decision":"accepted"', '"decision":"rejected"'), "schema.const"],
    [item.replace('"section":"11450-4"', '"section":"46264-8"'), "schema.enum"],
    [item.replace('"mapping":"openpep-pt-labels@1"', '"mapping":"guess@1"'), "schema.pattern"],
    [item.replace(/,"resource":"[^"]*"/, ""), "schema.oneOf"],
    [item.replace('"type":"item"', '"type":"item","narrative_only":true'), "schema.false schema"],
    ['{"type":"item",' + item.slice(1).replace(',"type":"item"', ""), "ips.validation_encoding"],
    [item.replace('{"decision"', '{"x_note":"livre","decision"'), "schema.oneOf"],
    [item.replace('"path":"content/', '"path":"../content/'), "schema.pattern"],
    [published.replace(/"log_sha256":"[0-9a-f]+",/, ""), "schema.oneOf"],
    [published.replace('"version":"v0001.json"', '"version":"v0000.json"'), "schema.oneOf"],
    [JSON.stringify(JSON.parse(published), null, 1).replaceAll("\n", ""), "ips.validation_encoding"],
  ];
  for (const [line, rule] of cases) rejects(() => validateIpsValidationLine(line), rule);
});

test("detects edited, deleted, extra and unlogged versions and edited log lines", async () => {
  const temporary = await mkdtemp(join(tmpdir(), "openpep-ips-"));
  try {
    const reset = async (): Promise<string> => {
      const directory = join(temporary, "ips");
      await rm(directory, { recursive: true, force: true });
      await cp(new URL(".", fixture).pathname, directory, { recursive: true });
      return directory;
    };
    let directory = await reset();
    await writeFile(join(directory, ".DS_Store"), Buffer.from([0, 0, 0, 1]));
    await writeFile(join(directory, "versions", ".DS_Store"), Buffer.from([0, 0, 0, 1]));
    assert.deepEqual((await verifyIpsArtifact(directory)).versions, ["v0001.json", "v0002.json"]);

    const v1 = join(directory, "versions", "v0001.json");
    await writeFile(v1, (await readFile(v1, "utf8")).replace("Hipertensão", "Hipotensão"));
    await rejectsAsync(() => verifyIpsArtifact(directory), "ips.hash_mismatch");
    directory = await reset();
    await rm(join(directory, "versions", "v0002.json"));
    await rejectsAsync(() => verifyIpsArtifact(directory), "ips.missing_version");
    directory = await reset();
    await cp(join(directory, "versions", "v0002.json"), join(directory, "versions", "v0003.json"));
    await rejectsAsync(() => verifyIpsArtifact(directory), "ips.unrecorded_version");
    directory = await reset();
    await writeFile(join(directory, "versions", "rascunho.json"), "{}");
    await rejectsAsync(() => verifyIpsArtifact(directory), "ips.unexpected_entry");
    directory = await reset();
    await writeFile(join(directory, "leia-me.txt"), "x");
    await rejectsAsync(() => verifyIpsArtifact(directory), "ips.unexpected_entry");
    directory = await reset();
    const log = join(directory, "validations.ndjson");
    await writeFile(log, (await readFile(log, "utf8")).replace("Dra. Sintética Revisora", "Outra Pessoa"));
    await rejectsAsync(() => verifyIpsArtifact(directory), "ips.chain");
    directory = await reset();
    await writeFile(log, (await readFile(log)).subarray(0, -1));
    await rejectsAsync(() => verifyIpsArtifact(directory), "ips.validations_truncated");
    directory = await reset();
    const lines = (await readFile(log, "utf8")).split("\n");
    await writeFile(log, lines.slice(0, 2).join("\n") + "\n" + lines[2] + "\n");
    await rejectsAsync(() => verifyIpsArtifact(directory), "ips.chain");
    if (process.platform !== "win32") {
      directory = await reset();
      await mkdir(join(temporary, "fora"));
      await symlink(join(temporary, "fora"), join(directory, "versions", "v0003.json"));
      await rejectsAsync(() => verifyIpsArtifact(directory), "filesystem.symlink");
    }
  } finally {
    await rm(temporary, { recursive: true, force: true });
  }
});
