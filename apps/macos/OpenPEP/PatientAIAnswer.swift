// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

struct PatientAIAnswer {
    let result: OpenAITextResult
    let generationID: String
    let promptVersion: String
    let sourceText: String
    let sourceFingerprint: String
    let entries: [PatientHistoryEntry]
    let corrections: String
    var wikiReadingSnapshot: PatientWikiReadingSnapshot? = nil
    /// Set when the consultation being recorded went with the question.
    var liveConsultationThrough: Date? = nil
    /// Set when the model read the record with tools instead of receiving it whole.
    var toolRun: PatientQuestionToolRun? = nil

    /// The sources shown as used, with their [F#] number: every source of a single request, or
    /// only those read or found by search when the model read with tools.
    var usedSources: [(number: Int, entry: PatientHistoryEntry)] {
        let used = toolRun.map { Set($0.readSourceIDs + $0.foundSourceIDs) }
        return entries.enumerated().compactMap { index, entry in
            (used.map { $0.contains(entry.id) } ?? true) ? (index + 1, entry) : nil
        }
    }

    var citedSourceNumbers: Set<Int> {
        guard let expression = try? NSRegularExpression(pattern: #"\[F(\d+)\]"#) else { return [] }
        let text = result.text as NSString
        return Set(expression.matches(in: result.text, range: NSRange(location: 0, length: text.length)).compactMap {
            guard let number = Int(text.substring(with: $0.range(at: 1))), entries.indices.contains(number - 1) else { return nil }
            return number
        })
    }
}

/// One question answered by reading with tools, as kept for review: ids, names, counts and tokens,
/// no clinical text and no search terms. It lives with the answer only; no file records it yet.
struct PatientQuestionToolRun: Equatable, Sendable {
    let promptID: String
    let model: String
    let rounds: Int
    let calls: [OpenAIToolCallRecord]
    /// Durable ids of the sources read with ler_fonte, in reading order.
    let readSourceIDs: [String]
    /// Durable ids of the sources quoted in search results.
    let foundSourceIDs: [String]
    let wikiPages: [String]
    let usage: OpenAITextUsage?

    var callCounts: [String: Int] { Dictionary(calls.map { ($0.name, 1) }, uniquingKeysWith: +) }
    var refusedCalls: Int { calls.filter { $0.outcome != .completed && $0.outcome != .truncated }.count }

    var summary: String {
        var parts = ["\(calls.count) \(calls.count == 1 ? "leitura" : "leituras") em \(rounds) \(rounds == 1 ? "rodada" : "rodadas")",
                     "\(readSourceIDs.count) \(readSourceIDs.count == 1 ? "fonte lida" : "fontes lidas")"]
        if !wikiPages.isEmpty { parts.append("\(wikiPages.count) \(wikiPages.count == 1 ? "página" : "páginas") de resumo") }
        if refusedCalls > 0 { parts.append("\(refusedCalls) \(refusedCalls == 1 ? "chamada recusada" : "chamadas recusadas")") }
        parts.append(usage.map { "tokens: entrada \($0.inputTokens) · saída \($0.outputTokens)" } ?? "tokens não informados")
        return "Leitura em etapas: " + parts.joined(separator: " · ")
    }
}
