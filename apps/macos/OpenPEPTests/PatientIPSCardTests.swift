// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("Ficha compacta do IPS publicado")
struct PatientIPSCardTests {
    @Test("an earlier version with empty required sections reads as not informed, in plain words")
    func earlierVersionWithEmptySections() throws {
        let first = try publication(fixture("v0001.json"), version: 1, publishedAt: "2026-08-31T12:10:00Z")
        let card = PatientIPSCard.make(first, isLatest: false, patientName: "Paciente Sintético do IPS", age: 66)
        #expect(card.title == "Paciente Sintético do IPS · 66 anos")
        #expect(card.versionLine == "IPS versão 1 · publicado em 31/08/2026 · validado por Dra. Sintética")
        #expect(card.isEarlier)
        #expect(card.allergyText == "Alergias não informadas" && card.allergies.isEmpty)
        #expect(card.grid.map(\.title) == ["Problemas", "Medicamentos"])
        #expect(card.grid[0].lines.map(\.label) == ["Hipertensão arterial"])
        #expect(card.grid[1].lines.isEmpty && card.grid[1].emptyText == "Não informado")
        #expect(card.othersSummary == nil)
        try expectPlainWords(card)

        let second = try publication(fixture("v0002.json"), version: 2, publishedAt: "2026-08-31T12:15:00Z")
        let latest = PatientIPSCard.make(second, isLatest: true, patientName: "Paciente Sintético do IPS", age: nil)
        #expect(!latest.isEarlier && latest.title == "Paciente Sintético do IPS")
        #expect(latest.grid[1].lines.map { "\($0.label) — \($0.detail)" } == ["Varfarina — 5 mg · 1 vez/dia · Via oral"])
        try expectPlainWords(latest)
    }

    @Test("a stated known absence of allergy reads as none known")
    func knownAbsence() throws {
        var bundle = try #require(JSONSerialization.jsonObject(with: fixture("v0002.json")) as? [String: Any])
        var entries = try #require(bundle["entry"] as? [[String: Any]])
        var composition = try #require(entries[0]["resource"] as? [String: Any])
        var sections = try #require(composition["section"] as? [[String: Any]])
        let url = "urn:uuid:00000000-0000-8000-8000-000000000001"
        entries.append(["fullUrl": url, "resource": ["resourceType": "AllergyIntolerance", "id": "00000000-0000-8000-8000-000000000001",
            "code": ["coding": [["system": PatientIPSTerminology.system, "code": "716186003", "display": "No known allergy (situation)"]],
                     "text": "Nenhuma alergia conhecida"]]])
        sections[1].removeValue(forKey: "emptyReason")
        sections[1]["entry"] = [["reference": url]]
        sections[1]["text"] = ["status": "generated", "div": "<div xmlns=\"http://www.w3.org/1999/xhtml\">Nenhuma alergia conhecida: relatada pelo paciente.</div>"]
        composition["section"] = sections
        entries[0]["resource"] = composition
        bundle["entry"] = entries
        let data = try JSONSerialization.data(withJSONObject: bundle, options: [.sortedKeys])
        let card = PatientIPSCard.make(try publication(data, version: 2, publishedAt: "2026-08-31T12:15:00Z"),
                                       isLatest: true, patientName: "Paciente", age: 40)
        #expect(card.allergyText == "Nenhuma alergia conhecida" && card.allergies.isEmpty)
        try expectPlainWords(card)

        // An absence statement next to a real allergy never hides it: every item is listed.
        let realURL = "urn:uuid:00000000-0000-8000-8000-000000000002"
        entries.append(["fullUrl": realURL, "resource": ["resourceType": "AllergyIntolerance",
            "id": "00000000-0000-8000-8000-000000000002", "code": ["text": "Látex"]]])
        sections[1]["entry"] = [["reference": url], ["reference": realURL]]
        sections[1]["text"] = ["status": "generated", "div": "<div xmlns=\"http://www.w3.org/1999/xhtml\">Nenhuma alergia conhecida: relatada pelo paciente.<br/><br/>Látex: urticária.</div>"]
        composition["section"] = sections
        entries[0]["resource"] = composition
        bundle["entry"] = entries
        let mixed = PatientIPSCard.make(try publication(try JSONSerialization.data(withJSONObject: bundle, options: [.sortedKeys]),
            version: 2, publishedAt: "2026-08-31T12:15:00Z"), isLatest: true, patientName: "Paciente", age: 40)
        #expect(mixed.allergyText == nil && mixed.allergies.map(\.label) == ["Nenhuma alergia conhecida", "Látex"])
    }

    @Test("results show only the latest value, and other sections collapse into counts")
    func resultsAndOtherSections() throws {
        let quotes = ["Peso 72 kg em 2026-09-01.", "Peso 74 kg em 2026-10-01.", "Relata alergia à substância sintética, com urticária.",
            "Rastreamento realizado em 2026-03-01, sem alterações relatadas.",
            "Planejado conferir carteira e indicação de influenza em 2026-10-01.",
            "Colecistectomia realizada em 2020-02-03."]
        let context = try context(text: quotes.joined(separator: "\n"))
        let drafts: [PatientWikiFactDraft] = [
            .init(kind: .measurement, label: "Peso", text: "Peso registrado.", source: "F1", quote: quotes[0],
                  date: "2026-09-01", measurement: "weight", value: "72", unit: "kg"),
            .init(kind: .measurement, label: "Peso", text: "Peso registrado.", source: "F1", quote: quotes[1],
                  date: "2026-10-01", measurement: "weight", value: "74", unit: "kg"),
            .init(kind: .allergy, label: "Substância sintética", text: "Urticária relatada.", source: "F1", quote: quotes[2],
                  clinicalStatus: "active", ips: .init()),
            .init(kind: .screening, label: "Rastreamento documentado", text: "Sem alterações.", source: "F1", quote: quotes[3],
                  date: "2026-03-01", ips: .init(eventStatus: "completed")),
            .init(kind: .immunization, label: "Influenza", text: "Conferir carteira.", source: "F1", quote: quotes[4],
                  ips: .init(eventStatus: "planned", nextDate: "2026-10-01")),
            .init(kind: .procedure, label: "Colecistectomia", text: "Procedimento documentado.", source: "F1", quote: quotes[5],
                  date: "2020-02-03", ips: .init(eventStatus: "completed")),
        ]
        let facts = try PatientWikiFact.bind(drafts, to: context)
        // A multi-paragraph note must not split its item in the section narrative.
        let reviews = PatientWikiReviews(schema: "openpep/wiki-reviews@2", patientID: patientID, records: facts.map {
            PatientWikiReview(fact: $0, decision: .accepted, reviewer: "Dra. Sintética", reviewedAt: "2026-10-02T12:00:00Z",
                              note: $0.draft.kind == .procedure ? "Conferido.\n\nPlano: repetir exame." : nil) })
        let document = try PatientWikiExport.ipsDocument(context: context, reviews: reviews, author: "Dra. Sintética",
            timestamp: "2026-10-02T12:00:00Z", version: 1, previousCompositionIdentifier: nil)
        let card = PatientIPSCard.make(try publication(document.data, version: 1, publishedAt: "2026-10-02T12:00:00Z"),
                                       isLatest: true, patientName: "Paciente", age: 66)
        #expect(card.allergyText == nil)
        #expect(card.allergies.map(\.label) == ["Substância sintética"])
        #expect(card.grid.map(\.title) == ["Problemas", "Medicamentos", "Resultados recentes"])
        #expect(card.grid[0].emptyText == "Não informado" && card.grid[0].lines.isEmpty)
        #expect(card.grid[2].lines.map { "\($0.label) — \($0.detail)" } == ["Rastreamento documentado — Realizado · 01/03/2026"])
        let vitals = try #require(card.others.first { $0.title == "Sinais vitais" })
        // Latest value only: no trend.
        #expect(vitals.lines.map { "\($0.label) — \($0.detail)" } == ["Peso — 74 kg · 01/10/2026"])
        #expect(card.othersSummary == "Também: sinais vitais 1 · procedimentos 1 · imunizações 1")
        #expect(card.others.first { $0.title == "Imunizações" }?.lines.first?.detail == "A avaliar")
        #expect(card.others.first { $0.title == "Procedimentos" }?.lines.map(\.label) == ["Colecistectomia"])
        try expectPlainWords(card)
        #expect(PatientIPSCard.Changes(added: 2, removed: 1).text == "2 novos ou alterados · 1 sai")
        #expect(PatientIPSCard.Changes(added: 1, removed: 0).text == "1 novo ou alterado")
        #expect(PatientIPSCard.Changes(added: 0, removed: 3).text == "3 saem" && PatientIPSCard.Changes(added: 0, removed: 0).text == nil)
    }

    private func expectPlainWords(_ card: PatientIPSCard) throws {
        let groups = card.grid + card.others
        let strings = [card.title, card.versionLine, card.allergyText ?? "", card.othersSummary ?? ""]
            + card.allergies.flatMap { [$0.label, $0.detail] }
            + groups.flatMap { [$0.title, $0.emptyText] + $0.lines.flatMap { [$0.label, $0.detail] } }
        let text = strings.joined(separator: "\n")
        for word in ["SNOMED", "LOINC", "FHIR", "Bundle", "http", "urn:", "probabilidade", "decision", "mapping",
                     "38341003", "716186003", "11450-4", "29463-7", "Composition", "emptyReason"] {
            #expect(!text.localizedCaseInsensitiveContains(word), "\(word)")
        }
    }

    private func publication(_ data: Data, version: Int, publishedAt: String) throws -> PatientIPSPublication {
        PatientIPSPublication(version: version, url: URL(fileURLWithPath: "/synthetic/v\(version).json"), data: data,
            sha256: PatientAIContext.digest(data), publishedAt: publishedAt, publishedBy: "Dra. Sintética",
            compositionIdentifier: "urn:uuid:00000000-0000-8000-8000-000000000000", previousCompositionIdentifier: nil, items: [])
    }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "fixtures/ips-artifact-v1/valid/ips/versions/\(name)"))
    }

    private let patientID = "pt_0198f700-0000-7000-8000-000000000391"
    private func context(text: String) throws -> PatientWikiContext {
        let record = PatientRecord(schema: "openpep/patient@1", patientID: patientID, status: .active,
            fullName: "Paciente Sintético da Ficha", preferredName: nil, birthDate: "1960-01-01", contacts: [], identifiers: [],
            alerts: [], createdAt: "2026-09-01T12:00:00Z", updatedAt: "2026-09-01T12:00:00Z", archivedAt: nil, extensions: [:])
        let patient = PatientSummary(patientID: patientID, url: URL(fileURLWithPath: "/synthetic/" + patientID),
            record: record, rawAssets: [], encounters: [])
        let source = PatientHistoryEntry(id: "enc_0198f700-0000-7000-8000-000000000391", title: "Consulta sintética",
            timestamp: "2026-10-01T12:00:00Z", status: "Finalizada", text: text,
            source: "content/notes/final/synthetic.md", assetID: nil, issue: nil)
        return try PatientWikiContext.make(patient: patient, entries: [source], corrections: "")
    }
}
