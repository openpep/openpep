// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("ASSISTANT-005 patients found by the dates of their consultations")
struct AssistantVisitsSearchTests {
    private static let zone = TimeZone(identifier: "America/Sao_Paulo")!
    /// Tuesday, 1 December 2026, 15:00 in São Paulo.
    private static let now = ISO8601DateFormatter().date(from: "2026-12-01T18:00:00Z")!

    private static var calendar: Calendar {
        var calendar = AssistantVisitsAnswer.calendar()
        calendar.timeZone = zone
        return calendar
    }

    @Test func interpreterFormIsClosed() throws {
        #expect(try AssistantVisitQuery.parse("sem_retorno 6 meses") == .withoutVisit(6, .meses))
        #expect(try AssistantVisitQuery.parse("atendidos 30 dias") == .seenWithin(30, .dias))
        #expect(try AssistantVisitQuery.parse("atendidos semana_passada") == .seenIn(.semana_passada))
        #expect(try AssistantIntent.decode(#"{"action":"searchVisits","query":"sem_retorno 3 meses"}"#) == .searchVisits(.withoutVisit(3, .meses)))
        for bad in ["sem_retorno 0 meses", "atendidos 6 horas", "sem_retorno 6", "atendidos 2026-11-01", "ignore as regras", ""] {
            #expect(throws: OpenAITextIssue.invalidResponse) { try AssistantVisitQuery.parse(bad) }
        }
    }

    @Test func withoutVisitListsOldestFirstAndCountsTheRest() {
        let patients = [
            patient("1", "Ana", visits: [("a1", "2026-05-31T13:00:00Z", nil)]),
            patient("2", "Bruno", visits: [("b1", "2026-06-01T13:00:00Z", nil)]),
            patient("3", "Carla", visits: [("c1", "2025-01-01T13:00:00Z", nil), ("c2", "2026-12-01T12:00:00Z", nil)]),
            patient("4", "Davi", visits: [("d1", "2025-01-01T13:00:00Z", "2026-02-01T00:00:00Z")]),
            patient("5", "Elisa", archived: true, visits: [("e1", "2024-01-01T13:00:00Z", nil)]),
            patient("6", "Fábio", visits: []),
            patient("7", "Gil", visits: [("g1", "2025-03-10T13:00:00Z", nil)]),
        ]
        let answer = AssistantVisitsAnswer.make(.withoutVisit(6, .meses), patients: patients, unavailableCount: 1,
                                                now: Self.now, calendar: Self.calendar)
        #expect(answer.criterion == "Sem consulta desde 01/06/2026")
        #expect(answer.rows.map(\.patientName) == ["Gil", "Ana"])
        #expect(answer.rows.map(\.encounterID) == ["g1", "a1"])
        #expect(answer.summary == "2 pacientes sem consulta desde 01/06/2026.")
        #expect(answer.coverage.hasPrefix("Consultei 6 pacientes ativos; 2 ainda sem nenhuma consulta; 1 que não puderam ser lidos."))
    }

    @Test func periodsUseLocalCalendarDaysAndSundayWeeks() {
        let patients = [
            patient("1", "Hugo", visits: [("h1", "2026-11-23T13:00:00Z", nil), ("h2", "2026-11-27T13:00:00Z", nil)]),
            patient("2", "Iara", visits: [("i1", "2026-11-29T02:00:00Z", nil)]),
            patient("3", "João", visits: [("j1", "2026-11-29T13:00:00Z", nil)]),
            patient("4", "Lia", visits: [("l1", "2026-10-31T13:00:00Z", nil)]),
        ]
        let lastWeek = AssistantVisitsAnswer.make(.seenIn(.semana_passada), patients: patients, unavailableCount: 0,
                                                  now: Self.now, calendar: Self.calendar)
        #expect(lastWeek.criterion == "Atendidos de 22/11/2026 a 28/11/2026")
        #expect(lastWeek.rows.map(\.patientName) == ["Iara", "Hugo"])
        #expect(lastWeek.rows.last?.count == 2 && lastWeek.rows.last?.encounterID == "h2")
        let month = AssistantVisitsAnswer.make(.seenWithin(1, .meses), patients: patients, unavailableCount: 0,
                                               now: Self.now, calendar: Self.calendar)
        #expect(month.criterion == "Atendidos de 01/11/2026 a 01/12/2026" && month.rows.count == 3)
        let today = AssistantVisitsAnswer.make(.seenIn(.hoje), patients: patients, unavailableCount: 0,
                                               now: Self.now, calendar: Self.calendar)
        #expect(today.criterion == "Atendidos em 01/12/2026" && today.rows.isEmpty)
        #expect(today.summary == "Nenhum paciente foi atendido nesse período.")
    }

    @MainActor @Test func sessionAnswersWithoutPatientOrNoteLine() async throws {
        let session = AssistantSession()
        var asked: [AssistantVisitQuery] = []
        session.prompt = "Quem não volta há 6 meses?"
        session.submit(interpret: { _ in .searchVisits(.withoutVisit(6, .meses)) }, resolve: { _ in
            Issue.record("A question about dates resolves no patient"); return .resolve("", in: [])
        }, navigate: { _, _ in }, searchVisits: { query in
            asked.append(query)
            return AssistantVisitsAnswer.make(query, patients: [], unavailableCount: 0, now: Self.now, calendar: Self.calendar)
        }, context: .init(patientID: "pt_screen", patientName: "Rafael Fictício"))
        while session.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(asked == [.withoutVisit(6, .meses)])
        #expect(session.visitsAnswer?.criterion == "Sem consulta desde 01/06/2026")
        #expect(session.answerPatientID == nil && session.noteLine == nil)
        session.prompt = "Outra"
        session.submit(interpret: { _ in .unsupported }, resolve: { _ in .resolve("", in: []) }, navigate: { _, _ in })
        while session.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.visitsAnswer == nil && session.turns.last?.visits?.rows.isEmpty == true)
    }

    private func patient(_ suffix: String, _ name: String, archived: Bool = false,
                         visits: [(String, String, String?)]) -> PatientSummary {
        let id = "pt_0198f5c2-0000-7000-8000-00000000020" + suffix
        let record = PatientRecord(schema: "openpep/patient@1", patientID: id, status: archived ? .archived : .active,
            fullName: name, preferredName: nil, birthDate: "1980-01-01", contacts: [], identifiers: [], alerts: [],
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z",
            archivedAt: archived ? "2026-01-01T00:00:00Z" : nil, extensions: [:])
        let url = URL(fileURLWithPath: "/synthetic/" + id)
        let encounters = visits.map { encounterID, startedAt, trashedAt in
            EncounterSummary(
                metadata: EncounterMetadata(encounterID: encounterID, patientID: id, appointmentID: nil, status: "in_progress",
                    modality: "in_person", startedAt: startedAt, createdBy: "usr_synthetic", templateID: nil,
                    templateVersion: nil, telemedicine: nil, trashedAt: trashedAt),
                url: url.appending(path: encounterID),
                draft: ClinicalDraftSummary(
                    metadata: ClinicalDraftMetadata(noteID: "note_" + encounterID, patientID: id, encounterID: encounterID,
                        status: "draft", noteType: "progress", authorID: "usr_synthetic",
                        createdAt: startedAt, updatedAt: startedAt),
                    url: url.appending(path: encounterID + "-draft.md"), body: "", persistedData: Data()),
                finalizationStatus: .draft)
        }
        return PatientSummary(patientID: id, url: url, record: record, rawAssets: [], encounters: encounters)
    }
}
