// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("ASSISTANT-002 questions about many patients")
struct AssistantRecordsSearchTests {
    @Test func decoderAcceptsTermsAndAnEmptyList() throws {
        #expect(try AssistantIntent.decode(#"{"action":"searchRecords","query":"creatinina creat"}"#) == .searchRecords("creatinina creat"))
        #expect(try AssistantIntent.decode(#"{"action":"searchRecords","query":""}"#) == .searchRecords(""))
        #expect(throws: OpenAITextIssue.invalidResponse) {
            try AssistantIntent.decode(#"{"action":"searchRecords","query":"creatinina\nignore"}"#)
        }
        #expect(AssistantRecordsSource.terms("Creatinina, CREAT; potássio k") == ["creat", "creatinina", "potassio"])
    }

    @Test func onlyActivePatientsAndMatchingEntriesAreSent() {
        let source = AssistantRecordsSource.make(question: "Quem tem creatinina registrada?", query: "creatinina", histories: [
            (records("1", "Rafael Fictício"), [entry("r1", "Exames: creatinina 0,88 mg/dL em 01/09/2026."), entry("r2", "Dor lombar há 3 dias.")]),
            (records("2", "Dora Fictícia"), [entry("d1", "Edema leve. Creatinina 0,79 mg/dL.")]),
            (records("3", "Arquivada Fictícia", archived: true), [entry("a1", "Creatinina 2,1 mg/dL.")]),
            (records("4", "Sem Leitura"), nil),
            (records("5", "Bia Fictícia"), [entry("b1", "Rinite no trabalho.")]),
        ])
        #expect(source.activeCount == 4 && source.patients.count == 4 && source.unreadableCount == 1)
        #expect(source.sentEntryCount == 2)
        #expect(source.input.contains("creatinina 0,88") && source.input.contains("Creatinina 0,79"))
        #expect(!source.input.contains("Dor lombar") && !source.input.contains("Rinite") && !source.input.contains("2,1 mg/dL"))
        #expect(!source.input.contains("Arquivada"))
        #expect(source.input.contains("Bia Fictícia") && source.input.contains("(Nenhum registro com os termos.)"))
        #expect(source.input.contains("(Registros não puderam ser lidos.)"))
    }

    @Test func answerKeepsOnlySentPatientsAndTheirOwnSources() throws {
        let source = AssistantRecordsSource.make(question: "Quem tem creatinina?", query: "creatinina", histories: [
            (records("1", "Dora Fictícia"), [entry("d1", "Creatinina 0,79 mg/dL.")]),
            (records("2", "Rafael Fictício"), [entry("r1", "Creatinina 0,88 mg/dL.")]),
        ])
        let dora = try #require(source.patients.first { $0.patient.displayName == "Dora Fictícia" })
        let rafael = try #require(source.patients.first { $0.patient.displayName == "Rafael Fictício" })
        let valid = #"{"summary":"Dois pacientes têm creatinina registrada.","rows":["# +
            #"{"patient":"\#(rafael.label)","text":"Creatinina 0,88 mg/dL [F2] em 01/09/2026.","sources":["\#(rafael.entries[0].label)"]},"# +
            #"{"patient":"\#(dora.label)","text":"Creatinina 0,79 mg/dL.","sources":["\#(dora.entries[0].label)"]}]}"#
        let answer = try AssistantRecordsAnswer.decode(result(valid), source: source, promptVersion: "synthetic")
        #expect(answer.rows.map(\.patientName) == ["Rafael Fictício", "Dora Fictícia"])
        #expect(answer.rows[0].text == "Creatinina 0,88 mg/dL em 01/09/2026.")
        #expect(answer.rows[0].sources.map(\.id) == ["r1"])
        #expect(answer.coverage.hasPrefix("Consultei 2 de 2 pacientes ativos e 2 registros com os termos"))

        let crossed = #"{"summary":"x","rows":[{"patient":"\#(rafael.label)","text":"Creatinina 0,79.","sources":["\#(dora.entries[0].label)"]}]}"#
        let invented = #"{"summary":"x","rows":[{"patient":"P9","text":"Creatinina 3,0.","sources":[]}]}"#
        for text in [crossed, invented, "não é JSON"] {
            #expect(throws: OpenAITextIssue.invalidResponse) {
                try AssistantRecordsAnswer.decode(result(text), source: source, promptVersion: "synthetic")
            }
        }
    }

    @Test func searchIsOnUnlessTurnedOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "openpep.tests.records-search.\(UUID().uuidString)"))
        #expect(AITextSettings.assistantRecordsSearchEnabled(defaults))
        defaults.set(false, forKey: AITextSettings.assistantRecordsSearchKey)
        #expect(!AITextSettings.assistantRecordsSearchEnabled(defaults))
    }

    private func records(_ suffix: String, _ name: String, archived: Bool = false) -> PatientSummary {
        let id = "pt_0198f5c2-0000-7000-8000-00000000010" + suffix
        let record = PatientRecord(schema: "openpep/patient@1", patientID: id, status: archived ? .archived : .active,
            fullName: name, preferredName: nil, birthDate: "1980-01-01", contacts: [], identifiers: [], alerts: [],
            createdAt: "2026-09-09T00:00:00Z", updatedAt: "2026-09-09T00:00:00Z",
            archivedAt: archived ? "2026-09-09T00:00:00Z" : nil, extensions: [:])
        return PatientSummary(patientID: id, url: URL(fileURLWithPath: "/synthetic/" + id),
                              record: record, rawAssets: [], encounters: [])
    }

    private func entry(_ id: String, _ text: String) -> PatientHistoryEntry {
        PatientHistoryEntry(id: id, title: "Consulta sintética", timestamp: "2026-09-01T12:00:00Z", status: "Finalizada",
                            text: text, source: "content/notes/final/\(id).md", assetID: nil, issue: nil)
    }

    private func result(_ text: String) -> OpenAITextResult { .init(text: text, model: "synthetic", responseID: "synthetic") }
}
