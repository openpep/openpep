// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// Accepted facts of one subject become one IPS entry; every fact keeps its validation record.
struct PatientIPSConsolidationTests {
    @Test("subjects group by kind and normalized label; dated observations and events stay apart")
    func entryKey() throws {
        func fact(_ kind: PatientWikiFactKind, _ label: String, date: String = "") -> PatientWikiFact {
            PatientWikiFact(patientID: "pt_0198f700-0000-7000-8000-000000000091",
                draft: PatientWikiFactDraft(kind: kind, label: label, text: "Texto", source: "enc", quote: "Texto", date: date),
                source: PatientWikiSource(id: "enc", path: "content/notes/final/x.md", sha256: String(repeating: "a", count: 64)))
        }
        let key = PatientWikiExport.ipsEntryKey
        #expect(key(fact(.problem, "Cefaleia recorrente", date: "2026-09-01"))
                == key(fact(.problem, "cefaleia  RECORRENTE", date: "2026-11-01")))
        #expect(key(fact(.medication, "Losartana")) == key(fact(.medication, "losartana", date: "2026-10-01")))
        #expect(key(fact(.problem, "Cefaleia")) != key(fact(.allergy, "Cefaleia")))
        #expect(key(fact(.measurement, "Peso", date: "2026-09-01")) != key(fact(.measurement, "Peso", date: "2026-10-01")))
        #expect(key(fact(.result, "Pressão arterial", date: "2026-09-01")) == key(fact(.result, "pressão arterial", date: "2026-09-01")))
        #expect(key(fact(.socialHistory, "Sono", date: "2026-09-01")) != key(fact(.socialHistory, "Sono", date: "2026-10-01")))
    }

    @Test("only a real allergy turns the box red: a denial or a refuted allergy does not")
    func allergyAbsence() {
        func fact(_ label: String, kind: PatientWikiFactKind = .allergy, certainty: String = "unknown",
                  code: String? = nil) -> PatientWikiFact {
            var draft = PatientWikiFactDraft(kind: kind, label: label, text: "Texto", source: "enc", quote: "Texto")
            draft.certainty = certainty
            return PatientWikiFact(patientID: "pt_0198f700-0000-7000-8000-000000000091", draft: draft,
                source: PatientWikiSource(id: "enc", path: "content/notes/final/x.md", sha256: String(repeating: "a", count: 64)),
                terminology: code.map { PatientIPSCoding(system: "http://snomed.info/sct", version: "v", code: $0,
                                                         display: "No known allergy", mapping: "exact") })
        }
        #expect(PatientIPSBoard.statesAbsence(fact("Nega alergias")))
        #expect(PatientIPSBoard.statesAbsence(fact("Nenhuma alergia conhecida")))
        #expect(PatientIPSBoard.statesAbsence(fact("Alergias", code: "716186003")))
        #expect(!PatientIPSBoard.statesAbsence(fact("Amendoim")))
        #expect(PatientIPSBoard.statesAbsence(fact("Nega alergias", certainty: "refuted")))
        #expect(!PatientIPSBoard.statesAbsence(fact("Nega alergias", kind: .problem)))
        #expect(PatientIPSBoard.isAllergy(fact("Amendoim")) && PatientIPSBoard.isAllergy(fact("Dipirona", certainty: "suspected")))
        #expect(!PatientIPSBoard.isAllergy(fact("Nega alergias")) && !PatientIPSBoard.isAllergy(fact("Alergias", code: "716186003")))
        #expect(!PatientIPSBoard.isAllergy(fact("Alergia a dipirona", certainty: "refuted")))
    }

    @Test("the demo IPS shows one entry per subject, from the latest fact, with every fact's evidence")
    func demoPublication() throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-ips-consolidation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let vault = try SyntheticReleaseSeeder().seed(in: parent, at: Date())

        for scenario in SyntheticPatientScenarios.patients {
            let patient = try #require(vault.patients.first { $0.displayName == scenario.name })
            let publication = try #require(patient.ips.publication)
            let accepted = try PatientWikiStore().loadReviews(for: patient).0.records.map(\.fact)
            let bundle = try #require(try JSONSerialization.jsonObject(with: publication.data) as? [String: Any])
            let entries = try #require(bundle["entry"] as? [[String: Any]])
            let urls = Set(entries.compactMap { $0["fullUrl"] as? String })
            // Every accepted fact is still logged with its own evidence, bound to an entry of the version.
            #expect(publication.items.count == accepted.count, "\(scenario.name)")
            #expect(publication.items.allSatisfy { $0.resource.map(urls.contains) ?? true })
            let groups = Dictionary(grouping: accepted, by: PatientWikiExport.ipsEntryKey)
            let resources = entries.compactMap { $0["resource"] as? [String: Any] }
                .filter { !["Composition", "Patient", "Practitioner"].contains($0["resourceType"] as? String ?? "") }
            let structured = groups.values.filter { group in
                let fact = group[0]
                return ![.procedure, .result, .screening, .immunization].contains(fact.draft.kind)
                    && !(fact.draft.kind == .allergy && fact.draft.clinicalStatus == "unknown")
            }
            #expect(resources.count == structured.count, "\(scenario.name)")
            for group in groups.values where group.count > 1 {
                let latest = group.map(\.draft.date).max()!
                let members = publication.items.filter { item in group.contains { $0.id == item.itemKey } }
                #expect(members.count == group.count && Set(members.map(\.resource)).count == 1, "\(scenario.name)")
                if group[0].draft.kind == .problem {
                    let condition = try #require(resources.first {
                        ($0["code"] as? [String: Any])?["text"] as? String == group[0].draft.label
                    })
                    #expect(condition["recordedDate"] as? String == (latest.isEmpty ? nil : latest))
                }
            }
            let card = PatientIPSCard.make(publication, isLatest: true, patientName: scenario.name, age: nil)
            let problems = try #require(card.grid.first { $0.title == "Problemas" }).lines.map(\.label)
            #expect(problems.count == Set(problems).count, "\(scenario.name): \(problems)")
        }
        // The three weights of the demo keep their own dates.
        let dora = try #require(vault.patients.first { $0.displayName == "Dora Valença" })
        let doraPublication = try #require(dora.ips.publication)
        let bundle = try #require(try JSONSerialization.jsonObject(with: doraPublication.data) as? [String: Any])
        let doraEntries = try #require(bundle["entry"] as? [[String: Any]])
        let weights = doraEntries.compactMap { $0["resource"] as? [String: Any] }
            .filter { ($0["code"] as? [String: Any])?["text"] as? String == "Peso" }
        #expect(weights.count == 3 && Set(weights.compactMap { $0["effectiveDateTime"] as? String }).count == 3)
    }
}
