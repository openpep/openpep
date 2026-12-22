// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

struct PatientWikiExclusions: Codable, Equatable, Sendable {
    var drafts = 0
    var aiProvenance = 0
    var unavailable = 0

    var description: String {
        "Fora desta geração: \(drafts) rascunhos ou documentos provisórios; "
        + "\(aiProvenance) fontes de propostas de IA; \(unavailable) registros sem texto utilizável."
    }

    var isValid: Bool { [drafts, aiProvenance, unavailable].allSatisfy { (0...100_000).contains($0) } }
}

/// Wiki-specific context: does not broaden the source contract of transient AI answers.
struct PatientWikiContext: Sendable {
    let patient: PatientSummary
    let writingAllowed: Bool
    let entries: [PatientHistoryEntry]
    let exclusions: PatientWikiExclusions
    let fingerprint: String
    let input: String
    /// Everything in the fingerprint except complementary notes and corrections.
    let evidenceFingerprint: String
    /// The corrections block sent with the sources: active complementary notes, then legacy corrections.
    var corrections: String = ""

    static func load(context: PatientHistoryContext, corrections: String) throws -> Self {
        let granted = context.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
        let vault = try VaultReader().open(context.vaultURL)
        guard let patient = vault.patients.first(where: { $0.patientID == context.patientID }) else {
            throw PatientAIIssue.patientUnavailable
        }
        let history = try PatientHistoryReader().load(patientID: context.patientID,
            vaultURL: context.vaultURL, authorizationURL: context.authorizationURL)
        return try make(patient: patient, entries: history.entries, corrections: corrections,
                        writingAllowed: vault.writingAllowed)
    }

    static func make(patient: PatientSummary, entries all: [PatientHistoryEntry],
                     corrections: String, writingAllowed: Bool = true) throws -> Self {
        let clinical = try PatientAIContext.make(patient: patient, entries: all,
            corrections: corrections, writingAllowed: writingAllowed)
        var entries = clinical.entries
        if let record = patient.record {
            guard record.patientID == patient.patientID else { throw PatientAIIssue.patientUnavailable }
            var lines: [String] = []
            if let name = record.fullName { lines.append("Nome cadastrado: \(name)") }
            if let name = record.preferredName { lines.append("Nome de preferência: \(name)") }
            if let birth = record.birthDate { lines.append("Data de nascimento: \(birth)") }
            for alert in record.alerts {
                lines.append("Alerta cadastrado (\(alert.type.rawValue)), registrado em \(alert.recordedAt): "
                             + "\(alert.description). Origem informada: \(alert.source)")
            }
            if !lines.isEmpty {
                entries.append(PatientHistoryEntry(id: patient.patientID, title: "Cadastro selecionado",
                    timestamp: record.updatedAt, status: "Cadastro; não é confirmação clínica atual",
                    text: lines.joined(separator: "\n"), source: "patient.yaml", assetID: nil, issue: nil))
            }
        }
        let selected = Set(clinical.entries.map(\.id))
        let provenance = Set(patient.encounters.flatMap { $0.draft.metadata.sourceIDs })
        let drafts = Set(patient.encounters.filter { $0.finalizationStatus == .draft }.map { $0.metadata.encounterID })
        let provisional = Set(patient.rawAssets.filter { $0.encounterID.map(drafts.contains) == true }.map(\.assetID))
        var exclusions = PatientWikiExclusions()
        for entry in all where !selected.contains(entry.id) && !entry.isComplementary {
            if entry.assetID.map(provenance.contains) == true { exclusions.aiProvenance += 1 }
            else if entry.source.hasPrefix("content/notes/drafts/") || entry.assetID.map(provisional.contains) == true {
                exclusions.drafts += 1
            } else { exclusions.unavailable += 1 }
        }
        let pieces = entries.enumerated().map { index, entry in
            "[F\(index + 1)] \(entry.title) · \(entry.timestamp) · \(entry.status)\n\(UnifiedPrescription.clinicalText(entry.text))"
        }
        var input = pieces.joined(separator: "\n\n")
        if let last = entries.enumerated().filter({ $0.element.source.hasPrefix("content/notes/final/") })
            .max(by: { $0.element.timestamp < $1.element.timestamp }) {
            input += "\n\nÚltimo atendimento finalizado elegível: \(last.element.timestamp) [F\(last.offset + 1)]."
        }
        input += "\n\nCobertura calculada pelo aplicativo: \(exclusions.description)"
        let evidenceFingerprint = PatientAIContext.digest(Data(("wiki-evidence-v1\n" + PatientWikiGeneration.prompt.id + "\n"
            + PatientWikiGeneration.instructions + "\n" + clinical.evidenceFingerprint + "\n" + input).utf8))
        input += "\n\nCorreções humanas (orientações separadas; não criam diagnóstico confirmado):\n" + clinical.corrections
        guard input.count <= PatientAIContext.maximumCharacters else { throw PatientAIIssue.tooLong }
        let fingerprint = PatientAIContext.digest(Data(("wiki-003-v1\n" + PatientWikiGeneration.prompt.id + "\n"
            + PatientWikiGeneration.instructions + "\n" + clinical.fingerprint + "\n" + input).utf8))
        return Self(patient: patient, writingAllowed: writingAllowed, entries: entries,
                    exclusions: exclusions, fingerprint: fingerprint, input: input,
                    evidenceFingerprint: evidenceFingerprint, corrections: clinical.corrections)
    }
}

enum PatientWikiGenerationIssue: Error, LocalizedError, Equatable, Sendable {
    case overviewTooLong(wordCount: Int, maximum: Int)

    var errorDescription: String? {
        switch self {
        case let .overviewTooLong(wordCount, maximum):
            "O resumo breve retornado tem \(wordCount) palavras; o limite é \(maximum). O resumo anterior foi mantido."
        }
    }
}

/// Safe local reason for rejecting a provider response. It deliberately carries
/// only schema locations and bounded counts, never returned text or raw errors.
struct PatientWikiGenerationDiagnostic: Equatable, Sendable {
    enum Code: String, Sendable {
        case responseTooLarge
        case malformedJSON
        case invalidSourceCount
        case invalidPageCount
        case missingRequiredPage
        case invalidPagePath
        case duplicatePage
        case invalidPageTitle
        case emptyPage
        case pageTooLong
        case pageControlCharacters
        case overviewTooLong
        case emptyParagraph
        case paragraphTooLong
        case paragraphControlCharacters
        case paragraphMarkup
        case emptySources
        case tooManySources
        case duplicateSource
        case unknownSource
    }

    let code: Code
    let pageIndex: Int?
    let sourceIndex: Int?
    let count: Int?
    let maximum: Int?

    init(code: Code, pageIndex: Int? = nil, sourceIndex: Int? = nil, count: Int? = nil, maximum: Int? = nil) {
        self.code = code
        self.pageIndex = pageIndex
        self.sourceIndex = sourceIndex
        self.count = count
        self.maximum = maximum
    }

    var message: String {
        switch code {
        case .responseTooLarge: "A resposta excedeu o limite local antes da validação. O resumo anterior foi mantido."
        case .malformedJSON: "A resposta chegou, mas não está no formato estruturado esperado. O resumo anterior foi mantido."
        case .invalidSourceCount: "As fontes disponíveis não puderam ser conferidas. O resumo anterior foi mantido."
        case .invalidPageCount: "A resposta trouxe uma quantidade de páginas que a wiki não aceita. O resumo anterior foi mantido."
        case .missingRequiredPage: "A resposta veio sem o índice ou sem o resumo da wiki. O resumo anterior foi mantido."
        case .invalidPagePath: "Uma página da wiki veio com um caminho não aceito. O resumo anterior foi mantido."
        case .duplicatePage: "A resposta repetiu uma página da wiki. O resumo anterior foi mantido."
        case .invalidPageTitle: "Uma página da wiki veio sem título válido. O resumo anterior foi mantido."
        case .emptyPage: "Uma página da wiki veio sem texto. O resumo anterior foi mantido."
        case .pageTooLong: "Uma página da wiki excede o limite local. O resumo anterior foi mantido."
        case .pageControlCharacters: "Uma página da wiki contém caracteres inválidos. O resumo anterior foi mantido."
        case .overviewTooLong:
            if let count, let maximum {
                "O resumo breve retornado tem \(count) palavras; o limite é \(maximum). O resumo anterior foi mantido."
            } else {
                "O resumo breve retornado ultrapassa o limite de 20 palavras. O resumo anterior foi mantido."
            }
        case .emptyParagraph: "O resumo breve veio sem texto. O resumo anterior foi mantido."
        case .paragraphTooLong: "O resumo breve excede o limite local. O resumo anterior foi mantido."
        case .paragraphControlCharacters: "O resumo breve contém caracteres inválidos. O resumo anterior foi mantido."
        case .paragraphMarkup: "O resumo breve contém marcações não aceitas. O resumo anterior foi mantido."
        case .emptySources: "O resumo breve veio sem fonte vinculada. O resumo anterior foi mantido."
        case .tooManySources: "Um item da wiki trouxe fontes demais. O resumo anterior foi mantido."
        case .duplicateSource: "O resumo breve repetiu uma fonte. O resumo anterior foi mantido."
        case .unknownSource: "O resumo breve aponta para uma fonte que não está disponível. O resumo anterior foi mantido."
        }
    }
}

/// The model's multi-page answer. Structure is checked here; citations are resolved and links
/// checked by the app afterwards, so a bad [F#] or link is reported instead of failing the wiki.
struct PatientWikiGeneration: Decodable, Sendable {
    struct Paragraph: Decodable, Sendable {
        let text: String
        let sources: [String]
    }
    let overview: Paragraph
    let pages: [PatientWikiPageDraft]
    let facts: [PatientWikiFactDraft]

    static let prompt = AIPromptCatalog.patientWiki
    static let instructions = prompt.instructions
    static let maximumOverviewWords = 20
    static let maximumPages = PatientWikiPagePath.maximumCount
    static let maximumPageCharacters = 20_000

    /// `partial` reads an ingest answer: only the pages created or replaced, possibly none, and
    /// index.md and summary.md only when they change.
    static func decode(_ text: String, sourceCount: Int, partial: Bool = false,
                       diagnostic: ((PatientWikiGenerationDiagnostic) -> Void)? = nil) throws -> Self {
        guard text.utf8.count <= OpenAITextService.Limits.patientWiki.responseBytes else {
            try reject(.init(code: .responseTooLarge), diagnostic: diagnostic)
        }

        let decoded: Self
        do {
            decoded = try JSONDecoder().decode(Self.self, from: Data(text.utf8))
        } catch {
            try reject(.init(code: .malformedJSON), diagnostic: diagnostic)
        }
        guard (1...1_000).contains(sourceCount) else {
            try reject(.init(code: .invalidSourceCount, count: sourceCount, maximum: 1_000), diagnostic: diagnostic)
        }
        try validate(decoded.overview, sourceCount: sourceCount, diagnostic: diagnostic)
        let overviewWords = decoded.overview.text.split(whereSeparator: { $0.isWhitespace }).count
        guard overviewWords <= maximumOverviewWords else {
            diagnostic?(.init(code: .overviewTooLong, count: overviewWords, maximum: maximumOverviewWords))
            throw PatientWikiGenerationIssue.overviewTooLong(wordCount: overviewWords, maximum: maximumOverviewWords)
        }
        guard ((partial ? 0 : 2)...maximumPages).contains(decoded.pages.count) else {
            try reject(.init(code: .invalidPageCount, count: decoded.pages.count, maximum: maximumPages),
                       diagnostic: diagnostic)
        }
        var pages: [PatientWikiPageDraft] = []
        var paths = Set<String>()
        for (index, draft) in decoded.pages.enumerated() {
            let markdown = draft.markdown.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n").precomposedStringWithCanonicalMapping
            let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            guard PatientWikiPagePath.isValid(draft.path) else {
                try reject(.init(code: .invalidPagePath, pageIndex: index), diagnostic: diagnostic)
            }
            guard paths.insert(draft.path).inserted else {
                try reject(.init(code: .duplicatePage, pageIndex: index), diagnostic: diagnostic)
            }
            guard !title.isEmpty, title.count <= 200,
                  !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                try reject(.init(code: .invalidPageTitle, pageIndex: index), diagnostic: diagnostic)
            }
            guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                try reject(.init(code: .emptyPage, pageIndex: index), diagnostic: diagnostic)
            }
            guard markdown.count <= maximumPageCharacters else {
                try reject(.init(code: .pageTooLong, pageIndex: index, count: markdown.count,
                                 maximum: maximumPageCharacters), diagnostic: diagnostic)
            }
            guard !markdown.unicodeScalars.contains(where: {
                $0 != "\n" && $0 != "\t" && CharacterSet.controlCharacters.contains($0)
            }) else {
                try reject(.init(code: .pageControlCharacters, pageIndex: index), diagnostic: diagnostic)
            }
            guard draft.sources.count <= 1_000 else {
                try reject(.init(code: .tooManySources, pageIndex: index, count: draft.sources.count, maximum: 1_000),
                           diagnostic: diagnostic)
            }
            pages.append(PatientWikiPageDraft(path: draft.path, title: title, markdown: markdown, sources: draft.sources))
        }
        guard partial || (paths.contains(PatientWikiPagePath.index) && paths.contains(PatientWikiPagePath.summary)) else {
            try reject(.init(code: .missingRequiredPage), diagnostic: diagnostic)
        }
        return Self(overview: decoded.overview, pages: pages, facts: decoded.facts)
    }

    private init(overview: Paragraph, pages: [PatientWikiPageDraft], facts: [PatientWikiFactDraft]) {
        self.overview = overview
        self.pages = pages
        self.facts = facts
    }

    private static func reject(_ diagnostic: PatientWikiGenerationDiagnostic,
                               diagnostic notify: ((PatientWikiGenerationDiagnostic) -> Void)?) throws -> Never {
        notify?(diagnostic)
        throw OpenAITextIssue.invalidResponse
    }

    private static func validate(_ paragraph: Paragraph, sourceCount: Int,
                                 diagnostic notify: ((PatientWikiGenerationDiagnostic) -> Void)?) throws {
        let allowed = Set((1...sourceCount).map { "F\($0)" })
        guard !paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            try reject(.init(code: .emptyParagraph), diagnostic: notify)
        }
        guard paragraph.text.count <= 500 else {
            try reject(.init(code: .paragraphTooLong, count: paragraph.text.count, maximum: 500), diagnostic: notify)
        }
        guard !paragraph.text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            try reject(.init(code: .paragraphControlCharacters), diagnostic: notify)
        }
        guard !paragraph.text.contains("["), !paragraph.text.contains("]") else {
            try reject(.init(code: .paragraphMarkup), diagnostic: notify)
        }
        guard !paragraph.sources.isEmpty else {
            try reject(.init(code: .emptySources), diagnostic: notify)
        }
        guard paragraph.sources.count <= 1_000 else {
            try reject(.init(code: .tooManySources, count: paragraph.sources.count, maximum: 1_000), diagnostic: notify)
        }
        var seen = Set<String>()
        for (sourceIndex, source) in paragraph.sources.enumerated() {
            guard seen.insert(source).inserted else {
                try reject(.init(code: .duplicateSource, sourceIndex: sourceIndex), diagnostic: notify)
            }
            guard allowed.contains(source) else {
                try reject(.init(code: .unknownSource, sourceIndex: sourceIndex), diagnostic: notify)
            }
        }
    }

    var overviewText: String { overview.text }

    /// summary.md keeps the layout every reader already parses: the overview under
    /// "# Resumo breve", then the narrative page written by the model.
    func summaryMarkdown(narrative: String) -> String {
        "# Resumo breve\n\n" + overview.text + " " + overview.sources.map { "[\($0)]" }.joined(separator: " ")
            + "\n\n" + narrative
    }

    /// Resolves every [F#] to the source id and file hash, runs the checks and prepares the
    /// publication. `state` adds the source checks; a generation that just read its sources
    /// passes them, and the results go to log.md either way.
    func publication(context: PatientWikiContext, sent: [PatientWikiCitation], proposals: [PatientWikiFact],
                     omittedFactCount: Int, model: String, generatedAt: String,
                     state: PatientWikiSourceState? = nil) -> PatientWikiPublication {
        var findings: [PatientWikiLintFinding] = []
        var resolved: [PatientWikiPage] = []
        for draft in pages {
            let input = draft.path == PatientWikiPagePath.summary
                ? PatientWikiPageDraft(path: draft.path, title: draft.title,
                    markdown: summaryMarkdown(narrative: draft.markdown), sources: draft.sources + overview.sources)
                : draft
            let (page, invalid) = PatientWikiCitationResolver.resolve(input, sent: sent)
            resolved.append(page)
            findings += invalid
        }
        let summary = resolved.first { $0.path == PatientWikiPagePath.summary }!
        let others = resolved.filter { $0.path != PatientWikiPagePath.summary }
            .sorted { ($0.path == PatientWikiPagePath.index ? 0 : 1, $0.path) < ($1.path == PatientWikiPagePath.index ? 0 : 1, $1.path) }
        findings = PatientWikiLint.sorted(findings + PatientWikiLint.run([summary] + others, state: state))
        var log = PatientWikiLogEntry(generatedAt: generatedAt, model: model, promptVersion: Self.prompt.id,
            sourceFingerprint: context.fingerprint, evidenceFingerprint: context.evidenceFingerprint, sent: sent,
            pages: [PatientWikiPagePath.summary] + others.map(\.path), findings: findings)
        // The next ingest compares it with the corrections then in force.
        log.correctionsDigest = PatientAIContext.digest(Data(context.corrections.utf8))
        return PatientWikiPublication(
            summary: PatientWikiSummaryInput(markdown: summary.markdown, sourceFingerprint: context.fingerprint,
                model: model, generatedAt: generatedAt,
                sources: context.entries.map {
                    PatientWikiSource(id: $0.id, path: $0.source, sha256: PatientAIContext.digest(Data($0.text.utf8)))
                },
                overview: overviewText, exclusions: context.exclusions, proposals: proposals,
                promptVersion: Self.prompt.id, omittedFactCount: omittedFactCount,
                evidenceFingerprint: context.evidenceFingerprint, citations: summary.citations),
            pages: others, log: log)
    }
}

extension PatientWikiContext {
    /// One citation per source sent, F1 to Fn, with the SHA-256 of each file as it is now.
    func sentCitations(store: PatientWikiStore = PatientWikiStore()) throws -> [PatientWikiCitation] {
        try entries.enumerated().map { index, entry in
            guard let digest = store.sourceFileDigest(for: patient, path: entry.source) else {
                throw PatientAIIssue.changed
            }
            return PatientWikiCitation(label: "F\(index + 1)", id: entry.id, path: entry.source, sha256: digest)
        }
    }
}

/// In-process invalidation after a committed clinical or wiki write. No draft notifications.
enum PatientClinicalChange {
    static let notification = Notification.Name("OpenPEP.patientClinicalChange")

    enum Kind: String { case sources, reviews }

    /// `sourceWrite` marks the record flows that add a wiki source or correction: final note,
    /// addendum, complementary note and imported document. Only these start a background update;
    /// the wiki's own writes and registration edits never do.
    static func post(for patient: PatientSummary, kind: Kind = .sources, sourceWrite: Bool = false) {
        var info: [String: Any] = ["kind": kind.rawValue]
        if sourceWrite { info["sourceWrite"] = true }
        NotificationCenter.default.post(name: notification, object: patient.url.standardizedFileURL, userInfo: info)
    }

    static func isReview(_ notification: Notification) -> Bool {
        notification.userInfo?["kind"] as? String == Kind.reviews.rawValue
    }

    static func isSourceWrite(_ notification: Notification) -> Bool {
        notification.userInfo?["sourceWrite"] as? Bool == true
    }

    static func matches(_ notification: Notification, patientURL: URL) -> Bool {
        (notification.object as? URL)?.standardizedFileURL == patientURL.standardizedFileURL
    }
}
