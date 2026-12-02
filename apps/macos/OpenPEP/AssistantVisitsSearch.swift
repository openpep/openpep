// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// A question about when patients were seen, in the closed form the interpreter returns.
/// The app turns it into dates, so the period is computed here and never by the model.
enum AssistantVisitQuery: Equatable, Sendable {
    enum Unit: String, Sendable, CaseIterable { case dias, semanas, meses, anos }
    enum Period: String, Sendable, CaseIterable {
        case hoje, ontem, esta_semana, semana_passada, este_mes, mes_passado, este_ano, ano_passado
    }
    /// No consultation since the start of that period.
    case withoutVisit(Int, Unit)
    /// At least one consultation in the last amount of time, today included.
    case seenWithin(Int, Unit)
    /// At least one consultation in a calendar period.
    case seenIn(Period)

    /// `sem_retorno 6 meses`, `atendidos 30 dias` or `atendidos semana_passada`.
    static func parse(_ query: String) throws -> Self {
        let words = query.lowercased().split(separator: " ").map(String.init)
        switch (words.first, words.count) {
        case ("sem_retorno", 3), ("atendidos", 3):
            guard let amount = Int(words[1]), (1...120).contains(amount),
                  let unit = Unit(rawValue: words[2]) else { throw OpenAITextIssue.invalidResponse }
            return words[0] == "sem_retorno" ? .withoutVisit(amount, unit) : .seenWithin(amount, unit)
        case ("atendidos", 2):
            guard let period = Period(rawValue: words[1]) else { throw OpenAITextIssue.invalidResponse }
            return .seenIn(period)
        default:
            throw OpenAITextIssue.invalidResponse
        }
    }

    /// The local days covered: `start..<end` (end is the day after the last one).
    func days(now: Date, calendar: Calendar) -> (start: Date, end: Date) {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        func back(_ amount: Int, _ unit: Unit) -> Date {
            let component: Calendar.Component = switch unit { case .dias: .day; case .semanas: .weekOfYear; case .meses: .month; case .anos: .year }
            return calendar.date(byAdding: component, value: -amount, to: today)!
        }
        func interval(_ component: Calendar.Component, offset: Int) -> (Date, Date) {
            let current = calendar.dateInterval(of: component, for: today)!
            let start = calendar.date(byAdding: component, value: offset, to: current.start)!
            return (start, calendar.date(byAdding: component, value: 1, to: start)!)
        }
        switch self {
        case let .withoutVisit(amount, unit): return (back(amount, unit), tomorrow)
        case let .seenWithin(amount, unit): return (back(amount, unit), tomorrow)
        case let .seenIn(period):
            switch period {
            case .hoje: return (today, tomorrow)
            case .ontem: return (calendar.date(byAdding: .day, value: -1, to: today)!, today)
            case .esta_semana: return interval(.weekOfYear, offset: 0)
            case .semana_passada: return interval(.weekOfYear, offset: -1)
            case .este_mes: return interval(.month, offset: 0)
            case .mes_passado: return interval(.month, offset: -1)
            case .este_ano: return interval(.year, offset: 0)
            case .ano_passado: return interval(.year, offset: -1)
            }
        }
    }
}

/// The patients that answer a question about dates, computed on this Mac from the vault.
struct AssistantVisitsAnswer: Sendable {
    struct Row: Identifiable, Sendable {
        var id: String { patientID }
        let patientID: String
        let patientName: String
        /// The most recent consultation that answers the question.
        let encounterID: String
        let date: Date
        /// Consultations in the period; 1 for "sem retorno".
        let count: Int
    }

    let criterion: String
    let summary: String
    let rows: [Row]
    let coverage: String
    let listsLastVisit: Bool

    static func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "pt_BR")
        calendar.timeZone = .current
        calendar.firstWeekday = 1 // Weeks start on Sunday, as in Brazilian calendars.
        return calendar
    }

    static func make(_ query: AssistantVisitQuery, patients: [PatientSummary], unavailableCount: Int,
                     now: Date, calendar: Calendar = calendar()) -> Self {
        let (start, end) = query.days(now: now, calendar: calendar)
        let zone = calendar.timeZone
        let lastDay = calendar.date(byAdding: .day, value: -1, to: end)!
        let active = patients.filter { !$0.isArchived && $0.record != nil }
        let parser = ISO8601DateFormatter()
        var neverSeen = 0
        var rows: [Row] = []
        for patient in active {
            // Drafts are consultations that happened; trashed ones are not.
            let visits = patient.encounters.filter { $0.metadata.trashedAt == nil }
                .compactMap { encounter in parser.date(from: encounter.metadata.startedAt).map { (encounter.metadata.encounterID, $0) } }
                .sorted { $0.1 > $1.1 }
            guard let last = visits.first else { neverSeen += 1; continue }
            switch query {
            case .withoutVisit:
                if last.1 < start {
                    rows.append(Row(patientID: patient.patientID, patientName: patient.displayName,
                                    encounterID: last.0, date: last.1, count: 1))
                }
            case .seenWithin, .seenIn:
                let inPeriod = visits.filter { $0.1 >= start && $0.1 < end }
                if let latest = inPeriod.first {
                    rows.append(Row(patientID: patient.patientID, patientName: patient.displayName,
                                    encounterID: latest.0, date: latest.1, count: inPeriod.count))
                }
            }
        }
        let withoutVisit: Bool
        if case .withoutVisit = query { withoutVisit = true } else { withoutVisit = false }
        rows.sort { withoutVisit ? $0.date < $1.date : $0.date > $1.date }
        let criterion = withoutVisit ? "Sem consulta desde \(day(start, timeZone: zone))"
            : (calendar.isDate(start, inSameDayAs: lastDay) ? "Atendidos em \(day(start, timeZone: zone))"
               : "Atendidos de \(day(start, timeZone: zone)) a \(day(lastDay, timeZone: zone))")
        let noun = rows.count == 1 ? "1 paciente" : "\(rows.count) pacientes"
        let summary = rows.isEmpty
            ? (withoutVisit ? "Nenhum paciente está sem consulta desde \(day(start, timeZone: zone))." : "Nenhum paciente foi atendido nesse período.")
            : (withoutVisit ? "\(noun) sem consulta desde \(day(start, timeZone: zone))." : "\(noun) atendido\(rows.count == 1 ? "" : "s") nesse período.")
        var parts = ["Consultei \(active.count) pacientes ativos"]
        if neverSeen > 0 { parts.append("\(neverSeen) ainda sem nenhuma consulta") }
        if unavailableCount > 0 { parts.append("\(unavailableCount) que não puderam ser lidos") }
        let coverage = parts.joined(separator: "; ") + ". Consultas em rascunho contam; as da lixeira e pacientes arquivados, não."
        return Self(criterion: criterion, summary: summary, rows: rows, coverage: coverage, listsLastVisit: withoutVisit)
    }

    static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR"); formatter.dateFormat = "dd/MM/yyyy"; formatter.timeZone = timeZone
        return formatter.string(from: date)
    }
}
