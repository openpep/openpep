// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The demo is seeded on any day, and its consultations are dated relative to that day. A frozen
/// response keeps its dates as offsets from the seeding day in UTC, the zone of the source
/// timestamps; the birth date has its own marker because years have different lengths.
extension SyntheticPatientWikiResponses {
    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    /// dd/mm/aaaa becomes {{dia:N}} and aaaa-mm-dd becomes {{iso:N}}, N days after the seeding day.
    static func offsettingDates(_ text: String, seededAt: Date, birthDate: String) throws -> String {
        let expression = try NSRegularExpression(pattern: #"(?<![0-9])(?:([0-9]{2})/([0-9]{2})/([0-9]{4})|([0-9]{4})-([0-9]{2})-([0-9]{2}))(?![0-9])"#)
        let base = utc.startOfDay(for: seededAt)
        var result = text
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            func group(_ index: Int) -> Int? { Range(match.range(at: index), in: text).flatMap { Int(text[$0]) } }
            let local = match.range(at: 1).location != NSNotFound
            let (year, month, day) = local ? (group(3), group(2), group(1)) : (group(4), group(5), group(6))
            guard let year, let month, let day,
                  let date = utc.date(from: DateComponents(year: year, month: month, day: day)),
                  utc.dateComponents([.year, .month, .day], from: date) == DateComponents(year: year, month: month, day: day),
                  let range = Range(match.range, in: result) else { continue }
            let marker: String
            if String(format: "%04d-%02d-%02d", year, month, day) == birthDate {
                marker = local ? "{{nascimento}}" : "{{nascimento-iso}}"
            } else {
                let offset = utc.dateComponents([.day], from: base, to: date).day ?? 0
                marker = local ? "{{dia:\(offset)}}" : "{{iso:\(offset)}}"
            }
            result.replaceSubrange(range, with: marker)
        }
        return result
    }

    /// The inverse of `offsettingDates` for the day the demo is seeded.
    static func resolvingDates(_ text: String, seededAt: Date, birthDate: String) throws -> String {
        let expression = try NSRegularExpression(pattern: #"\{\{(?:(dia|iso):(-?[0-9]{1,6})|nascimento(-iso)?)\}\}"#)
        let base = utc.startOfDay(for: seededAt)
        var result = text
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let iso: Bool
            let value: String
            if let kind = Range(match.range(at: 1), in: text), let offset = Range(match.range(at: 2), in: text) {
                guard let days = Int(text[offset]), let date = utc.date(byAdding: .day, value: days, to: base) else { continue }
                let parts = utc.dateComponents([.year, .month, .day], from: date)
                iso = text[kind] == "iso"
                value = iso ? String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
                    : String(format: "%02d/%02d/%04d", parts.day!, parts.month!, parts.year!)
            } else {
                let parts = birthDate.split(separator: "-")
                guard parts.count == 3 else {
                    throw VaultValidationIssue(rule: "synthetic_release.wiki_date", path: "birth_date",
                                               message: "A demonstração não tem data de nascimento para a wiki.")
                }
                iso = match.range(at: 3).location != NSNotFound
                value = iso ? birthDate : "\(parts[2])/\(parts[1])/\(parts[0])"
            }
            result.replaceSubrange(range, with: value)
        }
        return result
    }
}
