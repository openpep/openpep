// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Formatting only; values and source numbers are never shortened or rewritten.
enum AssistantAnswerPresentation {
    /// Layout directives such as `:::writing{variant="standard"}` (and their closing `:::`)
    /// are provider formatting, not answer content.
    private static let directive = #":::[A-Za-z][\w-]*\{[^}\n]*\}"#
    private static let directiveLine = #"^\s*:::([A-Za-z][\w-]*)?\s*$"#
    private static let citation = #"\[F(\d+)\]"#
    private static let sourceScheme = "openpep-fonte"

    static func plainText(_ text: String) -> String {
        let blocks = ClinicalTextPresentation.clean(text).replacingOccurrences(of: directive, with: "", options: .regularExpression)
            .components(separatedBy: "\n").filter {
            !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") &&
                $0.range(of: directiveLine, options: .regularExpression) == nil
        }.map {
            $0.replacingOccurrences(of: #"^\s*>\s?"#, with: "", options: .regularExpression)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = try? AttributedString(markdown: blocks,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return blocks }
        return String(parsed.characters).components(separatedBy: "\n").map {
            $0.replacingOccurrences(of: #"^\s*[-*+]\s+(?=[A-Za-zÀ-ÿ])"#, with: "• ", options: .regularExpression)
        }.joined(separator: "\n")
    }

    /// The plain answer with each cited, existing `[Fn]` turned into a link to that source.
    /// The marker text stays as written, so the reference remains visible when copied.
    static func linkedText(_ text: String, citing numbers: Set<Int>) -> AttributedString {
        let plain = plainText(text)
        var result = AttributedString(plain)
        guard let expression = try? NSRegularExpression(pattern: citation) else { return result }
        let ns = plain as NSString
        for match in expression.matches(in: plain, range: NSRange(location: 0, length: ns.length)) {
            guard let number = Int(ns.substring(with: match.range(at: 1))), numbers.contains(number),
                  let bounds = Range(match.range, in: plain),
                  let lower = AttributedString.Index(bounds.lowerBound, within: result),
                  let upper = AttributedString.Index(bounds.upperBound, within: result) else { continue }
            result[lower..<upper].link = URL(string: "\(sourceScheme):\(number)")
        }
        return result
    }

    static func sourceNumber(_ url: URL) -> Int? {
        guard url.scheme == sourceScheme else { return nil }
        return Int(url.absoluteString.dropFirst(sourceScheme.count + 1))
    }
}
