// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public enum PatientDateText {
    public static func displayValue(fromStorage value: String?) -> String {
        guard let value, let date = storageFormatter.date(from: value) else { return "" }
        return displayFormatter.string(from: date)
    }

    public static func storageValue(fromDisplay value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let date = displayFormatter.date(from: trimmed) else { return nil }
        guard displayFormatter.string(from: date) == trimmed else { return nil }
        return storageFormatter.string(from: date)
    }

    public static func isValidDisplayValue(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || storageValue(fromDisplay: trimmed) != nil
    }

    private static var storageFormatter: DateFormatter {
        formatter(format: "yyyy-MM-dd", locale: "en_US_POSIX")
    }

    private static var displayFormatter: DateFormatter {
        formatter(format: "dd/MM/yyyy", locale: "pt_BR")
    }

    private static func formatter(format: String, locale: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: locale)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        formatter.isLenient = false
        return formatter
    }
}

public enum PatientAge {
    public static func years(
        fromStorage value: String?,
        on referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Int? {
        guard let value else { return nil }
        let parts = value.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              let birthDate = calendar.date(from: DateComponents(
                  calendar: calendar,
                  year: year,
                  month: month,
                  day: day
              )),
              birthDate <= referenceDate else {
            return nil
        }
        return calendar.dateComponents([.year], from: birthDate, to: referenceDate).year
    }

    public static func label(for years: Int) -> String {
        years == 1 ? "1 ano" : "\(years) anos"
    }
}

public enum PatientInputText {
    public static func asciiDigits(_ value: String, limit: Int? = nil) -> String {
        let scalars = value.unicodeScalars.filter { (48...57).contains($0.value) }
        let digits = String(String.UnicodeScalarView(scalars))
        guard let limit else { return digits }
        return String(digits.prefix(limit))
    }

    public static func date(_ value: String) -> String {
        grouped(asciiDigits(value, limit: 8), lengths: [2, 2, 4], separator: "/")
    }

    public static func cpf(_ value: String) -> String {
        let digits = asciiDigits(value, limit: 11)
        let first = String(digits.prefix(3))
        let second = String(digits.dropFirst(3).prefix(3))
        let third = String(digits.dropFirst(6).prefix(3))
        let check = String(digits.dropFirst(9).prefix(2))
        var result = first
        if !second.isEmpty { result += ".\(second)" }
        if !third.isEmpty { result += ".\(third)" }
        if !check.isEmpty { result += "-\(check)" }
        return result
    }

    public static func brazilianPhone(_ value: String) -> String {
        let digits = asciiDigits(value, limit: 11)
        guard !digits.isEmpty else { return "" }
        let area = String(digits.prefix(2))
        let subscriber = String(digits.dropFirst(2))
        var result = "(\(area)"
        guard area.count == 2 else { return result }
        result += ")"
        guard !subscriber.isEmpty else { return result }
        let firstLength = digits.count == 11 ? 5 : 4
        let first = String(subscriber.prefix(firstLength))
        let second = String(subscriber.dropFirst(firstLength).prefix(4))
        result += " \(first)"
        if !second.isEmpty { result += "-\(second)" }
        return result
    }

    private static func grouped(_ value: String, lengths: [Int], separator: String) -> String {
        var groups: [String] = []
        var start = value.startIndex
        for length in lengths where start < value.endIndex {
            let end = value.index(start, offsetBy: length, limitedBy: value.endIndex) ?? value.endIndex
            groups.append(String(value[start..<end]))
            start = end
        }
        return groups.joined(separator: separator)
    }
}

public enum PatientCPF {
    public static func isStructurallyValid(_ value: String) -> Bool {
        let digits = PatientInputText.asciiDigits(value)
        guard digits.count == 11, Set(digits).count > 1 else { return false }
        let numbers = digits.compactMap(\.wholeNumberValue)
        guard numbers.count == 11 else { return false }
        return checkDigit(for: Array(numbers.prefix(9)), weights: Array(stride(from: 10, through: 2, by: -1))) == numbers[9]
            && checkDigit(for: Array(numbers.prefix(10)), weights: Array(stride(from: 11, through: 2, by: -1))) == numbers[10]
    }

    private static func checkDigit(for numbers: [Int], weights: [Int]) -> Int {
        let remainder = zip(numbers, weights).reduce(0) { $0 + ($1.0 * $1.1) } % 11
        return remainder < 2 ? 0 : 11 - remainder
    }
}

public enum PatientPhoneText {
    public static func brazilianNumber(fromStorage value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = PatientInputText.asciiDigits(trimmed)
        if trimmed.hasPrefix("+55"), (12...13).contains(digits.count) {
            return PatientInputText.brazilianPhone(String(digits.dropFirst(2)))
        }
        if !trimmed.hasPrefix("+") && digits.count <= 11 {
            return PatientInputText.brazilianPhone(digits)
        }
        return nil
    }

    public static func storageValue(fromBrazilianNumber value: String) -> String {
        let formatted = PatientInputText.brazilianPhone(value)
        return formatted.isEmpty ? "" : "+55 \(formatted)"
    }
}

/// Accent and case folding shared by every local search.
public enum PatientSearch {
    public static func normalize(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

/// The contact as Mail, FaceTime or WhatsApp take it, or nil when it cannot be used.
public enum ContactDestination {
    public static func phone(_ value: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "+0123456789().- ")
        guard !value.isEmpty, value.unicodeScalars.allSatisfy(allowed.contains),
              value.dropFirst().contains("+") == false else { return nil }
        let digits = value.filter(\.isNumber)
        guard (7...15).contains(digits.count) else { return nil }
        return value.hasPrefix("+") ? "+" + digits : digits
    }
    /// A phone WhatsApp can open: always with the country code, +55 added to a Brazilian number with area code.
    public static func whatsApp(_ value: String) -> String? {
        guard let phone = phone(value) else { return nil }
        if phone.hasPrefix("+") { return phone.dropFirst().first == "0" ? nil : phone }
        let digits = phone.drop { $0 == "0" }
        return (10...11).contains(digits.count) ? "+55" + digits : nil
    }
    public static func email(_ value: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 254, value.unicodeScalars.allSatisfy({
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) }) else { return nil }
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else { return nil }
        return value
    }
}
