// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: Apache-2.0

import { readFileSync } from "node:fs";
import { splitFrontmatter } from "./clinical-document.js";
import { ProtocolValidationError, validationError } from "./errors.js";
import { createProtocolAjv, schemaIssues } from "./schema-validation.js";
import { parseYamlSubset } from "./yaml.js";

/** Immutable patient-level note with which the professional corrects the AI wiki and IPS. */
export interface ComplementaryNoteDocument {
  readonly schema: "openpep/clinical-complementary-note@1";
  readonly complementary_id: string;
  readonly patient_id: string;
  readonly author_id: string;
  readonly created_at: string;
  readonly kind: "correcao" | "rejeicao" | "informacao";
  readonly refers_to?: string;
  readonly supersedes?: string;
  readonly x_actor_assurance: "local_device_owner_authentication";
}

export interface ParsedComplementaryNote {
  readonly metadata: ComplementaryNoteDocument;
  readonly body: string;
}

const complementaryNoteSchema = JSON.parse(readFileSync(new URL(
  "../../schemas/v1/clinical-complementary-note.schema.json",
  import.meta.url,
), "utf8")) as object;
const validateComplementaryNoteSchema = createProtocolAjv()
  .compile<ComplementaryNoteDocument>(complementaryNoteSchema);

export function validateComplementaryNoteMarkdown(
  bytes: Uint8Array,
  source = "<memory>",
): ParsedComplementaryNote {
  const document = splitFrontmatter(bytes, source);
  if (document.body.length <= 2 || !document.body.startsWith("\n") ||
      !document.body.endsWith("\n")) {
    throw validationError(
      source,
      "/body",
      "complementary_note.body",
      "a nota complementar exige texto, uma linha vazia após o frontmatter e LF final",
    );
  }
  const parsed = parseYamlSubset(document.yaml, source);
  if (!validateComplementaryNoteSchema(parsed)) {
    throw new ProtocolValidationError(
      schemaIssues(source, validateComplementaryNoteSchema.errors ?? []),
    );
  }
  if (parsed.supersedes === parsed.complementary_id) {
    throw validationError(
      source,
      "/supersedes",
      "complementary_note.supersedes_self",
      "a nota complementar não pode substituir a si mesma",
    );
  }
  return { metadata: parsed, body: document.body.slice(1) };
}

/** Binds a note to the patient directory and file name that hold it. */
export function bindComplementaryNote(
  note: ComplementaryNoteDocument,
  patientID: string,
  fileName: string,
  source = fileName,
): void {
  if (note.patient_id !== patientID) {
    throw validationError(
      source,
      "/patient_id",
      "complementary_note.patient_id_mismatch",
      "o patient_id da nota complementar diverge do diretório",
    );
  }
  if (fileName !== `${note.complementary_id}.md`) {
    throw validationError(
      source,
      "/complementary_id",
      "complementary_note.filename_mismatch",
      "o nome do arquivo não corresponde ao complementary_id",
    );
  }
}
