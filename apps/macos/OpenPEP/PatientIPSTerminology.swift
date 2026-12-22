// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

struct PatientIPSCoding: Codable, Equatable, Sendable {
    let system: String
    let version: String
    let code: String
    let display: String
    let mapping: String
    /// Probability given by a decision model; absent for local exact matches.
    var probability: Double? = nil
}

/// Offline lookup of the bundled SNOMED CT IPS subset. Identifiers never come from a model: exact
/// matches are local, and a decision model may only choose among the local candidates.
struct PatientIPSTerminology: Sendable {
    static let system = "http://snomed.info/sct"
    static let version = "http://snomed.info/sub/999991001000101/version/20240701"
    static let resourceDigest = "ad6b12c3a73b3664fe90f9b0d5bd2e339756ae6f91402e767987c1513021dc4a"
    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "snomed-ips-20240701", withExtension: "tsv"),
              let data = try? Data(contentsOf: url), PatientAIContext.digest(data) == resourceDigest else { return nil }
        return try? Self(data: data)
    }()

    let names: [String: String]
    private let exact: [String: Set<String>]
    private let termsByToken: [String: Set<String>]
    // Local Portuguese labels, not an official translation of SNOMED CT.
    private static let aliases: [String: String] = [
        "hipertensao arterial": "38341003", "hipertensao arterial sistemica": "38341003",
        "hipertensao essencial": "59621000", "diabetes mellitus tipo 2": "44054006",
        "diabetes tipo 2": "44054006", "obesidade": "414916001", "enxaqueca": "37796009",
        "asma": "195967001", "hipotireoidismo": "40930008", "colecistectomia": "38102005"
    ]

    init(data: Data) throws {
        guard data.count <= 10_000_000, let text = String(data: data, encoding: .utf8) else {
            throw OpenAITextIssue.invalidResponse
        }
        let lines = text.split(separator: "\n")
        guard lines.first == "conceptId\ttypeId\tterm" else { throw OpenAITextIssue.invalidResponse }
        var names: [String: String] = [:], terms: [String: Set<String>] = [:]
        for line in lines.dropFirst() {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count == 3, columns[0].range(of: "^[0-9]{6,18}$", options: .regularExpression) != nil,
                  !columns[2].isEmpty else { throw OpenAITextIssue.invalidResponse }
            if columns[1] == "900000000000003001" {
                guard names.updateValue(columns[2], forKey: columns[0]) == nil else { throw OpenAITextIssue.invalidResponse }
            }
            terms[PatientSearch.normalize(columns[2]), default: []].insert(columns[0])
        }
        guard terms.values.allSatisfy({ $0.allSatisfy { names[$0] != nil } }) else { throw OpenAITextIssue.invalidResponse }
        self.names = names
        exact = terms
        var index: [String: Set<String>] = [:]
        for term in terms.keys {
            for token in Self.tokens(term) { index[token, default: []].insert(term) }
        }
        termsByToken = index
    }

    func match(label: String, kind: PatientWikiFactKind) -> PatientIPSCoding? {
        // Other IPS bindings require domain-specific value sets; leave them textual.
        guard kind == .problem || kind == .procedure else { return nil }
        let key = PatientSearch.normalize(label)
        let alias = Self.aliases[key]
        let candidates = alias.map { Set([$0]) } ?? exact[key] ?? []
        guard candidates.count == 1, let id = candidates.first, let name = names[id],
              kind == .problem ? (name.hasSuffix("(disorder)") || name.hasSuffix("(finding)")) : name.hasSuffix("(procedure)") else { return nil }
        return PatientIPSCoding(system: Self.system, version: Self.version, code: id, display: name,
            mapping: alias == nil ? "exact-en@1" : "openpep-pt-labels@1")
    }

    static func validate(_ coding: PatientIPSCoding, label: String, kind: PatientWikiFactKind) throws {
        guard let bundled else { throw OpenAITextIssue.invalidResponse }
        if coding.mapping.hasPrefix("decision/") {
            // A decision coding may differ from the exact match, but only within the bundled subset.
            guard coding.system == system, coding.version == version,
                  coding.mapping.range(of: "^decision/(openAI|jev)/[A-Za-z0-9._-]{1,64}@1$", options: .regularExpression) != nil,
                  let name = bundled.names[coding.code], name == coding.display, fits(name, kind: kind),
                  let probability = coding.probability, probability.isFinite, (0...1).contains(probability) else {
                throw OpenAITextIssue.invalidResponse
            }
            return
        }
        guard coding == bundled.match(label: label, kind: kind) else { throw OpenAITextIssue.invalidResponse }
    }

    /// Coding after an edit: a decision coding survives while the label and kind stay the same;
    /// otherwise only the exact match applies.
    static func retained(_ coding: PatientIPSCoding?, from original: PatientWikiFactDraft?,
                         for draft: PatientWikiFactDraft) -> PatientIPSCoding? {
        if let coding, coding.mapping.hasPrefix("decision/"),
           original?.label == draft.label, original?.kind == draft.kind { return coding }
        return bundled?.match(label: draft.label, kind: draft.kind)
    }

    struct Candidate: Equatable, Sendable {
        let code: String
        let name: String
    }

    private static let stopWords: Set<String> = ["of", "the", "and", "or", "with", "without", "to", "in", "on", "by",
        "due", "a", "an", "for", "from", "at", "as", "nos", "structure"]

    /// Words of a description without its semantic tag, such as "(disorder)".
    static func tokens(_ text: String) -> Set<String> {
        var value = text
        if let range = value.range(of: #"\s*\([^()]*\)\s*$"#, options: .regularExpression) { value.removeSubrange(range) }
        return Set(PatientSearch.normalize(value)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 2 && !stopWords.contains($0) })
    }

    static func fits(_ name: String, kind: PatientWikiFactKind) -> Bool {
        switch kind {
        case .problem: ["(disorder)", "(finding)", "(situation)"].contains { name.hasSuffix($0) }
        case .procedure: ["(procedure)", "(regime/therapy)"].contains { name.hasSuffix($0) }
        default: false
        }
    }

    /// Concepts whose descriptions share the most words with any query, best first. Offline; a
    /// decision model later chooses among them, so no identifier ever comes from a model.
    func candidates(for queries: [String], kind: PatientWikiFactKind, limit: Int) -> [Candidate] {
        var best: [String: Double] = [:]
        for query in queries {
            let wanted = Self.tokens(query)
            guard !wanted.isEmpty else { continue }
            var terms = Set<String>()
            for token in wanted { terms.formUnion(termsByToken[token] ?? []) }
            for term in terms {
                let have = Self.tokens(term)
                let shared = Double(have.intersection(wanted).count)
                guard shared > 0 else { continue }
                let score = shared / Double(have.union(wanted).count)
                for code in exact[term] ?? [] {
                    guard let name = names[code], Self.fits(name, kind: kind) else { continue }
                    if score > best[code] ?? 0 { best[code] = score }
                }
            }
        }
        return best.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit).compactMap { code, _ in names[code].map { Candidate(code: code, name: $0) } }
    }
}
