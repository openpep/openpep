// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("Nota complementar imutável")
struct ComplementaryNoteTests {
    @Test("first note of a patient without encounters creates the audit log and reopens")
    func writesFirstNoteWithoutEncounters() throws {
        try withVault { vault, patient in
            let auditURL = patient.url.appending(path: ".openpep/audit.ndjson")
            #expect(!FileManager.default.fileExists(atPath: auditURL.path))
            let changes = ClinicalChangeRecorder(patientURL: patient.url)
            let note = try ClinicalComplementaryNoteWriter().add(
                patient: patient, identity: identity(1), kind: .correcao, refersTo: nil, supersedes: nil,
                body: "Paciente nega uso de anticoagulante; a menção anterior era da mãe.", createdAt: fixedDate
            )
            #expect(changes.count == 1)
            let bytes = try String(contentsOf: note.url, encoding: .utf8)
            #expect(bytes == """
                ---
                schema: openpep/clinical-complementary-note@1
                complementary_id: \(identity(1).complementaryID)
                patient_id: \(patient.patientID)
                author_id: \(identity(1).authorID)
                created_at: "2026-08-31T12:00:00Z"
                kind: correcao
                x_actor_assurance: local_device_owner_authentication
                ---

                Paciente nega uso de anticoagulante; a menção anterior era da mãe.

                """)
            let audit = try String(contentsOf: auditURL, encoding: .utf8)
            #expect(audit.split(separator: "\n").count == 1)
            #expect(audit.contains("\"event_type\":\"complementary_note_added\""))
            #expect(audit.contains("\"artifact_sha256\":\"\(note.sha256)\""))
            #expect(!audit.contains("encounter_id") && !audit.contains("anticoagulante"))

            let reopened = try VaultReader().open(vault.url)
            #expect(reopened.unavailablePatients.isEmpty)
            let notes = try #require(reopened.patients.first).complementaryNotes
            #expect(notes == [.verified(note)])
            // The encounter skeleton keeps the next consultation working.
            let encounter = try ClinicalDraftCreator().create(
                in: try #require(reopened.patients.first), identity: draftIdentity, startedAt: fixedDate
            )
            #expect(encounter.finalizationStatus == .draft)
        }
    }

    @Test("refers_to, supersedes and kind are validated and an existing note is never overwritten")
    func rejectsInvalidReferencesAndOverwrite() throws {
        try withVault { vault, patient in
            let writer = ClinicalComplementaryNoteWriter()
            let factDigest = String(repeating: "a", count: 64)
            for refersTo in [factDigest, "enc_0198f5d1-0000-7000-8000-000000000099", "cpl_0198f5e0-0000-7000-8000-000000000001"] {
                #expect(throws: VaultValidationIssue.self) {
                    _ = try writer.add(patient: patient, identity: identity(1), kind: .rejeicao, refersTo: refersTo,
                                       supersedes: nil, body: "Retirada sintética.", createdAt: fixedDate)
                }
            }
            #expect(throws: VaultValidationIssue.self) {
                _ = try writer.add(patient: patient, identity: identity(1), kind: .informacao, refersTo: nil,
                                   supersedes: identity(9).complementaryID, body: "Anula nota inexistente.", createdAt: fixedDate)
            }
            #expect(throws: VaultValidationIssue.self) {
                _ = try writer.add(patient: patient, identity: identity(1), kind: .correcao, refersTo: nil,
                                   supersedes: nil, body: " \n ", createdAt: fixedDate)
            }
            let first = try writer.add(patient: patient, identity: identity(1), kind: .correcao, refersTo: nil,
                                       supersedes: nil, body: "Primeira versão.", createdAt: fixedDate)
            let firstBytes = try Data(contentsOf: first.url)
            let reopened = try #require(try VaultReader().open(vault.url).patients.first)
            do {
                _ = try writer.add(patient: reopened, identity: identity(1), kind: .correcao, refersTo: nil,
                                   supersedes: nil, body: "Tentativa de sobrescrever.", createdAt: fixedDate)
                Issue.record("a nota existente não pode ser sobrescrita")
            } catch let issue as VaultValidationIssue {
                #expect(issue.rule == "complementary.destination_exists")
            }
            #expect(try Data(contentsOf: first.url) == firstBytes)
            // A note may cancel only a note that is still in force.
            _ = try writer.add(patient: reopened, identity: identity(2), kind: .informacao, refersTo: nil,
                               supersedes: first.metadata.complementaryID, body: "Substitui a primeira.",
                               createdAt: fixedDate.addingTimeInterval(60))
            #expect(throws: VaultValidationIssue.self) {
                _ = try writer.add(patient: reopened, identity: identity(3), kind: .informacao, refersTo: nil,
                                   supersedes: first.metadata.complementaryID, body: "Segunda substituição.",
                                   createdAt: fixedDate.addingTimeInterval(120))
            }
        }
    }

    @Test("the validator enforces the exact field set and value formats")
    func validatesExactFields() throws {
        let base = [
            "schema: openpep/clinical-complementary-note@1",
            "complementary_id: cpl_0198f5e0-0000-7000-8000-000000000001",
            "patient_id: pt_0198f5c2-0000-7000-8000-000000000001",
            "author_id: usr_0198f5e1-0000-7000-8000-000000000001",
            "created_at: \"2026-08-31T12:00:00Z\"",
            "kind: rejeicao",
            "refers_to: asset_0198f5d7-0000-7000-8000-000000000001",
            "supersedes: cpl_0198f5e0-0000-7000-8000-000000000002",
            "x_actor_assurance: local_device_owner_authentication",
        ]
        func document(_ lines: [String], body: String = "Texto sintético.\n") -> Data {
            Data(("---\n" + lines.joined(separator: "\n") + "\n---\n\n" + body).utf8)
        }
        let parsed = try FinalizationDocumentValidator.validateComplementary(data: document(base), source: "test")
        #expect(parsed.0.kind == .rejeicao)
        #expect(parsed.0.refersTo == "asset_0198f5d7-0000-7000-8000-000000000001")
        #expect(parsed.0.supersedes == "cpl_0198f5e0-0000-7000-8000-000000000002")
        #expect(parsed.1 == "Texto sintético.\n")
        // Optional fields may be absent; every other change is refused.
        _ = try FinalizationDocumentValidator.validateComplementary(
            data: document(base.filter { !$0.hasPrefix("refers_to") && !$0.hasPrefix("supersedes") }), source: "test")
        let invalid: [[String]] = [
            base + ["reason: \"extra\""],
            base.filter { !$0.hasPrefix("author_id") },
            base.map { $0.hasPrefix("kind") ? "kind: retirada" : $0 },
            base.map { $0.hasPrefix("refers_to") ? "refers_to: \(String(repeating: "b", count: 64))" : $0 },
            base.map { $0.hasPrefix("refers_to") ? "refers_to: cpl_0198f5e0-0000-7000-8000-000000000003" : $0 },
            base.map { $0.hasPrefix("supersedes") ? "supersedes: cpl_0198f5e0-0000-7000-8000-000000000001" : $0 },
            base.map { $0.hasPrefix("created_at") ? "created_at: \"2026-08-31T09:00:00-03:00\"" : $0 },
            base.map { $0.hasPrefix("x_actor") ? "x_actor_assurance: none" : $0 },
            base.map { $0.hasPrefix("schema") ? "schema: openpep/clinical-addendum@1" : $0 },
        ]
        for lines in invalid {
            #expect(throws: VaultValidationIssue.self) {
                _ = try FinalizationDocumentValidator.validateComplementary(data: document(lines), source: "test")
            }
        }
        #expect(throws: VaultValidationIssue.self) {
            _ = try FinalizationDocumentValidator.validateComplementary(data: document(base, body: ""), source: "test")
        }
    }

    @Test("edited, deleted and unrecorded notes are altered without touching encounters, and vice versa")
    func isolatesComplementaryDamageFromEncounters() throws {
        try withVault { vault, initial in
            _ = try ClinicalDraftCreator().create(in: initial, identity: draftIdentity, startedAt: fixedDate)
            var patient = try #require(try VaultReader().open(vault.url).patients.first)
            _ = try ClinicalFinalizer().finalize(
                patient: patient, encounter: patient.encounters[0],
                identity: FinalizationIdentity(eventID: "evt_0198f5d4-0000-7000-8000-000000000001"),
                finalizedAt: fixedDate.addingTimeInterval(300)
            )
            patient = try #require(try VaultReader().open(vault.url).patients.first)
            let addendum = try ClinicalAddendumWriter().add(
                patient: patient, encounter: patient.encounters[0],
                identity: AddendumIdentity(addendumID: "add_0198f5d5-0000-7000-8000-000000000001",
                                           eventID: "evt_0198f5d6-0000-7000-8000-000000000001"),
                reason: "Correção sintética", body: "Adendo sintético.", createdAt: fixedDate.addingTimeInterval(400)
            ).addenda[0]
            patient = try #require(try VaultReader().open(vault.url).patients.first)
            let writer = ClinicalComplementaryNoteWriter()
            let edited = try writer.add(patient: patient, identity: identity(1), kind: .rejeicao,
                                        refersTo: addendum.metadata.addendumID, supersedes: nil,
                                        body: "Retira proposta sintética.", createdAt: fixedDate.addingTimeInterval(500))
            let deleted = try writer.add(patient: patient, identity: identity(2), kind: .correcao,
                                         refersTo: draftIdentity.encounterID, supersedes: nil,
                                         body: "Correção sintética.", createdAt: fixedDate.addingTimeInterval(600))
            let kept = try writer.add(patient: patient, identity: identity(3), kind: .informacao,
                                      refersTo: draftIdentity.noteID, supersedes: nil,
                                      body: "Informação sintética.", createdAt: fixedDate.addingTimeInterval(700))

            try Data("Nota adulterada.\n".utf8).write(to: edited.url, options: [.atomic])
            try FileManager.default.removeItem(at: deleted.url)
            let extraURL = edited.url.deletingLastPathComponent().appending(path: "\(identity(4).complementaryID).md")
            try Data(kept.persistedData).write(to: extraURL)

            let reopened = try #require(try VaultReader().open(vault.url).patients.first)
            guard case .verified = reopened.encounters[0].finalizationStatus else {
                Issue.record("uma nota complementar danificada não pode alterar a consulta")
                return
            }
            let statuses = Dictionary(uniqueKeysWithValues: reopened.complementaryNotes.map { ($0.id, $0) })
            #expect(statuses.count == 4)
            #expect(statuses[kept.metadata.complementaryID] == .verified(kept))
            for id in [edited, deleted].map(\.metadata.complementaryID) + [identity(4).complementaryID] {
                guard case .altered = statuses[id] else {
                    Issue.record("\(id) deveria ser detectada como alterada")
                    continue
                }
            }
            #expect(ComplementaryNotes.active(reopened.complementaryNotes).map(\.metadata.complementaryID)
                    == [kept.metadata.complementaryID])

            // A damaged addendum alters the encounter only; notes stay verified.
            try FileManager.default.removeItem(at: extraURL)
            try Data("Adendo adulterado.\n".utf8).write(to: addendum.url, options: [.atomic])
            let afterAddendum = try #require(try VaultReader().open(vault.url).patients.first)
            guard case .altered = afterAddendum.encounters[0].finalizationStatus else {
                Issue.record("o adendo adulterado deveria alterar a consulta")
                return
            }
            #expect(afterAddendum.complementaryNotes.contains(.verified(kept)))
            // A note can still be written while an encounter is altered.
            let later = try writer.add(patient: afterAddendum, identity: identity(5), kind: .correcao, refersTo: nil,
                                       supersedes: nil, body: "Nota após adulteração.", createdAt: fixedDate.addingTimeInterval(800))
            #expect(try #require(try VaultReader().open(vault.url).patients.first).complementaryNotes.contains(.verified(later)))
        }
    }

    @Test("only a verified note supersedes; a tampered replacement brings the original back")
    func supersessionComesFromVerifiedNotesOnly() throws {
        try withVault { vault, patient in
            let writer = ClinicalComplementaryNoteWriter()
            let original = try writer.add(patient: patient, identity: identity(1), kind: .rejeicao, refersTo: nil,
                                          supersedes: nil, body: "Retirada sintética.", createdAt: fixedDate)
            let reopened = try #require(try VaultReader().open(vault.url).patients.first)
            let replacement = try writer.add(patient: reopened, identity: identity(2), kind: .informacao, refersTo: nil,
                                             supersedes: original.metadata.complementaryID,
                                             body: "Retirada anulada.", createdAt: fixedDate.addingTimeInterval(60))
            var notes = try #require(try VaultReader().open(vault.url).patients.first).complementaryNotes
            #expect(ComplementaryNotes.supersededBy(notes) == [original.metadata.complementaryID: replacement.metadata.complementaryID])
            #expect(ComplementaryNotes.active(notes) == [replacement])
            #expect(notes.contains(.verified(original)))

            try Data("Substituição adulterada.\n".utf8).write(to: replacement.url, options: [.atomic])
            notes = try #require(try VaultReader().open(vault.url).patients.first).complementaryNotes
            #expect(ComplementaryNotes.supersededBy(notes).isEmpty)
            #expect(ComplementaryNotes.active(notes) == [original])
        }
    }

    @Test("an interruption before the audit append leaves no note and no new directory")
    func rollsBackBeforeAuditAppend() throws {
        try withVault { vault, patient in
            let interrupted = ClinicalComplementaryNoteWriter(faultInjector: { step in
                if step == .artifactPublished { throw ComplementarySyntheticFailure() }
            })
            #expect(throws: ComplementarySyntheticFailure.self) {
                _ = try interrupted.add(patient: patient, identity: identity(1), kind: .correcao, refersTo: nil,
                                        supersedes: nil, body: "Texto sintético.", createdAt: fixedDate)
            }
            let content = patient.url.appending(path: "content")
            #expect(try FileManager.default.contentsOfDirectory(atPath: content.path).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: patient.url.appending(path: ".openpep/audit.ndjson").path))
            let reopened = try VaultReader().open(vault.url)
            #expect(reopened.patients.first?.complementaryNotes == [])
        }
    }

    private var fixedDate: Date { Date(timeIntervalSince1970: 1_788_177_600) }

    private var draftIdentity: ClinicalDraftCreationIdentity {
        ClinicalDraftCreationIdentity(
            encounterID: "enc_0198f5d1-0000-7000-8000-000000000001",
            noteID: "note_0198f5d3-0000-7000-8000-000000000001",
            syntheticActorID: "usr_0198f4a0-0000-7000-8000-000000000001"
        )
    }

    private func identity(_ index: Int) -> ComplementaryNoteIdentity {
        let suffix = String(format: "%012d", index)
        return ComplementaryNoteIdentity(
            complementaryID: "cpl_0198f5e0-0000-7000-8000-\(suffix)",
            eventID: "evt_0198f5e2-0000-7000-8000-\(suffix)",
            authorID: "usr_0198f5e1-0000-7000-8000-\(suffix)"
        )
    }

    private func withVault(_ body: (VaultSummary, PatientSummary) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "openpep-complementary-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = try VaultCreator().create(
            in: directory,
            identity: VaultCreationIdentity(vaultID: "vlt_0198f5c0-7f36-7b65-9f31-11a0d536a21f",
                                            deviceID: "dev_0198f5c1-0d8f-7f8f-82a2-0e4390d41a22"),
            createdAt: Date(timeIntervalSince1970: 0)
        )
        let patient = try PatientCreator().createRegistered(
            in: vault.url,
            identity: PatientCreationIdentity(patientID: "pt_0198f5c2-0000-7000-8000-000000000001"),
            input: PatientRecordInput(fullName: "Paciente Sintético Complementar", preferredName: nil, birthDate: nil,
                                      contacts: [], identifiers: [], alerts: []),
            createdAt: fixedDate
        )
        try body(vault, patient)
    }
}

private struct ComplementarySyntheticFailure: Error {}
