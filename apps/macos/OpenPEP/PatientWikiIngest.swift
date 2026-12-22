// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

/// Incremental update of a multi-page wiki. The sources the wiki already cites keep their labels,
/// in the order summary.md lists them; the new sources get the next labels, F(n+1) onward. The model
/// receives the current pages and only the new sources, and returns only the pages that change and
/// the facts of the new sources. Every other page is published again with the same bytes.
enum PatientWikiIngest {
    /// Ingests in a row before the next update is a full rebuild.
    static let maximumConsecutive = 10

    enum Decision: Sendable {
        case upToDate
        /// The reason, in words, goes to log.md; nil when no earlier wiki exists to compare.
        case rebuild(String?)
        case ingest(Plan)
    }

    struct Plan: Sendable {
        let summary: PatientWikiSummary
        /// Every page except summary.md, as stored.
        let pages: [PatientWikiPage]
        /// The sources after the ingest, in label order: F1...Fn as before, then the new ones.
        let sources: [PatientWikiSource]
        /// The entries in the same order, so F# indexes them.
        let entries: [PatientHistoryEntry]
        let previousCount: Int
        let input: String

        var newLabels: Set<String> { Set((previousCount..<sources.count).map { "F\($0 + 1)" }) }

        /// The context with the entries in label order, for the fact binder.
        func labelled(_ context: PatientWikiContext) -> PatientWikiContext {
            PatientWikiContext(patient: context.patient, writingAllowed: context.writingAllowed, entries: entries,
                exclusions: context.exclusions, fingerprint: context.fingerprint, input: input,
                evidenceFingerprint: context.evidenceFingerprint, corrections: context.corrections)
        }
    }

    /// Whether the wiki can take only the new sources. `fileState` gives the current file hashes of
    /// the cited sources; the lint findings of the stored pages decide whether old sources changed.
    static func decide(snapshot: PatientWikiSnapshot, context: PatientWikiContext, log: Data?,
                       mode: PatientWikiUpdateMode, fileState: PatientWikiSourceState?) -> Decision {
        guard let summary = snapshot.summary else { return .rebuild(nil) }
        if mode == .rebuild { return .rebuild("pedida") }
        let currentPrompt = summary.promptVersion == PatientWikiGeneration.prompt.id
        if summary.sourceFingerprint == context.fingerprint && currentPrompt {
            return mode == .automatic ? .upToDate : .rebuild("pedida")
        }
        guard summary.pageEntries != nil, let all = snapshot.pages, snapshot.pagesIssue == nil else {
            return .rebuild("sem wiki em páginas")
        }
        guard currentPrompt else { return .rebuild("prompt alterado") }
        guard consecutiveIngests(in: log) < maximumConsecutive else {
            return .rebuild("\(maximumConsecutive) ingestões seguidas")
        }
        // Every source the wiki was written from must still be there, with the same text and file.
        var previous: [PatientHistoryEntry] = []
        for source in summary.sources {
            guard let entry = context.entries.first(where: { $0.id == source.id && $0.source == source.path }),
                  PatientAIContext.digest(Data(entry.text.utf8)) == source.sha256 else {
                return .rebuild("fontes alteradas ou ausentes")
            }
            previous.append(entry)
        }
        if let fileState, PatientWikiLint.sources(all, state: fileState).contains(where: {
            $0.rule == .changedSource || $0.rule == .missingSource
        }) {
            return .rebuild("fontes alteradas ou ausentes")
        }
        // A complementary note or correction can retract what pages and facts say: rebuild.
        guard let digest = lastCorrectionsDigest(in: log) else { return .rebuild("registro sem as correções usadas") }
        guard digest == PatientAIContext.digest(Data(context.corrections.utf8)) else {
            return .rebuild("correções alteradas")
        }
        let known = Set(summary.sources.map { $0.id + "|" + $0.path })
        let added = context.entries.filter { !known.contains($0.id + "|" + $0.source) }
        guard !added.isEmpty else { return .rebuild("cobertura alterada") }
        // An addendum amends a note the pages already cite: those pages and facts must be read again.
        guard !added.contains(where: { $0.source.hasPrefix("content/notes/addenda/") }) else {
            return .rebuild("adendo a nota citada")
        }
        let entries = previous + added
        guard entries.count <= 1_000 else { return .rebuild("fontes demais") }
        let pages = all.filter { $0.path != PatientWikiPagePath.summary }
        let input = input(summary: summary, pages: all, entries: entries, previousCount: previous.count,
                          context: context)
        guard input.count <= PatientAIContext.maximumCharacters else { return .rebuild("entrada longa") }
        return .ingest(Plan(summary: summary, pages: pages,
            sources: entries.map { PatientWikiSource(id: $0.id, path: $0.source,
                                                     sha256: PatientAIContext.digest(Data($0.text.utf8))) },
            entries: entries, previousCount: previous.count, input: input))
    }

    /// The current pages, the labels already cited, the facts already extracted and only the new
    /// sources in full, then the same coverage and corrections blocks as a full generation.
    static func input(summary: PatientWikiSummary, pages: [PatientWikiPage], entries: [PatientHistoryEntry],
                      previousCount: Int, context: PatientWikiContext) -> String {
        var parts = ["Wiki atual. As páginas não devolvidas ficam exatamente como estão."]
        if let overview = summary.overview { parts.append("Resumo breve atual: " + overview) }
        let ordered = pages.sorted {
            (rank($0.path), $0.path) < (rank($1.path), $1.path)
        }
        for page in ordered {
            let markdown = page.path == PatientWikiPagePath.summary ? narrative(of: page.markdown) : page.markdown
            parts.append("--- página: \(page.path) · título: \(page.title) ---\n"
                         + markdown.trimmingCharacters(in: .newlines) + "\n--- fim da página ---")
        }
        let previous = entries.prefix(previousCount).enumerated().map { index, entry in
            "- F\(index + 1) · \(entry.title) · \(entry.timestamp) · \(entry.status)"
        }
        parts.append("Fontes já citadas pela wiki, não reenviadas (use os mesmos rótulos):\n"
                     + previous.joined(separator: "\n"))
        let labels = Dictionary(summary.sources.enumerated().map { ($0.element.id + "|" + $0.element.path, $0.offset + 1) },
                                uniquingKeysWith: { first, _ in first })
        let facts = summary.proposals.compactMap { fact -> String? in
            guard let label = labels[fact.source.id + "|" + fact.source.path] else { return nil }
            return "- F\(label) · \(fact.draft.kind.rawValue) · \(fact.draft.label)"
        }
        parts.append("Fatos já extraídos (não repita):\n" + (facts.isEmpty ? "- nenhum" : facts.joined(separator: "\n")))
        let added = entries.enumerated().dropFirst(previousCount).map { index, entry in
            "[F\(index + 1)] \(entry.title) · \(entry.timestamp) · \(entry.status)\n"
                + UnifiedPrescription.clinicalText(entry.text)
        }
        parts.append("Fontes novas:\n\n" + added.joined(separator: "\n\n"))
        var tail = ""
        if let last = entries.enumerated().filter({ $0.element.source.hasPrefix("content/notes/final/") })
            .max(by: { $0.element.timestamp < $1.element.timestamp }) {
            tail += "Último atendimento finalizado elegível: \(last.element.timestamp) [F\(last.offset + 1)].\n\n"
        }
        tail += "Cobertura calculada pelo aplicativo: \(context.exclusions.description)"
        tail += "\n\nCorreções humanas (orientações separadas; não criam diagnóstico confirmado):\n" + context.corrections
        parts.append(tail)
        return parts.joined(separator: "\n\n")
    }

    private static func rank(_ path: String) -> Int {
        path == PatientWikiPagePath.index ? 0 : path == PatientWikiPagePath.summary ? 1 : 2
    }

    /// summary.md without its first block (the "# Resumo breve" heading and the overview line).
    static func narrative(of markdown: String) -> String {
        let heading = "# Resumo breve\n\n"
        guard markdown.hasPrefix(heading) else { return markdown }
        let rest = markdown.dropFirst(heading.count)
        guard let end = rest.range(of: "\n\n") else { return "" }
        return String(rest[end.upperBound...])
    }

    /// Merges the answer into the stored wiki. Pages the model did not return are kept as they were,
    /// with their citations; returned pages are resolved against every label, old and new.
    static func publication(_ generation: PatientWikiGeneration, plan: Plan, context: PatientWikiContext,
                            sent: [PatientWikiCitation], newFacts: [PatientWikiFact], omittedFactCount: Int,
                            model: String, generatedAt: String, state: PatientWikiSourceState?) throws
        -> PatientWikiPublication {
        var findings: [PatientWikiLintFinding] = []
        var pages = Dictionary(uniqueKeysWithValues: plan.pages.map { ($0.path, $0) })
        var returned: [String] = []
        var summaryDraft: PatientWikiPageDraft?
        for draft in generation.pages {
            if draft.path == PatientWikiPagePath.summary { summaryDraft = draft; continue }
            let (page, invalid) = PatientWikiCitationResolver.resolve(draft, sent: sent)
            pages[draft.path] = page
            returned.append(draft.path)
            findings += invalid
        }
        guard pages.count < PatientWikiPagePath.maximumCount, pages[PatientWikiPagePath.index] != nil else {
            throw OpenAITextIssue.invalidResponse
        }
        let previousSummary = plan.summary.page
        let narrative = summaryDraft?.markdown ?? Self.narrative(of: previousSummary.markdown)
        let (summary, invalid) = PatientWikiCitationResolver.resolve(PatientWikiPageDraft(
            path: PatientWikiPagePath.summary, title: summaryDraft?.title ?? previousSummary.title,
            markdown: generation.summaryMarkdown(narrative: narrative),
            sources: (summaryDraft?.sources ?? []) + generation.overview.sources), sent: sent)
        findings += invalid
        let others = pages.values.sorted { (rank($0.path), $0.path) < (rank($1.path), $1.path) }
        findings = PatientWikiLint.sorted(findings + PatientWikiLint.run([summary] + others, state: state))

        // Earlier proposals stay as they were; new facts follow, up to the 100 summary.md accepts.
        var proposals = plan.summary.proposals
        var omitted = plan.summary.omittedFactCount + omittedFactCount
        for fact in newFacts where !proposals.contains(where: { $0.id == fact.id }) {
            if proposals.count < 100 { proposals.append(fact) } else { omitted += 1 }
        }
        let written = [PatientWikiPagePath.summary] + returned.sorted { (rank($0), $0) < (rank($1), $1) }
        var log = PatientWikiLogEntry(generatedAt: generatedAt, model: model,
            promptVersion: AIPromptCatalog.patientWikiIngest.id, sourceFingerprint: context.fingerprint,
            evidenceFingerprint: context.evidenceFingerprint, sent: Array(sent.dropFirst(plan.previousCount)),
            pages: written, findings: findings)
        log.kind = .ingest
        log.correctionsDigest = PatientAIContext.digest(Data(context.corrections.utf8))
        log.previousSourceCount = plan.previousCount
        log.keptPages = plan.pages.map(\.path).filter { !returned.contains($0) }
            .sorted { (rank($0), $0) < (rank($1), $1) }
        return PatientWikiPublication(
            summary: PatientWikiSummaryInput(markdown: summary.markdown, sourceFingerprint: context.fingerprint,
                model: model, generatedAt: generatedAt, sources: plan.sources, overview: generation.overviewText,
                exclusions: context.exclusions, proposals: proposals,
                // The wiki keeps the structure of the full prompt; the ingest prompt is named in log.md.
                promptVersion: PatientWikiGeneration.prompt.id, omittedFactCount: min(omitted, 100),
                evidenceFingerprint: context.evidenceFingerprint, citations: summary.citations),
            pages: others, log: log)
    }

    /// Ingest entries at the end of log.md since the last rebuild; an entry without a kind is a rebuild.
    static func consecutiveIngests(in log: Data?) -> Int {
        var count = 0
        for entry in entries(in: log).reversed() {
            guard entry.contains("\n- Tipo: ingest\n") else { break }
            count += 1
        }
        return count
    }

    static func lastCorrectionsDigest(in log: Data?) -> String? {
        let prefix = "- Digest das correções: "
        guard let last = entries(in: log).last else { return nil }
        return last.components(separatedBy: "\n").first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    private static func entries(in log: Data?) -> [String] {
        guard let log, let text = String(data: log, encoding: .utf8) else { return [] }
        return Array(text.components(separatedBy: "\n## ").dropFirst())
    }
}
