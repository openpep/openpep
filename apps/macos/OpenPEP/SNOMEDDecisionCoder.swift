// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Codes problem and procedure labels with the bundled SNOMED CT IPS subset. The text model only
/// translates labels into English search terms; the candidates always come from the bundled file,
/// and a decision model chooses one of them or none. Below the threshold, the label stays uncoded.
/// Only the labels and their kind leave the Mac.
struct SNOMEDDecisionCoder: Sendable {
    struct Item: Equatable, Sendable {
        let label: String
        let kind: PatientWikiFactKind
    }

    static let none = "nenhum"
    /// Starting threshold, to be recalibrated with `fixtures/ai-bench-v1`.
    static let defaultThreshold = 0.6
    static let maximumCandidates = 12

    /// Label → English search terms.
    typealias Bridge = @Sendable ([Item]) async throws -> [String: [String]]
    typealias Decide = @Sendable (String, [DecisionQuestion]) async throws -> DecisionResult

    let terminology: PatientIPSTerminology
    var threshold = defaultThreshold

    static func codable(_ kind: PatientWikiFactKind) -> Bool { kind == .problem || kind == .procedure }

    /// One coding per label that the decision model chose with enough probability.
    func code(_ items: [Item], bridge: Bridge, decide: Decide) async throws -> [String: PatientIPSCoding] {
        var unique: [Item] = []
        for item in items where Self.codable(item.kind) && !unique.contains(where: { $0.label == item.label }) {
            unique.append(item)
        }
        unique = Array(unique.prefix(DecisionService.maximumQuestions))
        guard !unique.isEmpty else { return [:] }
        let terms = try await bridge(unique)
        try Task.checkCancellation()
        var questions: [DecisionQuestion] = []
        var candidatesByQuestion: [String: (Item, [PatientIPSTerminology.Candidate])] = [:]
        for (index, item) in unique.enumerated() {
            let queries = Array((terms[item.label] ?? []).prefix(3)) + [item.label]
            let candidates = terminology.candidates(for: queries, kind: item.kind, limit: Self.maximumCandidates)
            guard !candidates.isEmpty else { continue }
            let name = "item_\(index + 1)"
            let options = candidates.map { DecisionOption(value: $0.code, description: $0.name) }
                + [DecisionOption(value: Self.none, description: "Nenhum destes conceitos representa o mesmo problema ou procedimento.")]
            let what = item.kind == .problem ? "problema clínico" : "procedimento"
            let instructions = "Qual conceito SNOMED CT representa o mesmo \(what) que o rótulo \"\(item.label)\"?"
                + " Escolha \"\(Self.none)\" se nenhum conceito tiver o mesmo significado; um conceito mais amplo só serve se o rótulo não especificar mais."
            questions.append(.choice(name: name, instructions: instructions, options: options))
            candidatesByQuestion[name] = (item, candidates)
        }
        guard !questions.isEmpty else { return [:] }
        let result = try await decide("Codificação de rótulos clínicos em português para SNOMED CT (subconjunto IPS).", questions)
        try Task.checkCancellation()
        var codings: [String: PatientIPSCoding] = [:]
        for (name, (item, candidates)) in candidatesByQuestion {
            guard case let .choice(value, confidence, probabilities)? = result.answers[name], value != Self.none,
                  let candidate = candidates.first(where: { $0.code == value }) else { continue }
            let probability = probabilities[value] ?? confidence
            guard probability >= threshold else { continue }
            codings[item.label] = PatientIPSCoding(system: PatientIPSTerminology.system,
                version: PatientIPSTerminology.version, code: candidate.code, display: candidate.name,
                mapping: Self.mapping(result), probability: (probability * 1_000).rounded() / 1_000)
        }
        return codings
    }

    static func mapping(_ result: DecisionResult) -> String {
        "decision/\(result.provider.rawValue)/\(result.model)@1"
    }

    /// Numbered labels for the text model; nothing besides the labels and their kind is sent.
    static func bridgeInput(_ items: [Item]) -> String {
        items.enumerated().map { index, item in
            "\(index + 1). [\(item.kind == .problem ? "problema" : "procedimento")] \(item.label)"
        }.joined(separator: "\n")
    }

    static func decodeBridge(_ text: String, items: [Item]) throws -> [String: [String]] {
        struct Payload: Decodable { struct Row: Decodable { let index: String; let terms: [String] }; let items: [Row] }
        guard text.utf8.count <= 200_000,
              let payload = try? JSONDecoder().decode(Payload.self, from: Data(text.utf8)) else {
            throw OpenAITextIssue.invalidResponse
        }
        var terms: [String: [String]] = [:]
        for row in payload.items {
            guard let index = Int(row.index), (1...items.count).contains(index) else { throw OpenAITextIssue.invalidResponse }
            terms[items[index - 1].label] = row.terms.prefix(3)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { (1...120).contains($0.count) }
        }
        return terms
    }

    @MainActor
    static func englishTerms(for items: [Item]) async throws -> [String: [String]] {
        try await englishTermsWithUsage(for: items).terms
    }

    @MainActor
    static func englishTermsWithUsage(for items: [Item]) async throws
        -> (terms: [String: [String]], usage: OpenAITextUsage?) {
        let result = try await AITextSettings.configuredRequest(input: bridgeInput(items),
            instructions: AIPromptCatalog.snomedSearchTerms.instructions, responseFormat: .snomedSearchTerms)
        return (try decodeBridge(result.text, items: items), result.usage)
    }

    /// Tokens of one coding: the bridge (text model) and the decision calls, when reported.
    struct Usage: Equatable, Sendable {
        var bridge: OpenAITextUsage? = nil
        var decisionInputTokens: Int? = nil
    }

    struct Outcome: Sendable {
        var codings: [String: PatientIPSCoding] = [:]
        var usage = Usage()
    }

    actor UsageMeter {
        private(set) var usage = Usage()

        func addBridge(_ value: OpenAITextUsage?) {
            guard let value else { return }
            usage.bridge = usage.bridge.map { $0 + value } ?? value
        }

        func addDecision(_ tokens: Int?) {
            guard let tokens else { return }
            usage.decisionInputTokens = (usage.decisionInputTokens ?? 0) + tokens
        }
    }
}
