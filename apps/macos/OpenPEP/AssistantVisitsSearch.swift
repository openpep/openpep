// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// A question about when patients were seen or are booked, in the closed form the interpreter
/// returns. The app turns it into dates, so periods are computed here and never by the model.
enum AssistantVisitQuery: Equatable, Sendable {
    enum Unit: String, Sendable, CaseIterable { case dias, semanas, meses, anos }
    enum Period: String, Sendable, CaseIterable {
        case hoje, ontem, amanha, esta_semana, semana_passada, proxima_semana
        case este_mes, mes_passado, proximo_mes, este_ano, ano_passado
    }
    /// No consultation since the start of that period; `unbooked` also requires no upcoming booking.
    case withoutVisit(Int, Unit, unbooked: Bool = false)
    /// At least one consultation in the last amount of time, today included.
    case seenWithin(Int, Unit)
    case seenIn(Period)
    /// Bookings from today through the next amount of time.
    case bookedWithin(Int, Unit)
    case bookedIn(Period)
    /// Bookings marked as missed in the last amount of time.
    case missedWithin(Int, Unit)
    case missedIn(Period)

    /// `sem_retorno 6 meses`, `sem_retorno_sem_agenda 3 meses`, `atendidos 30 dias`,
    /// `atendidos semana_passada`, `agendados amanha`, `agendados 7 dias`, `faltas este_mes`.
    static func parse(_ query: String) throws -> Self {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard let kind = words.first else { throw OpenAITextIssue.invalidResponse }
        if words.count == 3 {
            guard let amount = Int(words[1]), (1...120).contains(amount),
                  let unit = Unit(rawValue: words[2]) else { throw OpenAITextIssue.invalidResponse }
            switch kind {
            case "sem_retorno": return .withoutVisit(amount, unit)
            case "sem_retorno_sem_agenda": return .withoutVisit(amount, unit, unbooked: true)
            case "atendidos": return .seenWithin(amount, unit)
            case "agendados": return .bookedWithin(amount, unit)
            case "faltas": return .missedWithin(amount, unit)
            default: throw OpenAITextIssue.invalidResponse
            }
        }
        guard words.count == 2, let period = Period(rawValue: words[1]) else { throw OpenAITextIssue.invalidResponse }
        switch kind {
        case "atendidos": return .seenIn(period)
        case "agendados": return .bookedIn(period)
        case "faltas": return .missedIn(period)
        default: throw OpenAITextIssue.invalidResponse
        }
    }

    /// The local days covered: `start..<end` (end is the day after the last one).
    func days(now: Date, calendar: Calendar) -> (start: Date, end: Date) {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        func component(_ unit: Unit) -> Calendar.Component {
            switch unit { case .dias: .day; case .semanas: .weekOfYear; case .meses: .month; case .anos: .year }
        }
        func past(_ amount: Int, _ unit: Unit) -> (Date, Date) {
            (calendar.date(byAdding: component(unit), value: -amount, to: today)!, tomorrow)
        }
        func period(_ period: Period) -> (Date, Date) {
            func interval(_ component: Calendar.Component, offset: Int) -> (Date, Date) {
                let current = calendar.dateInterval(of: component, for: today)!
                let start = calendar.date(byAdding: component, value: offset, to: current.start)!
                return (start, calendar.date(byAdding: component, value: 1, to: start)!)
            }
            switch period {
            case .hoje: return (today, tomorrow)
            case .ontem: return (calendar.date(byAdding: .day, value: -1, to: today)!, today)
            case .amanha: return (tomorrow, calendar.date(byAdding: .day, value: 2, to: today)!)
            case .esta_semana: return interval(.weekOfYear, offset: 0)
            case .semana_passada: return interval(.weekOfYear, offset: -1)
            case .proxima_semana: return interval(.weekOfYear, offset: 1)
            case .este_mes: return interval(.month, offset: 0)
            case .mes_passado: return interval(.month, offset: -1)
            case .proximo_mes: return interval(.month, offset: 1)
            case .este_ano: return interval(.year, offset: 0)
            case .ano_passado: return interval(.year, offset: -1)
            }
        }
        switch self {
        case let .withoutVisit(amount, unit, _), let .seenWithin(amount, unit), let .missedWithin(amount, unit):
            return past(amount, unit)
        case let .bookedWithin(amount, unit):
            return (today, calendar.date(byAdding: component(unit), value: amount, to: tomorrow)!)
        case let .seenIn(value), let .bookedIn(value), let .missedIn(value):
            return period(value)
        }
    }
}

/// The patients that answer a question about dates, computed on this Mac from the vault.
struct AssistantVisitsAnswer: Sendable {
    /// One line: the patient's name, then `prefix`, the date (a link) and `suffix`.
    struct Row: Identifiable, Sendable {
        let id: String
        let patientID: String
        let patientName: String
        let prefix: String
        let date: Date
        let showsTime: Bool
        /// A consultation or a booking: only links the app makes from IDs in the vault.
        let link: URL?
        let suffix: String
    }

    let criterion: String
    let summary: String
    let rows: [Row]
    let coverage: String

    static let appointmentLinkScheme = "openpep-assistant-appointment"

    static func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "pt_BR")
        calendar.timeZone = .current
        calendar.firstWeekday = 1 // Weeks start on Sunday, as in Brazilian calendars.
        return calendar
    }

    static func make(_ query: AssistantVisitQuery, patients: [PatientSummary], appointments: [AppointmentSummary] = [],
                     unavailablePatients: Int, unavailableAppointments: Int = 0,
                     now: Date, calendar: Calendar = calendar()) -> Self {
        let (start, end) = query.days(now: now, calendar: calendar)
        let zone = calendar.timeZone
        let lastDay = calendar.date(byAdding: .day, value: -1, to: end)!
        let range = calendar.isDate(start, inSameDayAs: lastDay) ? "em \(day(start, timeZone: zone))"
            : "de \(day(start, timeZone: zone)) a \(day(lastDay, timeZone: zone))"
        let active = patients.filter { !$0.isArchived && $0.record != nil }
        let names = Dictionary(uniqueKeysWithValues: active.map { ($0.patientID, $0.displayName) })
        let bookings = appointments.map(\.record).filter { names[$0.patientID] != nil }
        func agenda(_ coverage: String) -> String {
            var parts = ["Consultei \(bookings.count) agendamentos de pacientes ativos"]
            if unavailableAppointments > 0 { parts.append("\(unavailableAppointments) agendamentos que não puderam ser lidos") }
            return parts.joined(separator: "; ") + ". " + coverage
        }

        switch query {
        case .bookedWithin, .bookedIn, .missedWithin, .missedIn:
            let missed: Bool
            switch query { case .missedWithin, .missedIn: missed = true; default: missed = false }
            let rows = bookings
                .filter { missed ? $0.status == .noShow : $0.status != .cancelled }
                .filter { $0.startDate >= start && $0.startDate < end }
                .sorted { missed ? $0.startDate > $1.startDate : $0.startDate < $1.startDate }
                .map { record in
                    Row(id: record.appointmentID, patientID: record.patientID, patientName: names[record.patientID] ?? "",
                        prefix: missed ? "Faltou em " : "", date: record.startDate, showsTime: true,
                        link: URL(string: "\(appointmentLinkScheme):\(record.appointmentID)"),
                        suffix: missed ? "" : " · \(label(record.status))")
                }
            let noun = rows.count == 1 ? "1 consulta" : "\(rows.count) consultas"
            return Self(
                criterion: missed ? "Faltas \(range)" : "Consultas marcadas \(range)",
                summary: rows.isEmpty ? (missed ? "Nenhuma falta registrada nesse período." : "Nenhuma consulta marcada nesse período.")
                    : (missed ? "\(rows.count == 1 ? "1 falta" : "\(rows.count) faltas") nesse período." : "\(noun) nesse período."),
                rows: rows,
                coverage: agenda(missed ? "Só contam agendamentos marcados como falta." : "Agendamentos cancelados não contam."))
        case .withoutVisit, .seenWithin, .seenIn:
            break
        }

        let parser = ISO8601DateFormatter()
        var neverSeen = 0
        var rows: [Row] = []
        let upcoming = Dictionary(grouping: bookings.filter {
            $0.startDate >= now && [.scheduled, .arrived].contains($0.status)
        }, by: \.patientID).mapValues { $0.map(\.startDate).min()! }
        for patient in active {
            // Drafts are consultations that happened; trashed ones are not.
            let visits = patient.encounters.filter { $0.metadata.trashedAt == nil }
                .compactMap { encounter in parser.date(from: encounter.metadata.startedAt).map { (encounter.metadata.encounterID, $0) } }
                .sorted { $0.1 > $1.1 }
            guard let last = visits.first else { neverSeen += 1; continue }
            let link = { (encounterID: String) in
                URL(string: "\(AssistantAnswerPresentation.consultationLinkScheme):\(patient.patientID)/\(encounterID)")
            }
            switch query {
            case let .withoutVisit(_, _, unbooked):
                guard last.1 < start else { continue }
                let booked = upcoming[patient.patientID]
                if unbooked && booked != nil { continue }
                rows.append(Row(id: patient.patientID, patientID: patient.patientID, patientName: patient.displayName,
                                prefix: "Última consulta em ", date: last.1, showsTime: false, link: link(last.0),
                                suffix: booked.map { " · retorno marcado para \(day($0, timeZone: zone))" } ?? ""))
            default:
                let inPeriod = visits.filter { $0.1 >= start && $0.1 < end }
                guard let latest = inPeriod.first else { continue }
                rows.append(Row(id: patient.patientID, patientID: patient.patientID, patientName: patient.displayName,
                                prefix: "Consulta em ", date: latest.1, showsTime: false, link: link(latest.0),
                                suffix: inPeriod.count > 1 ? " · \(inPeriod.count) consultas no período" : ""))
            }
        }
        var withoutVisit = false, unbooked = false
        if case let .withoutVisit(_, _, flag) = query { withoutVisit = true; unbooked = flag }
        rows.sort { withoutVisit ? $0.date < $1.date : $0.date > $1.date }
        let since = day(start, timeZone: zone)
        let criterion = withoutVisit ? "Sem consulta desde \(since)" + (unbooked ? " e sem consulta marcada" : "")
            : "Atendidos \(range)"
        let noun = rows.count == 1 ? "1 paciente" : "\(rows.count) pacientes"
        let summary = rows.isEmpty
            ? (withoutVisit ? "Nenhum paciente está sem consulta desde \(since)\(unbooked ? " e sem consulta marcada" : "")."
               : "Nenhum paciente foi atendido nesse período.")
            : (withoutVisit ? "\(noun) sem consulta desde \(since)\(unbooked ? " e sem consulta marcada" : "")."
               : "\(noun) atendido\(rows.count == 1 ? "" : "s") nesse período.")
        var parts = ["Consultei \(active.count) pacientes ativos"]
        if neverSeen > 0 { parts.append("\(neverSeen) ainda sem nenhuma consulta") }
        if unavailablePatients > 0 { parts.append("\(unavailablePatients) que não puderam ser lidos") }
        if withoutVisit && unavailableAppointments > 0 { parts.append("\(unavailableAppointments) agendamentos que não puderam ser lidos") }
        let coverage = parts.joined(separator: "; ") + ". Consultas em rascunho contam; as da lixeira e pacientes arquivados, não."
        return Self(criterion: criterion, summary: summary, rows: rows, coverage: coverage)
    }

    static func label(_ status: AppointmentStatus) -> String {
        switch status {
        case .scheduled: "marcada"
        case .arrived: "paciente chegou"
        case .inProgress: "em atendimento"
        case .completed: "concluída"
        case .cancelled: "cancelada"
        case .noShow: "faltou"
        }
    }

    static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        format(date, "dd/MM/yyyy", timeZone)
    }

    static func dayAndTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        format(date, "dd/MM/yyyy 'às' HH'h'mm", timeZone)
    }

    private static func format(_ date: Date, _ pattern: String, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR"); formatter.dateFormat = pattern; formatter.timeZone = timeZone
        return formatter.string(from: date)
    }
}
