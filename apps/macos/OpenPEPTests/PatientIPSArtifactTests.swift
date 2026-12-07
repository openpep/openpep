// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("IPS publicado em versões")
struct PatientIPSArtifactTests {
    /// The golden fixture records the prompt that proposed its items; older ids stay resolvable.
    static let fixturePrompt = "openpep/patient-wiki-pt-BR@4"
    @Test("v0001 then v0002: chained by relatesTo, lean, deterministic and logged with file evidence")
    func publishesChainedVersions() throws {
        try withPublishingVault { vault, history, setup in
            let publisher = PatientIPSPublisher()
            let first = try publisher.publish(context: setup.context, reviews: setup.reviews([0]),
                summary: setup.summary, author: author, publishedAt: fixedDate.addingTimeInterval(600))
            #expect(first.version == 1 && first.url.lastPathComponent == "v0001.json")
            let firstData = try Data(contentsOf: first.url)
            #expect(firstData == first.data)

            let bundle = try json(firstData)
            let resources = try entries(bundle)
            #expect(resources.first?["resourceType"] as? String == "Composition")
            #expect(!resources.contains { ["Provenance", "DocumentReference"].contains($0["resourceType"] as? String ?? "") })
            let text = String(decoding: firstData, as: UTF8.self)
            // No proprietary extension: the only extension is FHIR's data-absent-reason.
            #expect(!text.contains("Evidências da revisão"))
            #expect(text.components(separatedBy: "\"url\"").count == text.components(separatedBy: "data-absent-reason").count)
            let composition = try #require(resources.first)
            #expect(composition["relatesTo"] == nil)
            let sections = try #require(composition["section"] as? [[String: Any]])
            #expect(sections.map(sectionCode) == ["11450-4", "48765-2", "10160-0"])
            #expect(sections.filter { $0["emptyReason"] != nil }.map(sectionCode) == ["48765-2", "10160-0"])
            let condition = try #require(resources.first { $0["resourceType"] as? String == "Condition" })
            let code = try #require(condition["code"] as? [String: Any])
            let coding = try #require((code["coding"] as? [[String: String]])?.first)
            let display = try #require(PatientIPSTerminology.bundled?.names["38341003"])
            #expect(coding == ["system": PatientIPSTerminology.system, "version": PatientIPSTerminology.version,
                               "code": "38341003", "display": display])
            #expect(code["text"] as? String == "Hipertensão arterial")

            // Same input, same bytes; nothing accepted is waiting.
            let rebuilt = try PatientWikiExport.ipsDocument(context: setup.context, reviews: setup.reviews([0]),
                author: author, timestamp: first.publishedAt, version: 1, previousCompositionIdentifier: nil)
            #expect(rebuilt.data == firstData)
            #expect(!PatientIPSArtifact.hasUnpublishedChanges(first, context: setup.context, reviews: setup.reviews([0])))
            #expect(PatientIPSArtifact.hasUnpublishedChanges(first, context: setup.context, reviews: setup.reviews([0, 1])))

            let lines = try validationLines(vault)
            #expect(lines.count == 2)
            let item = lines[0], published = lines[1]
            let fact = setup.facts[0]
            #expect(item["type"] as? String == "item" && item["version"] as? String == "v0001.json")
            #expect(item["item_key"] as? String == fact.id && item["decision"] as? String == "accepted")
            #expect(item["section"] as? String == "11450-4")
            let conditionID = try #require(condition["id"] as? String)
            #expect(item["resource"] as? String == "urn:uuid:" + conditionID)
            #expect(item["validated_by"] as? String == reviewer && item["validated_at"] as? String == reviewedAt)
            let evidence = try #require(item["evidence"] as? [String: String])
            let sourceBytes = try Data(contentsOf: setup.patientURL.appending(path: fact.source.path))
            #expect(evidence == ["source_id": fact.source.id, "path": fact.source.path,
                                 "file_sha256": PatientAIContext.digest(sourceBytes)])
            #expect(evidence["file_sha256"] != fact.source.sha256)
            #expect(item["proposed_by"] as? [String: String] == ["model": "synthetic-model",
                                                                 "prompt_version": Self.fixturePrompt])
            let terminology = try #require(item["terminology"] as? [String: Any])
            #expect(terminology["mapping"] as? String == "openpep-pt-labels@1" && terminology["probability"] == nil)
            #expect(terminology["code"] as? String == "38341003" && terminology["version"] as? String == PatientIPSTerminology.version)
            #expect(published["type"] as? String == "published" && published["sha256"] as? String == first.sha256)
            #expect(published["previous_sha256"] == nil && published["published_by"] as? String == author)
            #expect(published["composition_identifier"] as? String == first.compositionIdentifier)
            #expect(PatientAIContext.digest(firstData) == first.sha256)

            // v0002 adds a decision-coded problem and a procedure kept only in the section narrative.
            let second = try publisher.publish(context: setup.context, reviews: setup.reviews([0, 1, 2, 3]),
                summary: setup.summary, author: author, publishedAt: fixedDate.addingTimeInterval(900))
            #expect(second.version == 2 && second.url.lastPathComponent == "v0002.json")
            #expect(try Data(contentsOf: first.url) == firstData)
            let relation = try #require((try entries(json(second.data)).first?["relatesTo"] as? [[String: Any]])?.first)
            #expect(relation["code"] as? String == "replaces")
            #expect((relation["targetIdentifier"] as? [String: String])?["value"] == first.compositionIdentifier)
            #expect(second.previousCompositionIdentifier == first.compositionIdentifier)
            #expect(second.compositionIdentifier != first.compositionIdentifier)
            let after = try validationLines(vault)
            #expect(after.count == 7 && after.prefix(2).map { $0["version"] as? String } == ["v0001.json", "v0001.json"])
            #expect(after[6]["previous_sha256"] as? String == first.sha256 && after[6]["sha256"] as? String == second.sha256)
            let medication = try #require(after[2...5].first { $0["item_key"] as? String == setup.facts[1].id })
            #expect(medication["section"] as? String == "10160-0" && medication["terminology"] == nil)
            let procedure = try #require(after[2...5].first { $0["item_key"] as? String == setup.facts[3].id })
            #expect(procedure["narrative_only"] as? Bool == true && procedure["resource"] == nil)
            #expect(procedure["section"] as? String == "47519-4")
            #expect((procedure["terminology"] as? [String: Any])?["code"] as? String == "38102005")
            let decided = try #require(after[2...5].first { $0["item_key"] as? String == setup.facts[2].id })
            #expect((decided["terminology"] as? [String: Any])?["probability"] as? Double == 0.8)

            let reopened = try #require(try VaultReader().open(vault.url).patients.first)
            #expect(reopened.ips == .published(second))
            // The same bytes are the golden fixture read by protocol-schema and vaultctl.
            let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appending(path: "fixtures/ips-artifact-v1/valid/ips")
            for path in ["versions/v0001.json", "versions/v0002.json", "validations.ndjson"] {
                #expect(try Data(contentsOf: setup.patientURL.appending(path: "ips/" + path))
                        == Data(contentsOf: fixture.appending(path: path)), "\(path)")
            }
            _ = history
        }
    }

    @Test("an existing version is never replaced, and the race leaves the IPS marked altered")
    func refusesOverwrite() throws {
        try withPublishingVault { vault, _, setup in
            let concurrent = Data("{}".utf8)
            let publisher = PatientIPSPublisher(faultInjector: { step in
                guard step == .temporaryVersionWritten else { return }
                try concurrent.write(to: setup.patientURL.appending(path: "ips/versions/v0001.json"))
            })
            #expect(throws: (any Error).self) {
                _ = try publisher.publish(context: setup.context, reviews: setup.reviews([0]), summary: setup.summary,
                                          author: author, publishedAt: fixedDate)
            }
            #expect(try Data(contentsOf: setup.patientURL.appending(path: "ips/versions/v0001.json")) == concurrent)
            #expect(!FileManager.default.fileExists(atPath: setup.patientURL.appending(path: "ips/validations.ndjson").path))
            let patient = try #require(try VaultReader().open(vault.url).patients.first)
            guard case .altered = patient.ips else { Issue.record("IPS não marcado como alterado"); return }
            #expect(throws: VaultValidationIssue.self) {
                _ = try PatientIPSPublisher().publish(context: setup.context, reviews: setup.reviews([0]),
                    summary: setup.summary, author: author, publishedAt: fixedDate)
            }
        }
    }

    @Test("a failed append removes the new version and leaves the log and earlier versions untouched")
    func appendFailureRollsBack() throws {
        try withPublishingVault { vault, _, setup in
            let failing = PatientIPSPublisher(faultInjector: { step in
                if step == .versionPublished { throw SyntheticPublicationFailure() }
            })
            #expect(throws: SyntheticPublicationFailure.self) {
                _ = try failing.publish(context: setup.context, reviews: setup.reviews([0]), summary: setup.summary,
                                        author: author, publishedAt: fixedDate)
            }
            #expect(!FileManager.default.fileExists(atPath: setup.patientURL.appending(path: "ips").path))

            let first = try PatientIPSPublisher().publish(context: setup.context, reviews: setup.reviews([0]),
                summary: setup.summary, author: author, publishedAt: fixedDate)
            let log = setup.patientURL.appending(path: "ips/validations.ndjson")
            let logBytes = try Data(contentsOf: log)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: log.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: log.path) }
            #expect(throws: (any Error).self) {
                _ = try PatientIPSPublisher().publish(context: setup.context, reviews: setup.reviews([0, 1]),
                    summary: setup.summary, author: author, publishedAt: fixedDate.addingTimeInterval(60))
            }
            #expect(!FileManager.default.fileExists(atPath: setup.patientURL.appending(path: "ips/versions/v0002.json").path))
            #expect(try Data(contentsOf: log) == logBytes)
            #expect(try #require(try VaultReader().open(vault.url).patients.first).ips == .published(first))
        }
    }

    @Test("the published coding is the reviewed one, not a later decision re-coding of the same fact")
    func publishesReviewedCoding() throws {
        try withPublishingVault { _, _, setup in
            let reviewed = setup.facts[2]
            #expect(reviewed.terminology?.code == "59621000")
            var recoded = reviewed
            recoded.terminology = try decisionCoding("38341003", probability: 0.6)
            #expect(recoded.id == reviewed.id && recoded != reviewed)
            // The regenerated summary proposes the same fact with another decision coding.
            let regenerated = try PatientWikiStore().saveSummary(for: setup.context.patient, input: PatientWikiSummaryInput(
                markdown: "# Resumo breve\n\nRegenerado. [F1]", sourceFingerprint: setup.context.fingerprint,
                model: "synthetic-model-2", generatedAt: "2026-08-31T13:00:00Z", sources: [reviewed.source],
                overview: "Regenerado.", exclusions: setup.context.exclusions, proposals: [recoded],
                promptVersion: Self.fixturePrompt), expectedData: setup.summary.persistedData,
                expectedCorrectionsData: nil)
            let publication = try PatientIPSPublisher().publish(context: setup.context, reviews: setup.reviews([2]),
                summary: regenerated, author: author, publishedAt: fixedDate)
            let condition = try #require(try entries(json(publication.data)).first { $0["resourceType"] as? String == "Condition" })
            let coding = try #require(((condition["code"] as? [String: Any])?["coding"] as? [[String: String]])?.first)
            #expect(coding["code"] == "59621000" && coding["version"] == PatientIPSTerminology.version)
            #expect(!String(decoding: publication.data, as: UTF8.self).contains("38341003"))
            let item = try #require(publication.items.first)
            let display = try #require(PatientIPSTerminology.bundled?.names["59621000"])
            #expect(item.terminology == .init(system: PatientIPSTerminology.system, version: PatientIPSTerminology.version,
                code: "59621000", display: display,
                mapping: "decision/openAI/synthetic-coder@1", probability: 0.8))
            // The regenerated summary did not propose exactly the reviewed fact: no attribution is guessed.
            #expect(item.proposedBy == nil)
        }
    }

    @Test("a fact retired by a note in force is left out even while review.json still accepts it")
    func excludesRetiredFacts() throws {
        try withPublishingVault { vault, history, setup in
            let warfarin = setup.facts[1]
            let retirement = try #require(try ComplementaryNoteRecorder.write(
                [ComplementaryNotes.retirementRequest(for: warfarin, context: setup.context, note: nil)],
                context: history, at: fixedDate).first)
            var context = try PatientWikiContext.load(context: history, corrections: "")
            let reviews = setup.reviews([0, 1])
            #expect(reviews.accepted(in: context).contains(warfarin))
            let first = try PatientIPSPublisher().publish(context: context, reviews: reviews, summary: setup.summary,
                                                          author: author, publishedAt: fixedDate)
            #expect(first.items.map(\.itemKey) == [setup.facts[0].id])
            let sections = try #require(try entries(json(first.data)).first?["section"] as? [[String: Any]])
            #expect(sections.first { sectionCode($0) == "10160-0" }?["emptyReason"] != nil)
            #expect(!String(decoding: first.data, as: UTF8.self).contains("Varfarina"))

            // Annulling the retirement brings the accepted fact back.
            _ = try ComplementaryNoteRecorder.write([ComplementaryNotes.annulmentRequest(for: retirement, fact: warfarin)],
                                                    context: history, at: fixedDate.addingTimeInterval(60))
            context = try PatientWikiContext.load(context: history, corrections: "")
            let latest = try #require(try VaultReader().open(vault.url).patients.first?.ips.publication)
            #expect(PatientIPSArtifact.hasUnpublishedChanges(latest, context: context, reviews: reviews))
            let second = try PatientIPSPublisher().publish(context: context, reviews: reviews, summary: setup.summary,
                                                           author: author, publishedAt: fixedDate.addingTimeInterval(120))
            #expect(Set(second.items.compactMap(\.itemKey)) == [setup.facts[0].id, warfarin.id])
        }
    }

    @Test("edited, deleted and extra versions and an edited log mark only the IPS as altered")
    func detectsDamageInIsolation() throws {
        try withPublishingVault { vault, history, setup in
            _ = try ComplementaryNoteRecorder.write([.init(kind: .informacao, refersTo: nil, supersedes: nil,
                body: "Informação sintética.")], context: history, at: fixedDate)
            let context = try PatientWikiContext.load(context: history, corrections: "")
            _ = try PatientIPSPublisher().publish(context: context, reviews: setup.reviews([0]), summary: setup.summary,
                                                  author: author, publishedAt: fixedDate)
            let second = try PatientIPSPublisher().publish(context: context, reviews: setup.reviews([0, 1]),
                summary: setup.summary, author: author, publishedAt: fixedDate.addingTimeInterval(60))
            let versions = setup.patientURL.appending(path: "ips/versions")
            let v1 = versions.appending(path: "v0001.json"), v2 = versions.appending(path: "v0002.json")
            let log = setup.patientURL.appending(path: "ips/validations.ndjson")
            let original = (v1: try Data(contentsOf: v1), v2: try Data(contentsOf: v2), log: try Data(contentsOf: log))

            func expectAltered(_ rule: String) throws {
                let opened = try VaultReader().open(vault.url)
                #expect(opened.unavailablePatients.isEmpty, "\(rule)")
                let patient = try #require(opened.patients.first)
                guard case .altered = patient.ips else { Issue.record("IPS íntegro após \(rule)"); return }
                if case .verified = patient.encounters[0].finalizationStatus {} else { Issue.record("Consulta afetada: \(rule)") }
                #expect(patient.complementaryNotes.allSatisfy { $0.verified != nil }, "\(rule)")
            }
            try FileManager.default.createDirectory(at: versions.appending(path: ".DS_Store-dir-test"), withIntermediateDirectories: false)
            try expectAltered("diretório estranho")
            try FileManager.default.removeItem(at: versions.appending(path: ".DS_Store-dir-test"))
            try Data().write(to: versions.appending(path: ".DS_Store"))
            #expect(try #require(try VaultReader().open(vault.url).patients.first).ips == .published(second))

            try Data(String(decoding: original.v1, as: UTF8.self).replacingOccurrences(of: "Hipertensão", with: "Hipotensão").utf8).write(to: v1)
            try expectAltered("versão editada")
            try original.v1.write(to: v1)
            try FileManager.default.removeItem(at: v2)
            try expectAltered("versão apagada")
            try original.v2.write(to: v2)
            try original.v2.write(to: versions.appending(path: "v0003.json"))
            try expectAltered("versão extra")
            try FileManager.default.removeItem(at: versions.appending(path: "v0003.json"))
            try Data(String(decoding: original.log, as: UTF8.self).replacingOccurrences(of: reviewer, with: "Outra Pessoa").utf8).write(to: log)
            try expectAltered("validação editada")
            try original.log.dropLast().write(to: log)
            try expectAltered("validação truncada")
            try original.log.write(to: log)
            #expect(try #require(try VaultReader().open(vault.url).patients.first).ips == .published(second))
        }
    }

    @Test("publishing from disk, exporting the stored version as is, and refusing a destination in the vault")
    func publishesAndExportsFromDisk() throws {
        try withPublishingVault { vault, history, setup in
            let store = PatientWikiStore()
            try store.saveReviews(setup.reviews([0, 1]).records, for: setup.context.patient, expectedData: nil,
                                  validateSources: {})
            let parent = vault.url.deletingLastPathComponent()
            #expect(throws: VaultValidationIssue.self) {
                _ = try PatientIPSActions.exportLatest(historyContext: history, to: parent)
            }
            let publication = try PatientIPSActions.publish(historyContext: history, author: author,
                                                            at: fixedDate.addingTimeInterval(600))
            #expect(publication.version == 1 && publication.items.count == 2)
            let exported = try PatientIPSActions.exportLatest(historyContext: history, to: parent)
            #expect(try Data(contentsOf: exported.appending(path: "ips.json")) == publication.data)
            let readme = try String(contentsOf: exported.appending(path: "LEIA-ME.txt"), encoding: .utf8)
            #expect(readme.contains("não foi verificada por validador oficial"))
            #expect(throws: VaultValidationIssue.self) {
                _ = try PatientIPSActions.exportLatest(historyContext: history, to: vault.url.appending(path: "patients"))
            }
            // Nothing changed since: a second publication would be an identical, undeletable version.
            let context = try PatientWikiContext.load(context: history, corrections: "")
            #expect(!PatientIPSArtifact.hasUnpublishedChanges(publication, context: context,
                                                              reviews: try store.loadReviews(for: context.patient).0))
            #expect(throws: VaultValidationIssue.self) {
                _ = try PatientIPSActions.publish(historyContext: history, author: author, at: fixedDate.addingTimeInterval(700))
            }
            #expect(!FileManager.default.fileExists(atPath: setup.patientURL.appending(path: "ips/versions/v0002.json").path))
        }
    }

    @Test("patient export, verified backup and restore carry ips/; an altered IPS blocks both; trash keeps it")
    func exportBackupAndTrashCarryIPS() throws {
        try withPublishingVault { vault, _, setup in
            let publication = try PatientIPSPublisher().publish(context: setup.context, reviews: setup.reviews([0]),
                summary: setup.summary, author: author, publishedAt: fixedDate)
            let patientID = setup.context.patient.patientID
            let parent = vault.url.deletingLastPathComponent()
            let exported = try ClinicalExportService().export(scope: .patient(patientID: patientID),
                from: vault.url, to: parent.appending(path: "exportacao"))
            #expect(try Data(contentsOf: exported.directoryURL.appending(path: "ips/versions/v0001.json")) == publication.data)
            #expect(try Data(contentsOf: exported.directoryURL.appending(path: "ips/validations.ndjson"))
                    == Data(contentsOf: setup.patientURL.appending(path: "ips/validations.ndjson")))
            let index = try String(contentsOf: exported.directoryURL.appending(path: "index.html"), encoding: .utf8)
            #expect(index.contains("IPS publicado") && index.contains("Versão 1"))

            let backup = try VaultBackupService().create(from: vault.url, to: parent.appending(path: "backup"))
            let restored = try VaultBackupService().restore(from: backup.packageURL, to: parent.appending(path: "restaurado"))
            let restoredPatient = try #require(try VaultReader().open(restored.vaultURL).patients.first)
            #expect(restoredPatient.ips.publication?.data == publication.data)
            #expect(restoredPatient.ips.publication?.version == 1)

            // Removing an empty draft leaves the published IPS as it was.
            let opened = try VaultReader().open(vault.url)
            let draft = try ClinicalDraftCreator().create(in: try #require(opened.patients.first),
                identity: ClinicalDraftCreationIdentity(encounterID: "enc_0198f5d1-0000-7000-8000-000000000002",
                    noteID: "note_0198f5d3-0000-7000-8000-000000000002", syntheticActorID: "usr_0198f4a0-0000-7000-8000-000000000002"),
                startedAt: fixedDate.addingTimeInterval(900))
            let reopened = try VaultReader().open(vault.url)
            let current = try #require(reopened.patients.first)
            let encounter = try #require(current.encounters.first { $0.metadata.encounterID == draft.metadata.encounterID })
            _ = try DraftTrashService().discard(in: reopened, patient: current, encounter: encounter,
                expectedData: Data(contentsOf: encounter.url), at: fixedDate.addingTimeInterval(960))
            #expect(try #require(try VaultReader().open(vault.url).patients.first).ips == .published(publication))

            try Data("{}".utf8).write(to: publication.url)
            #expect(throws: VaultValidationIssue.self) {
                _ = try ClinicalExportService().export(scope: .patient(patientID: patientID),
                    from: vault.url, to: parent.appending(path: "exportacao-2"))
            }
            #expect(throws: VaultValidationIssue.self) {
                _ = try VaultBackupService().create(from: vault.url, to: parent.appending(path: "backup-2"))
            }
            // One consultation's export does not carry patient-level records.
            #expect(throws: Never.self) {
                _ = try ClinicalExportService().export(scope: .encounter(patientID: patientID,
                    encounterID: "enc_0198f5d1-0000-7000-8000-000000000001"),
                    from: vault.url, to: parent.appending(path: "exportacao-consulta"))
            }
        }
    }

    @Test("a problem's CID-10 travels in the export as a second coding, with no CodeSystem version claimed")
    func cid10Coding() throws {
        try withPublishingVault { _, _, setup in
            var problem = setup.facts[0]
            problem.classification = PatientCID10.coding(code: "I10", mapping: PatientCID10.professional)
            let reviews = PatientWikiReviews(schema: "openpep/wiki-reviews@2", patientID: setup.context.patient.patientID,
                records: [PatientWikiReview(fact: problem, decision: .accepted, reviewer: reviewer, reviewedAt: reviewedAt)])
            let data = try PatientWikiExport.ips(context: setup.context, reviews: reviews, author: reviewer, date: fixedDate)
            let bundle = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let resources = (bundle["entry"] as? [[String: Any]] ?? []).compactMap { $0["resource"] as? [String: Any] }
            let condition = try #require(resources.first { $0["resourceType"] as? String == "Condition" })
            let codings = try #require((condition["code"] as? [String: Any])?["coding"] as? [[String: Any]])
            let cid = try #require(codings.last)
            #expect(cid["system"] as? String == "https://terminologia.saude.gov.br/fhir/CodeSystem/BRCID10")
            #expect(cid["code"] as? String == "I10" && cid["display"] as? String == "Hipertensão essencial (primária)")
            #expect(cid["version"] == nil)
            // Without a CID-10, the coding stays exactly as before.
            let plain = try PatientWikiExport.ips(context: setup.context, reviews: setup.reviews([0]), author: reviewer, date: fixedDate)
            #expect(!String(decoding: plain, as: UTF8.self).contains("BRCID10"))
        }
    }

    @Test("a medication goes out with its OBM product code, without a version")
    func medicationCoding() throws {
        try withPublishingVault { _, _, setup in
            let data = try PatientWikiExport.ips(context: setup.context, reviews: setup.reviews([1]), author: reviewer, date: fixedDate)
            let bundle = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let resources = (bundle["entry"] as? [[String: Any]] ?? []).compactMap { $0["resource"] as? [String: Any] }
            let statement = try #require(resources.first { $0["resourceType"] as? String == "MedicationStatement" })
            let medication = try #require(statement["medicationCodeableConcept"] as? [String: Any])
            #expect(medication["text"] as? String == "Varfarina")
            let coding = try #require((medication["coding"] as? [[String: Any]])?.first)
            #expect(coding["system"] as? String == "https://terminologia.saude.gov.br/fhir/CodeSystem/BRObmVMP")
            #expect(coding["code"] as? String == "@brasil13905196350" && coding["display"] as? String == "Varfarina 5 mg comprimido")
            #expect(coding["version"] == nil)
        }
    }

    // MARK: - Fixture

    struct Setup {
        let patientURL: URL
        let context: PatientWikiContext
        let facts: [PatientWikiFact]
        let summary: PatientWikiSummary

        func reviews(_ indexes: [Int]) -> PatientWikiReviews {
            PatientWikiReviews(schema: "openpep/wiki-reviews@2", patientID: context.patient.patientID,
                records: indexes.map { PatientWikiReview(fact: facts[$0], decision: .accepted, reviewer: reviewer,
                                                         reviewedAt: reviewedAt) })
        }
    }

    @Test("approval happens at export: the current IPS is published once, without what the wiki dropped")
    func approvesCurrentAtExport() throws {
        try withPublishingVault { _, history, setup in
            let store = PatientWikiStore()
            // An earlier acceptance of a fact the rebuilt wiki no longer proposes.
            try store.saveReviews(setup.reviews([3]).records, for: setup.context.patient, expectedData: nil,
                                  validateSources: {})
            let rebuilt = try store.saveSummary(for: setup.context.patient, input: PatientWikiSummaryInput(
                markdown: "# Resumo breve\n\nRegistro sintético refeito. [F1]", sourceFingerprint: setup.context.fingerprint,
                model: "synthetic-model", generatedAt: "2026-08-31T12:20:00Z", sources: [setup.facts[0].source],
                overview: "Registro sintético refeito.", exclusions: setup.context.exclusions,
                proposals: [setup.facts[0], setup.facts[1]], promptVersion: Self.fixturePrompt),
                expectedData: setup.summary.persistedData, expectedCorrectionsData: nil)
            let (reviews, bytes) = try store.loadReviews(for: setup.context.patient)
            #expect(Set(reviews.current(for: rebuilt, in: setup.context).map(\.id)) == [setup.facts[0].id, setup.facts[1].id])

            // Showing the current IPS reads only.
            let preview = String(decoding: try PatientWikiExport.ipsPreview(context: setup.context, reviews: reviews,
                                                                             summary: rebuilt, date: fixedDate), as: UTF8.self)
            #expect(preview.contains("Varfarina") && !preview.contains("Colecistectomia"))
            #expect(try store.loadReviews(for: setup.context.patient).1 == bytes)
            #expect(!FileManager.default.fileExists(atPath: setup.patientURL.appending(path: "ips").path))

            let publication = try PatientIPSActions.approveCurrent(historyContext: history, author: author,
                                                                   at: fixedDate.addingTimeInterval(600))
            #expect(publication.version == 1)
            #expect(Set(publication.items.compactMap(\.itemKey)) == [setup.facts[0].id, setup.facts[1].id])
            // The boxes on screen hold what the exported file holds, one short line per entry.
            let approvedReviews = try store.loadReviews(for: setup.context.patient).0
            let board = PatientIPSBoard.make(facts: approvedReviews.current(for: rebuilt, in: setup.context),
                                             reviews: approvedReviews, context: setup.context)
            let card = PatientIPSCard.make(publication, isLatest: true, patientName: "Paciente", age: nil)
            for (key, code) in [("problems", "11450-4"), ("medications", "10160-0")] {
                #expect(board.box(key).lines.map(\.label) == card.grid.first { $0.id == code }?.lines.map(\.label))
            }
            #expect(board.box("medications").lines.map(\.detail) == ["5 mg · 1 vez/dia · Via oral"])
            #expect(board.box("problems").lines.allSatisfy { $0.included && $0.qualifier == nil && $0.detail.isEmpty })
            // Marks show only what changed since an export: none before the first, none right after it.
            let facts = approvedReviews.current(for: rebuilt, in: setup.context)
            #expect(!board.boxes.flatMap(\.lines).contains { $0.isNew })
            let exported = Set(publication.items.compactMap(\.itemKey))
            #expect(!PatientIPSBoard.make(facts: facts, reviews: approvedReviews, context: setup.context, exported: exported)
                .boxes.flatMap(\.lines).contains { $0.isNew })
            let partial = PatientIPSBoard.make(facts: facts, reviews: approvedReviews, context: setup.context,
                                               exported: [setup.facts[0].id])
            #expect(partial.boxes.flatMap(\.lines).filter(\.isNew).map(\.primary.id) == [setup.facts[1].id])
            #expect(PatientIPSCard.changes(current: [setup.facts[0]], since: publication) == .init(added: 0, removed: 1))
            // Exporting again with nothing changed reuses the version instead of writing a duplicate.
            let again = try PatientIPSActions.approveCurrent(historyContext: history, author: author,
                                                             at: fixedDate.addingTimeInterval(700))
            #expect(again.version == 1 && again.data == publication.data)
            #expect(!FileManager.default.fileExists(atPath: setup.patientURL.appending(path: "ips/versions/v0002.json").path))

            // An unchecked item stays listed but out of the preview and of the next export.
            let approvedBytes = try store.loadReviews(for: setup.context.patient).1
            try store.saveReviews([PatientWikiReview(fact: setup.facts[1], decision: .pending, reviewer: author,
                                                     reviewedAt: "2026-08-31T12:30:00Z")],
                                  for: setup.context.patient, expectedData: approvedBytes, validateSources: {})
            let unchecked = try store.loadReviews(for: setup.context.patient).0
            #expect(unchecked.current(for: rebuilt, in: setup.context).map(\.id).contains(setup.facts[1].id))
            #expect(unchecked.exportable(for: rebuilt, in: setup.context).map(\.id) == [setup.facts[0].id])
            let narrowed = try PatientIPSActions.approveCurrent(historyContext: history, author: author,
                                                                at: fixedDate.addingTimeInterval(800))
            #expect(narrowed.version == 2)
            #expect(Set(narrowed.items.compactMap(\.itemKey)) == [setup.facts[0].id])
        }
    }

    @Test("divergent items stop the export before any acceptance is written")
    func divergentItemsWriteNothing() throws {
        try withPublishingVault { _, history, setup in
            let store = PatientWikiStore()
            // Same subject, different certainty.
            var other = setup.facts[0]
            other.draft.certainty = "suspected"
            #expect(other.id != setup.facts[0].id)
            let divergent = [setup.facts[0], other]
            #expect(PatientWikiFact.conflictingIDs(in: divergent).count == 2)
            _ = try store.saveSummary(for: setup.context.patient, input: PatientWikiSummaryInput(
                markdown: "# Resumo breve\n\nRegistro sintético refeito. [F1]", sourceFingerprint: setup.context.fingerprint,
                model: "synthetic-model", generatedAt: "2026-08-31T12:20:00Z", sources: [setup.facts[0].source],
                overview: "Registro sintético refeito.", exclusions: setup.context.exclusions,
                proposals: divergent, promptVersion: Self.fixturePrompt),
                expectedData: setup.summary.persistedData, expectedCorrectionsData: nil)
            let before = try store.loadReviews(for: setup.context.patient).1
            #expect(throws: VaultValidationIssue.self) {
                _ = try PatientIPSActions.approveCurrent(historyContext: history, author: author, at: fixedDate)
            }
            #expect(try store.loadReviews(for: setup.context.patient).1 == before)
            #expect(!FileManager.default.fileExists(atPath: setup.patientURL.appending(path: "ips").path))
        }
    }

    private func withPublishingVault(_ body: (VaultSummary, PatientHistoryContext, Setup) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "openpep-ips-artifact-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = try VaultCreator().create(
            in: directory,
            identity: VaultCreationIdentity(vaultID: "vlt_0198f5c0-7f36-7b65-9f31-11a0d536a21f",
                                            deviceID: "dev_0198f5c1-0d8f-7f8f-82a2-0e4390d41a22"),
            createdAt: Date(timeIntervalSince1970: 0))
        let initial = try PatientCreator().createRegistered(
            in: vault.url, identity: PatientCreationIdentity(patientID: "pt_0198f5c2-0000-7000-8000-000000000001"),
            input: PatientRecordInput(fullName: "Paciente Sintético do IPS", preferredName: nil, birthDate: nil,
                                      contacts: [], identifiers: [], alerts: []),
            createdAt: fixedDate)
        let identity = ClinicalDraftCreationIdentity(encounterID: "enc_0198f5d1-0000-7000-8000-000000000001",
            noteID: "note_0198f5d3-0000-7000-8000-000000000001", syntheticActorID: "usr_0198f4a0-0000-7000-8000-000000000001")
        _ = try ClinicalDraftCreator().create(in: initial, identity: identity, startedAt: fixedDate)
        var patient = try #require(try VaultReader().open(vault.url).patients.first)
        _ = try ClinicalDraftSaver().save(encounter: patient.encounters[0], patientID: patient.patientID,
            body: "Hipertensão arterial crônica em acompanhamento.\nRelata varfarina 5 mg ao dia.\n"
                + "Pressão alta sintética em acompanhamento.\nColecistectomia realizada em 2020-02-03.\n",
            updatedAt: fixedDate.addingTimeInterval(60))
        patient = try #require(try VaultReader().open(vault.url).patients.first)
        _ = try ClinicalFinalizer().finalize(patient: patient, encounter: patient.encounters[0],
            identity: FinalizationIdentity(eventID: "evt_0198f5d4-0000-7000-8000-000000000001"),
            finalizedAt: fixedDate.addingTimeInterval(300))
        let history = PatientHistoryContext(patientID: initial.patientID, patientName: "Paciente",
                                            vaultURL: vault.url, authorizationURL: vault.url)
        let context = try PatientWikiContext.load(context: history, corrections: "")
        let drafts: [PatientWikiFactDraft] = [
            .init(kind: .problem, label: "Hipertensão arterial", text: "Em acompanhamento.", source: "F1",
                  quote: "Hipertensão arterial crônica em acompanhamento.", clinicalStatus: "active",
                  certainty: "confirmed", ips: .init(course: "chronic")),
            .init(kind: .medication, label: "Varfarina", text: "Uso relatado.", source: "F1",
                  quote: "Relata varfarina 5 mg ao dia.", clinicalStatus: "active", medicationUse: "reported",
                  dosage: "5 mg", ips: .init(frequency: "1 vez/dia", route: "Via oral")),
            .init(kind: .problem, label: "Pressão alta sintética", text: "Em acompanhamento.", source: "F1",
                  quote: "Pressão alta sintética em acompanhamento.", clinicalStatus: "active",
                  certainty: "confirmed", ips: .init(course: "chronic")),
            .init(kind: .procedure, label: "Colecistectomia", text: "Procedimento documentado.", source: "F1",
                  quote: "Colecistectomia realizada em 2020-02-03.", date: "2020-02-03", ips: .init(eventStatus: "completed")),
        ]
        let facts = try PatientWikiFact.bind(drafts, to: context,
            codings: ["Pressão alta sintética": try decisionCoding("59621000", probability: 0.8)])
        let summary = try PatientWikiStore().saveSummary(for: context.patient, input: PatientWikiSummaryInput(
            markdown: "# Resumo breve\n\nRegistro sintético. [F1]", sourceFingerprint: context.fingerprint,
            model: "synthetic-model", generatedAt: "2026-08-31T12:10:00Z", sources: [facts[0].source],
            overview: "Registro sintético.", exclusions: context.exclusions, proposals: facts,
            promptVersion: Self.fixturePrompt), expectedData: nil, expectedCorrectionsData: nil)
        try body(vault, history, Setup(patientURL: initial.url, context: context, facts: facts, summary: summary))
    }

    private func decisionCoding(_ code: String, probability: Double) throws -> PatientIPSCoding {
        PatientIPSCoding(system: PatientIPSTerminology.system, version: PatientIPSTerminology.version, code: code,
            display: try #require(PatientIPSTerminology.bundled?.names[code]),
            mapping: "decision/openAI/synthetic-coder@1", probability: probability)
    }

    private func validationLines(_ vault: VaultSummary) throws -> [[String: Any]] {
        let patient = vault.url.appending(path: "patients/pt_0198f5c2-0000-7000-8000-000000000001")
        let data = try Data(contentsOf: patient.appending(path: "ips/validations.ndjson"))
        #expect(data.last == 0x0a)
        return try data.split(separator: 0x0a).map { try json(Data($0)) }
    }

    private func json(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func entries(_ bundle: [String: Any]) throws -> [[String: Any]] {
        try #require(bundle["entry"] as? [[String: Any]]).compactMap { $0["resource"] as? [String: Any] }
    }

    private func sectionCode(_ section: [String: Any]) -> String {
        (((section["code"] as? [String: Any])?["coding"] as? [[String: Any]])?.first?["code"] as? String) ?? ""
    }

    private var fixedDate: Date { Date(timeIntervalSince1970: 1_788_177_600) }
}

private let author = "Dra. Sintética"
private let reviewer = "Dra. Sintética Revisora"
private let reviewedAt = "2026-08-31T12:20:00Z"
private struct SyntheticPublicationFailure: Error {}
