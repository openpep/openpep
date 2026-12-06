// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// A source cited by a wiki page: durable id, path and the SHA-256 of the file bytes, the same
/// digest kept by the audit log, the raw fichas and the IPS validations. `label` is the [F#]
/// marker in the page text. The hash of the extracted text only tells the app to read again.
struct PatientWikiCitation: Codable, Equatable, Hashable, Sendable {
    let label: String
    let id: String
    let path: String
    let sha256: String
}

struct PatientWikiPage: Equatable, Sendable {
    let path: String
    let title: String
    let markdown: String
    let citations: [PatientWikiCitation]
}

/// A page file named in summary.md, with the SHA-256 of its bytes.
struct PatientWikiPageEntry: Codable, Equatable, Sendable {
    let path: String
    let sha256: String
}

/// A page as the model returns it, before the app resolves its citations.
struct PatientWikiPageDraft: Decodable, Equatable, Sendable {
    let path: String
    let title: String
    let markdown: String
    let sources: [String]
}

enum PatientWikiPagePath {
    static let index = "index.md"
    static let summary = "summary.md"
    static let log = "log.md"
    /// Files a generation always owns; it also replaces the pages the previous summary.md listed.
    /// Everything else (review.json, overview.json, corrections.md, unknown files) is carried over.
    static let generated: Set<String> = [index, summary, log]
    /// Pages in one generation, index.md and summary.md included.
    static let maximumCount = 40

    /// index.md, summary.md or folder/name.md: one level, lowercase ASCII words joined by hyphens.
    static func isValid(_ path: String) -> Bool {
        if path == index || path == summary { return true }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].hasSuffix(".md") else { return false }
        let folder = String(parts[0]), name = String(parts[1].dropLast(3))
        return folder.count <= 60 && name.count <= 96 && isSlug(folder) && isSlug(name)
    }

    private static func isSlug(_ value: String) -> Bool {
        value.range(of: "^[a-z0-9]+(?:-[a-z0-9]+)*$", options: .regularExpression) != nil
    }

    /// The page a relative link points to, or nil for external, absolute or escaping targets.
    static func resolve(_ target: String, from page: String) -> String? {
        var value = target
        if let hash = value.firstIndex(of: "#") { value = String(value[..<hash]) }
        guard !value.isEmpty, !value.hasPrefix("/"),
              !value.contains(":"), !value.contains("\\"), !value.contains("?") else { return nil }
        var parts = page.split(separator: "/").dropLast().map(String.init)
        for component in value.split(separator: "/", omittingEmptySubsequences: false) {
            switch component {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            case "": return nil
            default: parts.append(String(component))
            }
        }
        let path = parts.joined(separator: "/")
        return isValid(path) ? path : nil
    }
}

enum PatientWikiMarkdown {
    struct Link: Equatable, Sendable {
        let text: String
        let target: String
    }

    /// [F3] not followed by "(": a link whose text happens to be F3 is a link.
    static let citationPattern = #"\[F([0-9]+)\](?!\()"#
    static let linkPattern = #"(?<!!)\[([^\[\]\n]+)\]\(([^()\s]+)\)"#

    static func links(in markdown: String) -> [Link] {
        matches(linkPattern, in: markdown).compactMap { match in
            guard let text = Range(match.range(at: 1), in: markdown),
                  let target = Range(match.range(at: 2), in: markdown) else { return nil }
            return Link(text: String(markdown[text]), target: String(markdown[target]))
        }
    }

    static func citationLabels(in markdown: String) -> [String] {
        var seen = Set<String>()
        return matches(citationPattern, in: markdown).compactMap { match in
            Range(match.range(at: 1), in: markdown).map { "F" + markdown[$0] }
        }.filter { seen.insert($0).inserted }
    }

    /// Keeps only the text of each Markdown link, for readers that show summary.md without its pages.
    static func plainLinks(_ markdown: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: linkPattern) else { return markdown }
        return expression.stringByReplacingMatches(in: markdown, range: NSRange(markdown.startIndex..., in: markdown),
                                                   withTemplate: "$1")
    }

    /// Removes the given [F#] markers and the space before each one.
    static func removingCitations(_ labels: Set<String>, from markdown: String) -> String {
        guard !labels.isEmpty else { return markdown }
        var result = markdown
        for match in matches(#" ?"# + citationPattern, in: markdown).reversed() {
            guard let number = Range(match.range(at: 1), in: markdown),
                  labels.contains("F" + markdown[number]),
                  let range = Range(match.range, in: result) else { continue }
            result.removeSubrange(range)
        }
        return result
    }

    private static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }
}

/// Turns the model's [F#] labels into citations of the sources actually sent. A label outside
/// that list is removed from the text and reported; it never fails the whole wiki.
enum PatientWikiCitationResolver {
    static func resolve(_ draft: PatientWikiPageDraft, sent: [PatientWikiCitation])
        -> (page: PatientWikiPage, findings: [PatientWikiLintFinding]) {
        let available = Dictionary(sent.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
        let inText = PatientWikiMarkdown.citationLabels(in: draft.markdown)
        var seen = Set<String>()
        let labels = (inText + draft.sources).filter { seen.insert($0).inserted }
        let invalid = labels.filter { available[$0] == nil }
        let markdown = PatientWikiMarkdown.removingCitations(Set(invalid), from: draft.markdown)
        let citations = labels.compactMap { available[$0] }.sorted {
            (Int($0.label.dropFirst()) ?? 0) < (Int($1.label.dropFirst()) ?? 0)
        }
        let findings = invalid.map {
            PatientWikiLintFinding(rule: .invalidCitation, page: draft.path,
                detail: $0.range(of: "^F[0-9]{1,6}$", options: .regularExpression) == nil ? "fora do formato F#" : $0)
        }
        return (PatientWikiPage(path: draft.path, title: draft.title, markdown: markdown, citations: citations), findings)
    }
}

/// One deterministic check result. It carries paths, labels and identifiers, never clinical text.
struct PatientWikiLintFinding: Codable, Equatable, Hashable, Sendable {
    enum Rule: String, Codable, Sendable {
        case brokenLink = "broken_link"
        case invalidCitation = "invalid_citation"
        case missingSource = "missing_source"
        case changedSource = "changed_source"
        case orphanPage = "orphan_page"
        case addendumAfterNote = "addendum_after_note"
    }

    let rule: Rule
    let page: String
    let detail: String

    var message: String {
        switch rule {
        case .brokenLink: "Link sem página correspondente: \(detail)."
        case .invalidCitation: "Citação \(detail) sem fonte enviada; foi removida do texto."
        case .missingSource: "A fonte \(detail) não está mais disponível."
        case .changedSource: "O arquivo da fonte \(detail) mudou depois da geração."
        case .orphanPage: "Página sem caminho a partir do índice."
        case .addendumAfterNote: "A consulta citada recebeu adendo depois da geração: \(detail)."
        }
    }
}

/// The sources as they are now, for the checks that compare a page with the record.
struct PatientWikiSourceState: Equatable, Sendable {
    /// SHA-256 of each cited file by path; a path without a value is no longer a regular file.
    var fileHashes: [String: String]
    /// Verified addenda ids by encounter id.
    var addenda: [String: [String]]
    /// Every source id sent to the generation being checked.
    var generationSourceIDs: Set<String>

    static func current(for patient: PatientSummary, pages: [PatientWikiPage],
                        generationSourceIDs: Set<String>, store: PatientWikiStore = PatientWikiStore()) -> Self {
        current(for: patient, paths: Set(pages.flatMap(\.citations).map(\.path)),
                generationSourceIDs: generationSourceIDs, store: store)
    }

    static func current(for patient: PatientSummary, paths: Set<String>,
                        generationSourceIDs: Set<String>, store: PatientWikiStore = PatientWikiStore()) -> Self {
        var hashes: [String: String] = [:]
        for path in paths {
            hashes[path] = store.sourceFileDigest(for: patient, path: path)
        }
        var addenda: [String: [String]] = [:]
        for encounter in patient.encounters {
            if case let .verified(finalization) = encounter.finalizationStatus, !finalization.addenda.isEmpty {
                addenda[encounter.metadata.encounterID] = finalization.addenda.map(\.metadata.addendumID)
            }
        }
        return Self(fileHashes: hashes, addenda: addenda, generationSourceIDs: generationSourceIDs)
    }
}

/// Code checks run on every write and again when the wiki is shown. They never block publication.
enum PatientWikiLint {
    static func run(_ pages: [PatientWikiPage], state: PatientWikiSourceState?) -> [PatientWikiLintFinding] {
        sorted(structure(pages) + (state.map { sources(pages, state: $0) } ?? []))
    }

    /// Broken internal links and pages not reachable from index.md.
    static func structure(_ pages: [PatientWikiPage]) -> [PatientWikiLintFinding] {
        let paths = Set(pages.map(\.path))
        var findings: [PatientWikiLintFinding] = []
        var edges: [String: [String]] = [:]
        for page in pages {
            for link in PatientWikiMarkdown.links(in: page.markdown) {
                if let target = PatientWikiPagePath.resolve(link.target, from: page.path), paths.contains(target) {
                    edges[page.path, default: []].append(target)
                } else {
                    findings.append(.init(rule: .brokenLink, page: page.path, detail: String(link.target.prefix(200))))
                }
            }
        }
        var reached: Set<String> = paths.contains(PatientWikiPagePath.index) ? [PatientWikiPagePath.index] : []
        var queue = Array(reached)
        while let next = queue.popLast() {
            for target in edges[next] ?? [] where reached.insert(target).inserted { queue.append(target) }
        }
        for path in paths.subtracting(reached) {
            findings.append(.init(rule: .orphanPage, page: path, detail: ""))
        }
        return sorted(findings)
    }

    /// Cited files that changed or disappeared, and cited final notes that received an addendum
    /// the generation did not read.
    static func sources(_ pages: [PatientWikiPage], state: PatientWikiSourceState) -> [PatientWikiLintFinding] {
        var findings: [PatientWikiLintFinding] = []
        for page in pages {
            for citation in page.citations {
                let name = "\(citation.label) (\(citation.id))"
                if let current = state.fileHashes[citation.path] {
                    if current != citation.sha256 {
                        findings.append(.init(rule: .changedSource, page: page.path, detail: name))
                    }
                } else {
                    findings.append(.init(rule: .missingSource, page: page.path, detail: name))
                }
                guard citation.path.hasPrefix("content/notes/final/") else { continue }
                for addendum in state.addenda[citation.id] ?? [] where !state.generationSourceIDs.contains(addendum) {
                    findings.append(.init(rule: .addendumAfterNote, page: page.path, detail: "\(name) · \(addendum)"))
                }
            }
        }
        return sorted(findings)
    }

    /// Deduplicated, in page order, so the log and the screen list them the same way.
    static func sorted(_ findings: [PatientWikiLintFinding]) -> [PatientWikiLintFinding] {
        Array(Set(findings)).sorted { ($0.page, $0.rule.rawValue, $0.detail) < ($1.page, $1.rule.rawValue, $1.detail) }
    }
}

/// One generation in log.md, written by the app. It records identifiers, hashes, paths, token
/// counts and the check results; no clinical text.
struct PatientWikiLogEntry: Equatable, Sendable {
    static let header = """
        # Registro da wiki

        Escrito pelo aplicativo a cada geração; a IA não edita este arquivo. Contém identificadores, \
        hashes, caminhos e resultados da conferência, sem texto clínico.

        """

    /// `rebuild` rewrites every page from every source; `ingest` sends only the new sources and
    /// rewrites only the pages the model returns.
    enum Kind: String, Sendable {
        case rebuild, ingest
    }

    let generatedAt: String
    let model: String
    let promptVersion: String
    let sourceFingerprint: String
    let evidenceFingerprint: String?
    let sent: [PatientWikiCitation]
    let pages: [String]
    let findings: [PatientWikiLintFinding]
    var kind: Kind = .rebuild
    /// Why a rebuild ran instead of an ingest, in words; nil for an ingest or an unexplained rebuild.
    var reason: String? = nil
    /// SHA-256 of the corrections block sent, so the next ingest knows whether it changed.
    var correctionsDigest: String? = nil
    var wikiUsage: OpenAITextUsage? = nil
    var codingUsage: SNOMEDDecisionCoder.Usage? = nil
    /// Ingest only: sources already cited by the wiki and not sent again, and pages kept byte for byte.
    var previousSourceCount: Int? = nil
    var keptPages: [String]? = nil

    var markdown: String {
        var lines = ["", "## \(generatedAt)", "",
                     "- Tipo: \(kind.rawValue)" + (reason.map { " · motivo: \($0)" } ?? ""),
                     "- Modelo: \(model)",
                     "- Prompt: \(promptVersion)",
                     "- Fingerprint das fontes: \(sourceFingerprint)"]
        if let evidenceFingerprint { lines.append("- Fingerprint das evidências: \(evidenceFingerprint)") }
        if let correctionsDigest { lines.append("- Digest das correções: \(correctionsDigest)") }
        if let wikiUsage {
            lines.append("- Tokens da wiki: entrada \(wikiUsage.inputTokens) · saída \(wikiUsage.outputTokens)")
        }
        if let codingUsage, codingUsage.bridge != nil || codingUsage.decisionInputTokens != nil {
            var parts: [String] = []
            if let bridge = codingUsage.bridge {
                parts.append("ponte entrada \(bridge.inputTokens) · saída \(bridge.outputTokens)")
            }
            if let decision = codingUsage.decisionInputTokens { parts.append("decisão entrada \(decision)") }
            lines.append("- Tokens da codificação SNOMED: " + parts.joined(separator: "; "))
        }
        lines.append("- Fontes enviadas (\(sent.count)):")
        lines += sent.map { "  - \($0.label) · \($0.id) · \($0.path) · sha256 \($0.sha256)" }
        if let previousSourceCount {
            lines.append("- Fontes já citadas, não reenviadas: \(previousSourceCount)")
        }
        lines.append("- Páginas escritas (\(pages.count)):")
        lines += pages.map { "  - \($0)" }
        if let keptPages {
            lines.append("- Páginas mantidas sem alteração (\(keptPages.count)):")
            lines += keptPages.map { "  - \($0)" }
        }
        if findings.isEmpty {
            lines.append("- Conferência: sem avisos")
        } else {
            lines.append("- Conferência: \(findings.count) \(findings.count == 1 ? "aviso" : "avisos")")
            lines += findings.map { "  - \($0.rule.rawValue) · \($0.page)" + ($0.detail.isEmpty ? "" : " · \($0.detail)") }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
