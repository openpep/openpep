// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: Apache-2.0

import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import {
  bindComplementaryNote,
  ProtocolValidationError,
  validateComplementaryNoteMarkdown,
} from "../src/index.js";

const noteName = "cpl_0198f5e0-0000-7000-8000-000000000001.md";
const fixture = new URL(
  `../../../../fixtures/clinical-complementary-note-v1/valid/${noteName}`,
  import.meta.url,
);
const patientID = "pt_0198f5c2-0000-7000-8000-000000000001";

test("reads the note written by the macOS app byte for byte", async () => {
  const note = validateComplementaryNoteMarkdown(await readFile(fixture), noteName);
  bindComplementaryNote(note.metadata, patientID, noteName);
  assert.equal(note.metadata.kind, "correcao");
  assert.equal(note.metadata.created_at, "2026-08-31T12:00:00Z");
  assert.equal(note.metadata.refers_to, undefined);
  assert.equal(note.metadata.x_actor_assurance, "local_device_owner_authentication");
  assert.equal(
    note.body,
    "Paciente nega uso de anticoagulante; a menção anterior era da mãe.\n",
  );
});

test("accepts durable refers_to and supersedes and rejects everything else", async () => {
  const golden = await readFile(fixture, "utf8");
  const withLinks = golden.replace(
    "kind: correcao\n",
    "kind: rejeicao\nrefers_to: asset_0198f5d7-0000-7000-8000-000000000001\n" +
      "supersedes: cpl_0198f5e0-0000-7000-8000-000000000002\n",
  );
  const parsed = validateComplementaryNoteMarkdown(Buffer.from(withLinks));
  assert.equal(parsed.metadata.refers_to, "asset_0198f5d7-0000-7000-8000-000000000001");
  assert.equal(parsed.metadata.supersedes, "cpl_0198f5e0-0000-7000-8000-000000000002");

  const cases: readonly [string, string][] = [
    [golden.replace("kind: correcao", "kind: retirada"), "schema.enum"],
    [golden.replace("kind: correcao\n", "kind: correcao\nreason: extra\n"), "schema.additionalProperties"],
    [golden.replace(/author_id: .*\n/, ""), "schema.required"],
    [golden.replace("kind: correcao\n", `kind: correcao\nrefers_to: ${"a".repeat(64)}\n`), "schema.pattern"],
    [golden.replace("kind: correcao\n",
      "kind: correcao\nrefers_to: cpl_0198f5e0-0000-7000-8000-000000000003\n"), "schema.pattern"],
    [golden.replace("kind: correcao\n",
      "kind: correcao\nsupersedes: cpl_0198f5e0-0000-7000-8000-000000000001\n"),
      "complementary_note.supersedes_self"],
    [golden.replace("2026-08-31T12:00:00Z", "2026-08-31T09:00:00-03:00"), "schema.pattern"],
    [golden.replace("local_device_owner_authentication", "synthetic_unauthenticated"), "schema.const"],
    [golden.replace(/\n\nPaciente[^\n]*\n$/, "\n\n"), "complementary_note.body"],
    [golden.replace(/\n$/, ""), "complementary_note.body"],
  ];
  for (const [text, rule] of cases) {
    assert.throws(
      () => validateComplementaryNoteMarkdown(Buffer.from(text), noteName),
      (error: unknown) =>
        error instanceof ProtocolValidationError &&
        error.issues.some((issue) => issue.rule === rule),
      rule,
    );
  }
});

test("binds the note to its patient directory and file name", async () => {
  const note = validateComplementaryNoteMarkdown(await readFile(fixture), noteName);
  assert.throws(
    () => bindComplementaryNote(note.metadata, "pt_0198f5c2-0000-7000-8000-000000000002", noteName),
    (error: unknown) => error instanceof ProtocolValidationError &&
      error.issues[0]?.rule === "complementary_note.patient_id_mismatch",
  );
  assert.throws(
    () => bindComplementaryNote(note.metadata, patientID, "cpl_0198f5e0-0000-7000-8000-000000000002.md"),
    (error: unknown) => error instanceof ProtocolValidationError &&
      error.issues[0]?.rule === "complementary_note.filename_mismatch",
  );
});
