// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Formatting only; clinical values are never shortened or rewritten. Source markers
/// (`[F1]`, `[F1] [F4] [F3]`) leave the text: the sources are listed under "Ver fontes",
/// and the raw answer keeps them for validation.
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
    static func paragraphs(_ text: String) -> [AttributedString] {
        let bulleted = cleanedMarkdown(text).components(separatedBy: "\n").map {
            $0.replacingOccurrences(of: #"^\s*[-*+]\s+(?=\S)"#, with: "• ", options: .regularExpression)
        }.joined(separator: "\n")
        return bulleted.split(separator: /\n[ \t]*\n/).compactMap { block in
            let block = block.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !block.isEmpty else { return nil }
            guard var parsed = try? AttributedString(markdown: block,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(block) }
            for run in parsed.runs {
                parsed[run.range].link = nil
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
