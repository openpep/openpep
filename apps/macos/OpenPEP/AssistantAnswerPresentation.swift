// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Formatting only; clinical values are never shortened or rewritten. Source markers
/// (`[F1]`, `[F1] [F4] [F3]`) leave the text; the raw answer keeps them for validation.
enum AssistantAnswerPresentation {
    /// Layout directives such as `:::writing{variant="standard"}` (and their closing `:::`)
    /// are provider formatting, not answer content.
    private static let directive = #":::[A-Za-z][\w-]*\{[^}\n]*\}"#
    private static let directiveLine = #"^\s*:::([A-Za-z][\w-]*)?\s*$"#
    /// A run of markers such as `[F1] [F4]` or `[F1], [F2]` is removed as one unit.
    private static let citationRun = #"\[F\d+\](?:[ \t]*[,;]?[ \t]*\[F\d+\])*"#

    static func plainText(_ text: String) -> String {
        let blocks = cleanedMarkdown(text)
        guard let parsed = try? AttributedString(markdown: blocks,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return blocks }
        return String(parsed.characters).components(separatedBy: "\n").map {
            $0.replacingOccurrences(of: #"^\s*[-*+]\s+(?=[A-Za-zÀ-ÿ])"#, with: "• ", options: .regularExpression)
        }.joined(separator: "\n")
    }

    /// The answer as the panel shows it: paragraphs separated by blank lines, with bold and
    /// inline code kept. Italic and links are dropped, so provider text never becomes a
    /// clickable address.
    static func paragraphs(_ text: String, keepingLinksTo allowed: [URL] = []) -> [AttributedString] {
        let allowed = Set(allowed.map(\.absoluteString))
        let bulleted = cleanedMarkdown(text).components(separatedBy: "\n").map {
            $0.replacingOccurrences(of: #"^\s*[-*+]\s+(?=\S)"#, with: "• ", options: .regularExpression)
        }.joined(separator: "\n")
        return bulleted.split(separator: /\n[ \t]*\n/).compactMap { block in
            let block = block.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !block.isEmpty else { return nil }
            guard var parsed = try? AttributedString(markdown: block,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(block) }
            for run in parsed.runs {
                // Only a page the web search itself cited stays a link.
                if let link = run.link, !allowed.contains(link.absoluteString) { parsed[run.range].link = nil }
                if var intent = run.inlinePresentationIntent {
                    intent.remove(.emphasized); intent.remove(.strikethrough)
                    parsed[run.range].inlinePresentationIntent = intent
                }
            }
            return parsed
        }
    }

    /// Provider formatting and source markers removed; inline Markdown still in place.
    private static func cleanedMarkdown(_ text: String) -> String {
        ClinicalTextPresentation.clean(text).replacingOccurrences(of: directive, with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?m)^([ \\t]*)" + citationRun + "[ \\t]*", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "[ \\t]*" + citationRun, with: "", options: .regularExpression)
            // What a marker leaves behind: "([F1])" and a closing "Fontes: [F1], [F2]."
            .replacingOccurrences(of: #"[ \t]*\([ \t]*[,;]?[ \t]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?im)[ \t]*\b(?:fontes?|referências?)[ \t]*:[ \t]*[.;]?[ \t]*$"#, with: "", options: .regularExpression)
            .components(separatedBy: "\n").filter {
            !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") &&
                $0.range(of: directiveLine, options: .regularExpression) == nil
        }.map {
            $0.replacingOccurrences(of: #"^\s*>\s?"#, with: "", options: .regularExpression)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Text still being written may end in the middle of a marker or directive
    /// (`[F`, `:::writing{var`); that tail waits for the next chunk instead of flashing raw.
    static func previewText(_ partial: String) -> String { plainText(settledPreview(partial)) }

    /// The text being written, shown with the same formatting as the final answer.
    static func previewParagraphs(_ partial: String) -> [AttributedString] { paragraphs(settledPreview(partial)) }

    static let consultationLinkScheme = "openpep-assistant-consultation"

    /// A date in the answer that matches exactly one finalized consultation among the sources
    /// sent becomes a link to it. The link carries only IDs the app sent; a date with no
    /// consultation, or with two on the same day, stays text.
    static func linkingConsultations(_ paragraphs: [AttributedString], patientID: String?,
                                     entries: [PatientHistoryEntry]) -> [AttributedString] {
        guard let patientID else { return paragraphs }
        var byDay: [String: Set<String>] = [:]
        for entry in entries where entry.assetID == nil && entry.source.hasPrefix("content/notes/final/") {
            for day in consultationDays(entry.timestamp) { byDay[day, default: []].insert(entry.id) }
        }
        let unique = byDay.compactMapValues { $0.count == 1 ? $0.first : nil }
        guard !unique.isEmpty else { return paragraphs }
        return paragraphs.map { paragraph in
            var linked = paragraph
            let text = String(paragraph.characters)
            for match in text.matches(of: /(\d{1,2})\/(\d{1,2})\/(\d{4})(?![\d\/])/) {
                // Part of a longer number, such as 123/10/2026, is not a date.
                if match.range.lowerBound > text.startIndex,
                   let previous = text[text.index(before: match.range.lowerBound)...].first,
                   previous.isNumber || previous == "/" { continue }
                guard let day = Int(match.1), let month = Int(match.2) else { continue }
                let key = String(format: "%02d/%02d/%@", day, month, String(match.3))
                guard let encounterID = unique[key],
                      let url = URL(string: "\(consultationLinkScheme):\(patientID)/\(encounterID)") else { continue }
                // Both texts have the same characters, so offsets carry over.
                let lower = linked.characters.index(linked.startIndex,
                    offsetBy: text.distance(from: text.startIndex, to: match.range.lowerBound))
                let upper = linked.characters.index(lower, offsetBy: match.0.count)
                linked[lower..<upper].link = url
            }
            return linked
        }
    }

    /// The patient and consultation of a link made by `linkingConsultations`.
    static func consultation(from url: URL) -> (patientID: String, encounterID: String)? {
        guard url.scheme == consultationLinkScheme else { return nil }
        let parts = url.absoluteString.dropFirst(consultationLinkScheme.count + 1).split(separator: "/")
        guard parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    /// The consultation's day as the model may write it: from the stored UTC time and in local time.
    private static func consultationDays(_ timestamp: String) -> Set<String> {
        var days = Set<String>()
        let prefix = timestamp.prefix(10).split(separator: "-")
        if prefix.count == 3 { days.insert("\(prefix[2])/\(prefix[1])/\(prefix[0])") }
        if let date = ISO8601DateFormatter().date(from: timestamp) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "pt_BR"); formatter.dateFormat = "dd/MM/yyyy"
            days.insert(formatter.string(from: date))
        }
        return days
    }

    private static func settledPreview(_ partial: String) -> String {
        var settled = partial
            .replacingOccurrences(of: #"\[(F\d*)?$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?:^|(?<=\n))[ \t]*:{1,3}[^\n]*$|:::[^\n]*$"#, with: "", options: .regularExpression)
        // Emphasis or code still open on the last line would show its raw `**`, `*` or backtick.
        let lineStart = settled.lastIndex(of: "\n").map { settled.index(after: $0) } ?? settled.startIndex
        var last = String(settled[lineStart...])
        let bullet = last.range(of: #"^[ \t]*[-*+][ \t]+"#, options: .regularExpression)
        let body = bullet.map { String(last[$0.upperBound...]) } ?? last
        let prefix = bullet.map { String(last[$0]) } ?? ""
        var kept = body
        for marker in ["`", "**", "*"] {
            let count = kept.components(separatedBy: marker).count - 1
            if count % 2 == 1, let open = kept.range(of: marker, options: .backwards) {
                kept = String(kept[..<open.lowerBound])
            }
            if marker == "**" { kept = kept.replacingOccurrences(of: "**", with: "\u{0}") }
        }
        last = prefix + kept.replacingOccurrences(of: "\u{0}", with: "**")
        settled.replaceSubrange(lineStart..., with: last)
        return settled
    }
}
