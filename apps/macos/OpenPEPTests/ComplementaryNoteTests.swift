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
            // The same bytes are the golden fixture read by protocol-schema and vaultctl.
            let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "fixtures/clinical-complementary-note-v1/valid/\(identity(1).complementaryID).md")
            #expect(try Data(contentsOf: note.url) == Data(contentsOf: fixture))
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

    @Test("history lists notes with status, apart from consultations and out of the [Fn] sources")
    func historyListsNotesOutsideAIEvidence() throws {
        try withVault { vault, initial in
            _ = try ClinicalDraftCreator().create(in: initial, identity: draftIdentity, startedAt: fixedDate)
            var patient = try #require(try VaultReader().open(vault.url).patients.first)
            _ = try ClinicalFinalizer().finalize(
                patient: patient, encounter: patient.encounters[0],
                identity: FinalizationIdentity(eventID: "evt_0198f5d4-0000-7000-8000-000000000001"),
                finalizedAt: fixedDate.addingTimeInterval(300)
            )
            patient = try #require(try VaultReader().open(vault.url).patients.first)
            let writer = ClinicalComplementaryNoteWriter()
            let rejection = try writer.add(patient: patient, identity: identity(1), kind: .rejeicao,
                refersTo: draftIdentity.encounterID, supersedes: nil,
                body: "Retirada: hipertensão arterial sintética não consta como diagnóstico.",
                createdAt: fixedDate.addingTimeInterval(400))
            patient = try #require(try VaultReader().open(vault.url).patients.first)
            let annulment = try writer.add(patient: patient, identity: identity(2), kind: .informacao, refersTo: nil,
                supersedes: rejection.metadata.complementaryID, body: "Retirada anulada.",
                createdAt: fixedDate.addingTimeInterval(500))
            let damaged = try writer.add(patient: patient, identity: identity(3), kind: .correcao, refersTo: nil,
                supersedes: nil, body: "Correção sintética.", createdAt: fixedDate.addingTimeInterval(600))
            try Data("Nota adulterada.\n".utf8).write(to: damaged.url, options: [.atomic])

            patient = try #require(try VaultReader().open(vault.url).patients.first)
            let history = try PatientHistoryReader().load(patient: patient).entries
            let byID = Dictionary(uniqueKeysWithValues: history.map { ($0.id, $0) })
            let rejected = try #require(byID[rejection.metadata.complementaryID])
            #expect(rejected.title == "Nota complementar · Rejeição")
            #expect(rejected.status == "Substituída por \(annulment.metadata.complementaryID)")
            #expect(rejected.source == "content/notes/complementary/\(rejection.metadata.complementaryID).md")
            #expect(rejected.text.contains("Refere-se a: consulta de 2026-08-31 (\(draftIdentity.encounterID))"))
            #expect(rejected.text.hasSuffix(rejection.body))
            #expect(byID[annulment.metadata.complementaryID]?.status == "Nota complementar verificada")
            #expect(byID[annulment.metadata.complementaryID]?.text.contains("Substitui a nota \(rejection.metadata.complementaryID)") == true)
            let altered = try #require(byID[damaged.metadata.complementaryID])
            #expect(altered.issue != nil && altered.text.isEmpty)

            let notes = history.filter(\.isComplementary)
            #expect(notes.count == 3)
            #expect(notes.allSatisfy { PatientHistoryPresentation.kind(of: $0) == "complementary" })
            #expect(history.filter { PatientHistoryPresentation.kind(of: $0) == "encounters" }.map(\.id)
                    == [draftIdentity.encounterID])

            let context = try PatientAIContext.make(patient: patient, entries: history, corrections: "")
            #expect(context.entries.map(\.id) == [draftIdentity.encounterID])
            #expect(context.excludedCount == 0)
            let wiki = try PatientWikiContext.make(patient: patient, entries: history, corrections: "")
            #expect(wiki.entries.filter(\.isComplementary).isEmpty)
            #expect(wiki.exclusions == PatientWikiExclusions())
            // Notes are not wiki sources, so a summary can never cite one.
            let store = PatientWikiStore()
            #expect(!store.isWikiSourceID(rejection.metadata.complementaryID))
            #expect(!store.isSafeSourcePath(rejected.source))

            // Search finds a note through its patient.
            let search = ClinicalSearchIndex(patients: [patient])
            #expect(search.search("retirada anulada").map(\.target) == [.patient])
        }
    }

    @Test("patient export and verified backup carry notes, and refuse an altered one")
    func exportAndBackupCarryNotes() throws {
        try withVault { vault, patient in
            let note = try ClinicalComplementaryNoteWriter().add(patient: patient, identity: identity(1), kind: .correcao,
                refersTo: nil, supersedes: nil, body: "Correção sintética exportável.", createdAt: fixedDate)
            let parent = vault.url.deletingLastPathComponent()
            let exported = try ClinicalExportService().export(scope: .patient(patientID: patient.patientID),
                from: vault.url, to: parent.appending(path: "exportacao"))
            let copied = exported.directoryURL.appending(path: "notas-complementares/\(note.metadata.complementaryID).md")
            #expect(try Data(contentsOf: copied) == note.persistedData)
            let index = try String(contentsOf: exported.directoryURL.appending(path: "index.html"), encoding: .utf8)
            #expect(index.contains("Correção sintética exportável."))

            let backup = try VaultBackupService().create(from: vault.url, to: parent.appending(path: "backup"))
            let restored = try VaultBackupService().restore(from: backup.packageURL, to: parent.appending(path: "restaurado"))
            let restoredPatient = try #require(try VaultReader().open(restored.vaultURL).patients.first)
            #expect(restoredPatient.complementaryNotes.compactMap(\.verified).map(\.persistedData) == [note.persistedData])

            try Data("Nota adulterada.\n".utf8).write(to: note.url, options: [.atomic])
            #expect(throws: VaultValidationIssue.self) {
                _ = try ClinicalExportService().export(scope: .patient(patientID: patient.patientID),
                    from: vault.url, to: parent.appending(path: "exportacao-2"))
            }
            #expect(throws: VaultValidationIssue.self) {
                _ = try VaultBackupService().create(from: vault.url, to: parent.appending(path: "backup-2"))
            }
        }
    }

    @Test("removing an empty draft keeps the patient's notes intact")
    func trashKeepsNotes() throws {
        try withVault { vault, initial in
            let note = try ClinicalComplementaryNoteWriter().add(patient: initial, identity: identity(1), kind: .informacao,
                refersTo: nil, supersedes: nil, body: "Informação sintética.", createdAt: fixedDate)
            _ = try ClinicalDraftCreator().create(
                in: try #require(try VaultReader().open(vault.url).patients.first),
                identity: draftIdentity, startedAt: fixedDate)
            let opened = try VaultReader().open(vault.url)
            let patient = try #require(opened.patients.first)
            let encounter = try #require(patient.encounters.first)
            let empty = try ClinicalDraftSaver().save(encounter: encounter, patientID: patient.patientID, body: "",
                                                      updatedAt: fixedDate.addingTimeInterval(30))
            #expect(empty.body.isEmpty)
            let reopened = try VaultReader().open(vault.url)
            let current = try #require(reopened.patients.first)
            let moved = try DraftTrashService().discard(in: reopened, patient: current, encounter: current.encounters[0],
                expectedData: Data(contentsOf: current.encounters[0].url), at: fixedDate.addingTimeInterval(60))
            #expect(!moved)
            let after = try #require(try VaultReader().open(vault.url).patients.first)
            #expect(after.encounters.isEmpty)
            #expect(after.complementaryNotes == [.verified(note)])
        }
    }

    @Test("generation follows notes in force, then legacy corrections; superseded and altered notes stay out")
    func generationInputFollowsActiveNotes() throws {
        try withVault { vault, initial in
            _ = try ClinicalDraftCreator().create(in: initial, identity: draftIdentity, startedAt: fixedDate)
            var patient = try #require(try VaultReader().open(vault.url).patients.first)
            _ = try ClinicalFinalizer().finalize(
                patient: patient, encounter: patient.encounters[0],
                identity: FinalizationIdentity(eventID: "evt_0198f5d4-0000-7000-8000-000000000001"),
                finalizedAt: fixedDate.addingTimeInterval(300)
            )
            let context = PatientHistoryContext(patientID: initial.patientID, patientName: "Paciente",
                                                vaultURL: vault.url, authorizationURL: vault.url)
            let before = try PatientWikiContext.load(context: context, corrections: "Correção antiga sintética.")
            #expect(before.input.hasSuffix("não criam diagnóstico confirmado):\nCorreção antiga sintética."))

            patient = try #require(try VaultReader().open(vault.url).patients.first)
            let writer = ClinicalComplementaryNoteWriter()
            let rejection = try writer.add(patient: patient, identity: identity(1), kind: .rejeicao,
                refersTo: draftIdentity.encounterID, supersedes: nil,
                body: "Retirada: varfarina 5 mg ao dia não é medicamento deste paciente.",
                createdAt: fixedDate.addingTimeInterval(400))
            let replaced = try writer.add(patient: patient, identity: identity(2), kind: .correcao, refersTo: nil,
                supersedes: nil, body: "Peso habitual sintético de 70 kg.", createdAt: fixedDate.addingTimeInterval(500))
            patient = try #require(try VaultReader().open(vault.url).patients.first)
            _ = try writer.add(patient: patient, identity: identity(3), kind: .correcao, refersTo: nil,
                supersedes: replaced.metadata.complementaryID, body: "Peso habitual sintético de 72 kg.",
                createdAt: fixedDate.addingTimeInterval(600))
            let damaged = try writer.add(patient: patient, identity: identity(4), kind: .informacao, refersTo: nil,
                supersedes: nil, body: "Informação que será adulterada.", createdAt: fixedDate.addingTimeInterval(700))
            try Data("Nota adulterada.\n".utf8).write(to: damaged.url, options: [.atomic])

            let wiki = try PatientWikiContext.load(context: context, corrections: "Correção antiga sintética.")
            let block = """
                Correções humanas (orientações separadas; não criam diagnóstico confirmado):
                [\(rejection.metadata.complementaryID)] Rejeição · 2026-08-31 · refere-se a consulta de 2026-08-31: \
                Retirada: varfarina 5 mg ao dia não é medicamento deste paciente.

                [\(identity(3).complementaryID)] Correção · 2026-08-31: Peso habitual sintético de 72 kg.

                Correção antiga sintética.
                """
            #expect(wiki.input.hasSuffix(block))
            #expect(!wiki.input.contains("70 kg") && !wiki.input.contains("adulterada"))
            #expect(wiki.fingerprint != before.fingerprint)
            // The same block reaches answers about the patient, under the existing heading.
            let answers = try PatientAIContext.load(context: context, corrections: "Correção antiga sintética.")
            #expect(answers.input.hasSuffix("Correções humanas (preservar):\n" + block.split(separator: "\n", maxSplits: 1)[1]))

            // A withdrawal is not an entry: its text cannot be bound as evidence for the withdrawn fact.
            #expect(wiki.entries.filter(\.isComplementary).isEmpty)
            for source in (1...(wiki.entries.count + 1)).map({ "F\($0)" }) {
                let draft = PatientWikiFactDraft(kind: .medication, label: "Varfarina", text: "Varfarina 5 mg ao dia.",
                                                 source: source, quote: "varfarina 5 mg ao dia")
                #expect(throws: (any Error).self) { _ = try PatientWikiFact.bind([draft], to: wiki) }
            }
        }
    }

    @Test("without notes, the corrections text and the fingerprint are unchanged")
    func legacyCorrectionsPassThroughWithoutNotes() throws {
        try withVault { _, patient in
            #expect(PatientAIContext.complementaryCorrections(patient: patient, legacy: " \n") == " \n")
            #expect(PatientAIContext.complementaryCorrections(patient: patient, legacy: "Antiga.") == "Antiga.")
        }
    }

    @Test("the recorder writes several notes against the reopened patient")
    func recorderWritesBatch() throws {
        try withVault { vault, patient in
            let context = PatientHistoryContext(patientID: patient.patientID, patientName: "Paciente",
                                                vaultURL: vault.url, authorizationURL: vault.url)
            let written = try ComplementaryNoteRecorder.write([
                .init(kind: .rejeicao, refersTo: nil, supersedes: nil, body: "Primeira retirada sintética."),
                .init(kind: .rejeicao, refersTo: nil, supersedes: nil, body: "Segunda retirada sintética."),
            ], context: context, at: fixedDate)
            #expect(written.count == 2)
            let notes = try #require(try VaultReader().open(vault.url).patients.first).complementaryNotes
            #expect(notes.compactMap(\.verified) == written)
        }
    }

    @Test("retiring and confirming keep working after a note; regeneration is still flagged; evidence changes block")
    func retirementAndReconsiderationThroughNotes() throws {
        try withRetirementFixture(evidence: true) { vault, history, publish in
            let store = PatientWikiStore()
            var context = try PatientWikiContext.load(context: history, corrections: "")
            let summary = try publish(context, nil)
            #expect(summary.evidenceFingerprint == context.evidenceFingerprint)
            let problem = summary.proposals[0], warfarin = summary.proposals[1]
            #expect(warfarin.draft.label == "Varfarina")

            // Retire: authenticate (caller), write the note, then save review.json.
            let request = ComplementaryNotes.retirementRequest(for: warfarin, context: context, note: "Medicamento da mãe.")
            #expect(request.kind == .rejeicao && request.refersTo == draftIdentity.encounterID)
            #expect(request.body == """
                Retirada da proposta da IA (Medicamentos em uso): Varfarina
                Texto proposto: Uso relatado.
                Trecho citado: "Relata varfarina 5 mg ao dia."
                Fonte: Consulta de 2026-08-31
                Observação do médico: Medicamento da mãe.
                """)
            let retirement = try #require(try ComplementaryNoteRecorder.write([request], context: history, at: fixedDate).first)
            var bytes = try store.loadReviews(for: context.patient).1
            // The review sheet still holds the context read before the note.
            try PatientIPSReviewService.save(original: warfarin, decision: .rejected, note: "Medicamento da mãe.",
                summary: summary, context: context, historyContext: history, expectedReviews: bytes, reviewer: "Dra. Sintética")
            context = try PatientWikiContext.load(context: history, corrections: "")
            var reviews: PatientWikiReviews
            (reviews, bytes) = try store.loadReviews(for: context.patient)
            #expect(ComplementaryNotes.retirementNote(for: warfarin, in: context.patient.complementaryNotes) == retirement)
            #expect(ComplementaryNotes.unrecordedRetirements(reviews: reviews, statuses: context.patient.complementaryNotes).isEmpty)
            #expect(context.input.contains("[\(retirement.metadata.complementaryID)] Rejeição"))

            // The note asks for regeneration but leaves the evidence, and so the review, unchanged.
            #expect(PatientWikiView.needsGeneration(summarySourceFingerprint: summary.sourceFingerprint,
                summaryPromptVersion: summary.promptVersion, sourceFingerprint: context.fingerprint,
                currentPromptVersion: PatientWikiGeneration.prompt.id))
            #expect(summary.allowsReview(in: context))
            try PatientIPSReviewService.save(original: problem, decision: .accepted, note: "",
                summary: summary, context: context, historyContext: history, expectedReviews: bytes, reviewer: "Dra. Sintética")
            bytes = try store.loadReviews(for: context.patient).1
            let second = try #require(try ComplementaryNoteRecorder.write(
                [ComplementaryNotes.retirementRequest(for: problem, context: context, note: nil)], context: history,
                at: fixedDate.addingTimeInterval(30)).first)
            try PatientIPSReviewService.save(original: problem, decision: .rejected, note: "",
                summary: summary, context: context, historyContext: history, expectedReviews: bytes, reviewer: "Dra. Sintética")
            bytes = try store.loadReviews(for: context.patient).1

            // Reconsidering a retirement cancels its note first; the note stays visible as superseded.
            context = try PatientWikiContext.load(context: history, corrections: "")
            let annulment = try #require(try ComplementaryNoteRecorder.write(
                [ComplementaryNotes.annulmentRequest(for: retirement, fact: warfarin)], context: history,
                at: fixedDate.addingTimeInterval(60)).first)
            try PatientIPSReviewService.save(original: warfarin, decision: .accepted, note: "Conferido com o paciente.",
                summary: summary, context: context, historyContext: history, expectedReviews: bytes, reviewer: "Dra. Sintética")
            bytes = try store.loadReviews(for: context.patient).1
            #expect(annulment.metadata.supersedes == retirement.metadata.complementaryID)
            context = try PatientWikiContext.load(context: history, corrections: "")
            #expect(ComplementaryNotes.retirementNote(for: warfarin, in: context.patient.complementaryNotes) == nil)
            #expect(ComplementaryNotes.retirementNote(for: problem, in: context.patient.complementaryNotes) == second)
            #expect(!context.input.contains("[\(retirement.metadata.complementaryID)]"))
            #expect(context.input.contains("[\(annulment.metadata.complementaryID)] Informação"))
            let historyEntries = try PatientHistoryReader().load(patient: context.patient).entries
            #expect(historyEntries.first { $0.id == retirement.metadata.complementaryID }?.status
                    == "Substituída por \(annulment.metadata.complementaryID)")

            // New evidence (an addendum) still blocks review until regeneration.
            let patient = try #require(try VaultReader().open(vault.url).patients.first)
            _ = try ClinicalAddendumWriter().add(patient: patient, encounter: patient.encounters[0],
                identity: AddendumIdentity(addendumID: "add_0198f5d5-0000-7000-8000-000000000001",
                                           eventID: "evt_0198f5d6-0000-7000-8000-000000000001"),
                reason: "Complemento sintético", body: "Adendo sintético.", createdAt: fixedDate.addingTimeInterval(90))
            context = try PatientWikiContext.load(context: history, corrections: "")
            #expect(!summary.allowsReview(in: context))
            #expect(throws: PatientAIIssue.changed) {
                try PatientIPSReviewService.save(original: problem, decision: .accepted, note: "",
                    summary: summary, context: context, historyContext: history, expectedReviews: bytes, reviewer: "Dra. Sintética")
            }
        }
    }

    @Test("a summary without the evidence fingerprint keeps the full comparison")
    func summaryWithoutEvidenceKeepsFullComparison() throws {
        try withRetirementFixture(evidence: false) { _, history, publish in
            let store = PatientWikiStore()
            var context = try PatientWikiContext.load(context: history, corrections: "")
            let summary = try publish(context, nil)
            #expect(summary.evidenceFingerprint == nil)
            #expect(!String(decoding: summary.persistedData, as: UTF8.self).contains("evidence_fingerprint"))
            #expect(summary.allowsReview(in: context))
            _ = try ComplementaryNoteRecorder.write(
                [ComplementaryNotes.retirementRequest(for: summary.proposals[1], context: context, note: nil)],
                context: history, at: fixedDate)
            context = try PatientWikiContext.load(context: history, corrections: "")
            #expect(!summary.allowsReview(in: context))
            let bytes = try store.loadReviews(for: context.patient).1
            #expect(throws: PatientAIIssue.changed) {
                try PatientIPSReviewService.save(original: summary.proposals[1], decision: .rejected, note: "",
                    summary: summary, context: context, historyContext: history, expectedReviews: bytes, reviewer: "Dra. Sintética")
            }
        }
    }

    private typealias Publish = (PatientWikiContext, Data?) throws -> PatientWikiSummary

    private func withRetirementFixture(evidence: Bool,
                                       _ body: (VaultSummary, PatientHistoryContext, Publish) throws -> Void) throws {
        try withVault { vault, initial in
            _ = try ClinicalDraftCreator().create(in: initial, identity: draftIdentity, startedAt: fixedDate)
            var patient = try #require(try VaultReader().open(vault.url).patients.first)
            _ = try ClinicalDraftSaver().save(encounter: patient.encounters[0], patientID: patient.patientID,
                body: "Hipertensão arterial crônica em acompanhamento.\nRelata varfarina 5 mg ao dia.\n",
                updatedAt: fixedDate.addingTimeInterval(60))
            patient = try #require(try VaultReader().open(vault.url).patients.first)
            _ = try ClinicalFinalizer().finalize(
                patient: patient, encounter: patient.encounters[0],
                identity: FinalizationIdentity(eventID: "evt_0198f5d4-0000-7000-8000-000000000001"),
                finalizedAt: fixedDate.addingTimeInterval(300)
            )
            let history = PatientHistoryContext(patientID: initial.patientID, patientName: "Paciente",
                                                vaultURL: vault.url, authorizationURL: vault.url)
            let drafts: [PatientWikiFactDraft] = [
                .init(kind: .problem, label: "Hipertensão arterial", text: "Em acompanhamento.", source: "F1",
                      quote: "Hipertensão arterial crônica em acompanhamento.", clinicalStatus: "active",
                      certainty: "confirmed", ips: .init(course: "chronic")),
                .init(kind: .medication, label: "Varfarina", text: "Uso relatado.", source: "F1",
                      quote: "Relata varfarina 5 mg ao dia.", clinicalStatus: "active", medicationUse: "reported",
                      dosage: "5 mg", ips: .init(frequency: "1 vez/dia", route: "Via oral")),
            ]
            try body(vault, history) { context, expected in
                let facts = try PatientWikiFact.bind(drafts, to: context)
                return try PatientWikiStore().saveSummary(for: context.patient, input: PatientWikiSummaryInput(
                    markdown: "# Resumo breve\n\nRegistro sintético. [F1]", sourceFingerprint: context.fingerprint,
                    model: "synthetic", generatedAt: "2026-08-31T12:10:00Z", sources: [facts[0].source],
                    overview: "Registro sintético.", exclusions: context.exclusions, proposals: facts,
                    promptVersion: AIPromptCatalog.patientWiki.id,
                    evidenceFingerprint: evidence ? context.evidenceFingerprint : nil),
                    expectedData: expected, expectedCorrectionsData: nil)
            }
        }
    }

    @Test("an edit that replaces a wording is not an unrecorded retirement")
    func replacedWordingIsNotARetirement() throws {
        let original = try makeFact(label: "Hipertensão")
        var edited = original; edited.draft.label = "Hipertensão arterial"
        var reviews = PatientWikiReviews(patientID: original.patientID)
        reviews.records = [
            PatientWikiReview(fact: original, decision: .rejected, reviewer: "Dra.", reviewedAt: "2026-08-31T12:00:00Z"),
            PatientWikiReview(fact: edited, decision: .accepted, reviewer: "Dra.", reviewedAt: "2026-08-31T12:00:00Z",
                              replacesFactID: original.id),
        ]
        #expect(ComplementaryNotes.unrecordedRetirements(reviews: reviews, statuses: []).isEmpty)
        reviews.records.append(PatientWikiReview(fact: edited, decision: .rejected, reviewer: "Dra.",
                                                 reviewedAt: "2026-08-31T12:01:00Z"))
        #expect(ComplementaryNotes.unrecordedRetirements(reviews: reviews, statuses: []).map(\.fact.id) == [edited.id])
    }

    private func makeFact(label: String) throws -> PatientWikiFact {
        let patient = PatientSummary(patientID: "pt_0198f5c2-0000-7000-8000-000000000001",
                                     url: URL(fileURLWithPath: "/synthetic"), record: nil, rawAssets: [], encounters: [])
        let entry = PatientHistoryEntry(id: draftIdentity.encounterID, title: "Consulta", timestamp: "2026-08-31T12:00:00Z",
            status: "Finalizada", text: "Hipertensão arterial crônica em acompanhamento.",
            source: "content/notes/final/synthetic.md", assetID: nil, issue: nil)
        let context = try PatientWikiContext.make(patient: patient, entries: [entry], corrections: "")
        return try #require(try PatientWikiFact.bind([.init(kind: .problem, label: label, text: "Em acompanhamento.",
            source: "F1", quote: "Hipertensão arterial crônica em acompanhamento.", clinicalStatus: "active",
            certainty: "confirmed", ips: .init(course: "chronic"))], to: context).first)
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
