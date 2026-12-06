// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OSLog

/// What a request to update the wiki asks for.
enum PatientWikiUpdateMode: Sendable, Equatable {
    /// Opened screen or saved record: nothing is sent when the wiki already matches the sources.
    case automatic
    /// "Atualizar": the new sources when possible, a full generation when nothing changed.
    case update
    /// "Reconstruir": every page again from every source.
    case rebuild

    /// Two requests for one patient become one run that satisfies both.
    func merged(with other: Self) -> Self {
        if self == .rebuild || other == .rebuild { return .rebuild }
        if self == .update || other == .update { return .update }
        return .automatic
    }
}

struct PatientWikiUpdateOutcome: Sendable {
    /// nil when nothing was sent because the wiki already matched the sources.
    let kind: PatientWikiLogEntry.Kind?
    let message: String?
    var wikiUsage: OpenAITextUsage? = nil
    var codingUsage: SNOMEDDecisionCoder.Usage? = nil
    var sentSourceCount = 0
    var inputCharacters = 0
}

/// A failed update with the text shown to the professional; `conflict` marks a refusal caused by a
/// concurrent change, which a pending request retries instead of reporting.
struct PatientWikiUpdateFailure: Error, LocalizedError, Sendable {
    let message: String
    let conflict: Bool
    var errorDescription: String? { message }
}

/// One wiki generation, from reading the sources to the atomic publication. It belongs to no
/// screen: the app-level jobs run it, the screen only shows their state.
struct PatientWikiUpdater: Sendable {
    typealias TextRequester = PatientWikiView.TextRequester
    typealias Coder = @MainActor @Sendable ([SNOMEDDecisionCoder.Item]) async throws -> SNOMEDDecisionCoder.Outcome

    let requester: TextRequester
    /// nil leaves every label the exact matcher cannot code as text.
    let coder: Coder?
    var now: @Sendable () -> Date = { Date() }

    static let configuredRequester: TextRequester = { input, instructions, format in
        try await AITextSettings.configuredRequest(input: input, instructions: instructions, responseFormat: format)
    }

    static let configuredCoder: Coder = { items in
        guard AITextSettings.decisionProvider() != nil else { return .init() }
        return try await AITextSettings.configuredSNOMEDCodingsWithUsage(items)
    }

    private static let logger = Logger(subsystem: "org.openpep.OpenPEP", category: "PatientWiki")

    /// The wiki and the sources as they are now, read together.
    struct State: Sendable {
        let snapshot: PatientWikiSnapshot
        let context: PatientWikiContext
        /// log.md bytes, for the ingest counter; nil when there is none.
        let log: Data?
    }

    static func read(_ history: PatientHistoryContext, store: PatientWikiStore = PatientWikiStore()) throws -> State {
        let granted = history.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { history.authorizationURL.stopAccessingSecurityScopedResource() } }
        let vault = try VaultReader().open(history.vaultURL)
        guard let patient = vault.patients.first(where: { $0.patientID == history.patientID }) else {
            throw PatientAIIssue.patientUnavailable
        }
        let snapshot = try store.load(for: patient)
        let context = try PatientWikiContext.load(context: history, corrections: snapshot.corrections?.markdown ?? "")
        let logURL = try store.validatedWikiDirectory(for: patient).appending(path: PatientWikiPagePath.log)
        let log = FileManager.default.fileExists(atPath: logURL.path) ? try? Data(contentsOf: logURL) : nil
        return State(snapshot: snapshot, context: context, log: log)
    }

    @MainActor
    func run(_ history: PatientHistoryContext, mode: PatientWikiUpdateMode) async throws -> PatientWikiUpdateOutcome {
        let attempt = Attempt()
        do {
            return try await perform(history, mode: mode, attempt: attempt)
        } catch is CancellationError {
            attempt.log("cancel", diagnostic: "cancelled")
            throw CancellationError()
        } catch let failure as PatientWikiUpdateFailure {
            throw failure
        } catch {
            let diagnostic = attempt.generationDiagnostic.map { "wiki.\($0.code.rawValue)" }
                ?? attempt.factDiagnostic.map { "fact.\($0.code.rawValue)" } ?? Self.safeErrorCode(error)
            attempt.log("failed", diagnostic: diagnostic)
            throw PatientWikiUpdateFailure(
                message: attempt.generationDiagnostic?.message ?? attempt.factDiagnostic?.message ?? error.localizedDescription,
                conflict: Self.isConflict(error))
        }
    }

    @MainActor
    private func perform(_ history: PatientHistoryContext, mode: PatientWikiUpdateMode,
                         attempt: Attempt) async throws -> PatientWikiUpdateOutcome {
        let (state, decision) = try await Task.detached {
            let state = try Self.read(history)
            let granted = history.authorizationURL.startAccessingSecurityScopedResource()
            defer { if granted { history.authorizationURL.stopAccessingSecurityScopedResource() } }
            let files = state.snapshot.pages.map {
                PatientWikiSourceState.current(for: state.context.patient, pages: $0, generationSourceIDs: [])
            }
            return (state, PatientWikiIngest.decide(snapshot: state.snapshot, context: state.context, log: state.log,
                                                    mode: mode, fileState: files))
        }.value
        let captured = state.context
        guard captured.writingAllowed, !captured.patient.isArchived else { throw PatientAIIssue.changed }
        guard !captured.entries.isEmpty else { throw PatientAIIssue.noSources }
        if let issue = state.snapshot.summaryIssue ?? state.snapshot.correctionsIssue {
            throw PatientWikiUpdateFailure(message: "O resumo atual não pôde ser lido e não foi substituído. " + issue,
                                           conflict: false)
        }
        switch decision {
        case .upToDate: return PatientWikiUpdateOutcome(kind: nil, message: nil)
        case let .rebuild(reason): return try await rebuild(history, state: state, reason: reason, attempt: attempt)
        case let .ingest(plan): return try await ingest(history, state: state, plan: plan, attempt: attempt)
        }
    }

    @MainActor
    private func ingest(_ history: PatientHistoryContext, state: State, plan: PatientWikiIngest.Plan,
                        attempt: Attempt) async throws -> PatientWikiUpdateOutcome {
        let captured = state.context
        let expectedSummary = state.snapshot.summary?.persistedData
        let expectedCorrections = state.snapshot.corrections?.persistedData
        let correctionText = state.snapshot.corrections?.markdown ?? ""
        attempt.sourceCount = plan.sources.count - plan.previousCount
        attempt.inputBytes = plan.input.utf8.count
        attempt.log("ingestStart")
        try Task.checkCancellation()
        let result = try await requester(plan.input, AIPromptCatalog.patientWikiIngest.instructions, .patientWikiIngest)
        attempt.responseBytes = result.text.utf8.count
        attempt.log("providerReceived")
        let generation: PatientWikiGeneration
        do {
            generation = try PatientWikiGeneration.decode(result.text, sourceCount: plan.sources.count, partial: true,
                                                          diagnostic: { attempt.generationDiagnostic = $0 })
            attempt.log("decode")
        } catch {
            attempt.log("decode", diagnostic: attempt.generationDiagnostic.map { "wiki.\($0.code.rawValue)" }
                ?? Self.safeErrorCode(error))
            throw error
        }
        // Facts must come from the new sources; one citing an earlier label is left out.
        let newLabels = plan.newLabels
        let drafts = generation.facts.filter { newLabels.contains($0.source) }
        let (codings, codingUsage) = try await code(drafts, known: plan.summary.proposals, attempt: attempt)
        let current = try await Task.detached {
            try PatientWikiContext.load(context: history, corrections: correctionText)
        }.value
        try Task.checkCancellation()
        guard current.writingAllowed, current.fingerprint == captured.fingerprint else { throw PatientAIIssue.changed }
        let granted = history.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { history.authorizationURL.stopAccessingSecurityScopedResource() } }
        let binding = try bind(drafts, to: plan.labelled(captured), codings: codings, attempt: attempt)
        let sent = try Self.citations(plan.sources, patient: current.patient)
        var publication = try PatientWikiIngest.publication(generation, plan: plan, context: captured, sent: sent,
            newFacts: binding.facts, omittedFactCount: binding.omittedCount + generation.facts.count - drafts.count,
            model: result.model, generatedAt: ISO8601DateFormatter().string(from: now()),
            state: PatientWikiSourceState.current(for: current.patient, paths: Set(sent.map(\.path)),
                generationSourceIDs: Set(sent.map(\.id))))
        publication.log.wikiUsage = result.usage
        publication.log.codingUsage = codingUsage
        _ = try PatientWikiStore().publishWiki(for: current.patient, publication: publication,
            expectedSummaryData: expectedSummary, expectedCorrectionsData: expectedCorrections,
            validateSources: {
                let latest = try PatientWikiContext.load(context: history, corrections: correctionText)
                guard latest.writingAllowed, latest.fingerprint == captured.fingerprint,
                      try Self.citations(plan.sources, patient: latest.patient) == sent else {
                    throw PatientAIIssue.changed
                }
                try Task.checkCancellation()
            })
        attempt.log("published")
        return PatientWikiUpdateOutcome(kind: .ingest,
            message: Self.message(proposals: publication.summary.proposals.count, omitted: binding.omittedCount,
                                  lint: publication.log.findings.count),
            wikiUsage: result.usage, codingUsage: codingUsage, sentSourceCount: plan.sources.count - plan.previousCount,
            inputCharacters: plan.input.count)
    }

    /// One citation per source, in label order, with the SHA-256 of each file as it is now.
    static func citations(_ sources: [PatientWikiSource], patient: PatientSummary,
                          store: PatientWikiStore = PatientWikiStore()) throws -> [PatientWikiCitation] {
        try sources.enumerated().map { index, source in
            guard let digest = store.sourceFileDigest(for: patient, path: source.path) else { throw PatientAIIssue.changed }
            return PatientWikiCitation(label: "F\(index + 1)", id: source.id, path: source.path, sha256: digest)
        }
    }

    @MainActor
    private func rebuild(_ history: PatientHistoryContext, state: State, reason: String?,
                         attempt: Attempt) async throws -> PatientWikiUpdateOutcome {
        let captured = state.context
        let expectedSummary = state.snapshot.summary?.persistedData
        let expectedCorrections = state.snapshot.corrections?.persistedData
        let correctionText = state.snapshot.corrections?.markdown ?? ""
        attempt.sourceCount = captured.entries.count
        attempt.inputBytes = captured.input.utf8.count
        attempt.log("start")
        try Task.checkCancellation()
        let result = try await requester(captured.input, PatientWikiGeneration.instructions, .patientWiki)
        attempt.responseBytes = result.text.utf8.count
        attempt.log("providerReceived")
        let generation: PatientWikiGeneration
        do {
            generation = try PatientWikiGeneration.decode(result.text, sourceCount: captured.entries.count,
                                                          diagnostic: { attempt.generationDiagnostic = $0 })
            attempt.log("decode")
        } catch {
            attempt.log("decode", diagnostic: attempt.generationDiagnostic.map { "wiki.\($0.code.rawValue)" }
                ?? Self.safeErrorCode(error))
            throw error
        }
        let previous = state.snapshot.summary?.proposals ?? []
        let (codings, codingUsage) = try await code(generation.facts, known: previous, attempt: attempt)
        let current = try await Task.detached {
            try PatientWikiContext.load(context: history, corrections: correctionText)
        }.value
        try Task.checkCancellation()
        guard current.writingAllowed, current.fingerprint == captured.fingerprint else { throw PatientAIIssue.changed }
        let granted = history.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { history.authorizationURL.stopAccessingSecurityScopedResource() } }
        let binding = try bind(generation.facts, to: captured, codings: codings, attempt: attempt)
        // Citations point to the file hash of each source sent, checked again at publication.
        let sent = try current.sentCitations()
        var publication = generation.publication(context: captured, sent: sent, proposals: binding.facts,
            omittedFactCount: binding.omittedCount, model: result.model,
            generatedAt: ISO8601DateFormatter().string(from: now()),
            state: PatientWikiSourceState.current(for: current.patient, paths: Set(sent.map(\.path)),
                generationSourceIDs: Set(sent.map(\.id))))
        publication.log.kind = .rebuild
        publication.log.reason = reason
        publication.log.wikiUsage = result.usage
        publication.log.codingUsage = codingUsage
        _ = try PatientWikiStore().publishWiki(for: current.patient, publication: publication,
            expectedSummaryData: expectedSummary, expectedCorrectionsData: expectedCorrections,
            validateSources: {
                let latest = try PatientWikiContext.load(context: history, corrections: correctionText)
                guard latest.writingAllowed, latest.fingerprint == captured.fingerprint,
                      try latest.sentCitations() == sent else { throw PatientAIIssue.changed }
                try Task.checkCancellation()
            })
        attempt.log("published")
        return PatientWikiUpdateOutcome(kind: .rebuild,
            message: Self.message(proposals: binding.facts.count, omitted: binding.omittedCount,
                                  lint: publication.log.findings.count),
            wikiUsage: result.usage, codingUsage: codingUsage, sentSourceCount: sent.count,
            inputCharacters: captured.input.count)
    }

    /// Labels the exact matcher cannot code go to the decision model, except those an earlier
    /// generation already coded for the same kind. A failure leaves them textual and never blocks
    /// the wiki.
    @MainActor
    func code(_ drafts: [PatientWikiFactDraft], known: [PatientWikiFact],
              attempt: Attempt) async throws -> ([String: PatientIPSCoding], SNOMEDDecisionCoder.Usage?) {
        var codings = Self.reusableCodings(for: drafts, from: known)
        let uncoded = drafts.filter {
            $0.ips != nil && codings[$0.label] == nil
                && PatientIPSTerminology.bundled?.match(label: $0.label, kind: $0.kind) == nil
        }.map { SNOMEDDecisionCoder.Item(label: $0.label, kind: $0.kind) }
        guard !uncoded.isEmpty, let coder else { return (codings, nil) }
        do {
            let outcome = try await coder(uncoded)
            codings.merge(outcome.codings) { existing, _ in existing }
            attempt.log("coding", diagnostic: "coded.\(outcome.codings.count).of.\(uncoded.count)")
            return (codings, outcome.usage)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            attempt.log("coding", diagnostic: "skipped." + Self.safeErrorCode(error))
            return (codings, nil)
        }
    }

    /// Decision codings already on earlier facts, by label, for drafts of the same label and kind.
    static func reusableCodings(for drafts: [PatientWikiFactDraft], from known: [PatientWikiFact])
        -> [String: PatientIPSCoding] {
        var byLabel: [String: PatientIPSCoding] = [:]
        for draft in drafts where draft.ips != nil && byLabel[draft.label] == nil {
            guard let coding = known.first(where: {
                $0.draft.label == draft.label && $0.draft.kind == draft.kind
                    && $0.terminology?.mapping.hasPrefix("decision/") == true
            })?.terminology else { continue }
            byLabel[draft.label] = coding
        }
        return byLabel
    }

    @MainActor
    func bind(_ facts: [PatientWikiFactDraft], to context: PatientWikiContext,
              codings: [String: PatientIPSCoding], attempt: Attempt) throws -> PatientWikiFactBindingResult {
        do {
            let binding = try PatientWikiFact.bindPartially(facts, to: context, codings: codings,
                                                            diagnostic: { attempt.factDiagnostic = $0 })
            attempt.log("bind", diagnostic: binding.omittedCount == 0
                ? "none" : "facts_omitted.\(attempt.factDiagnostic?.code.rawValue ?? "unknown")")
            // An omitted fact is a successful partial result. A later global error uses its own reason.
            attempt.factDiagnostic = nil
            return binding
        } catch {
            attempt.log("bind", diagnostic: attempt.factDiagnostic.map { "fact.\($0.code.rawValue)" }
                ?? Self.safeErrorCode(error))
            throw error
        }
    }

    static func message(proposals: Int, omitted: Int, lint: Int) -> String {
        var text: String
        if proposals == 0 && omitted > 0 {
            text = "A IA respondeu, mas nenhum item passou pela validação das fontes. Dados não incluídos no IPS: \(omitted). A narrativa foi salva; o IPS ainda precisa de revisão."
        } else if proposals == 0 {
            text = "A narrativa foi atualizada, mas a IA não retornou itens para os cards do IPS. Confira as fontes antes de concluir a revisão."
        } else {
            // Success says nothing: the boxes show the result; omitted data is an icon beside the date.
            text = ""
        }
        if lint > 0 { text += (text.isEmpty ? "" : " ") + "A conferência do resumo encontrou \(lint) \(lint == 1 ? "aviso" : "avisos")." }
        return text
    }

    static func isConflict(_ error: Error) -> Bool {
        if case PatientAIIssue.changed? = error as? PatientAIIssue { return true }
        if let failure = error as? PatientWikiUpdateFailure { return failure.conflict }
        return (error as? VaultValidationIssue)?.rule == "wiki.revision_conflict"
    }

    /// Phases of one attempt in the system log: counts, sizes and codes, never clinical text.
    @MainActor
    final class Attempt {
        let id = UUID().uuidString.lowercased()
        let started = DispatchTime.now().uptimeNanoseconds
        var sourceCount = 0
        var inputBytes = 0
        var responseBytes = 0
        var generationDiagnostic: PatientWikiGenerationDiagnostic?
        var factDiagnostic: PatientWikiFactBindingDiagnostic?

        func log(_ phase: String, diagnostic: String = "none") {
            let elapsed = Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            let fields = "attempt=\(id) phase=\(phase) elapsedMs=\(elapsed) "
                + "sourceCount=\(sourceCount) inputBytes=\(inputBytes) responseBytes=\(responseBytes) "
                + "diagnostic=\(diagnostic)"
            if phase == "failed" {
                PatientWikiUpdater.logger.error("\(fields, privacy: .public)")
            } else {
                PatientWikiUpdater.logger.notice("\(fields, privacy: .public)")
            }
        }
    }

    static func safeErrorCode(_ error: Error) -> String {
        switch error {
        case let issue as OpenAITextIssue:
            switch issue {
            case .emptyInput: "empty_input"
            case .inputTooLong: "input_too_long"
            case .invalidInstructions: "invalid_instructions"
            case .invalidModel: "invalid_model"
            case .invalidAPIKey: "invalid_api_key"
            case .credentialsRejected: "credentials_rejected"
            case .usageLimitReached: "usage_limit"
            case .requestRejected: "request_rejected"
            case .networkUnavailable: "network_unavailable"
            case .responseTooLarge: "response_too_large"
            case .invalidResponse: "invalid_response"
            case .incompleteResponse: "incomplete_response"
            case .refusedResponse: "refused_response"
            case .emptyResponse: "empty_response"
            }
        case let issue as AITextSettingsIssue:
            switch issue {
            case .disabled: "text_disabled"
            case .summaryDisabled: "summary_disabled"
            case .transcriptionDisabled: "transcription_disabled"
            case .missingKey: "missing_key"
            case .changed: "settings_changed"
            case .decisionDisabled: "decision_disabled"
            case .missingJevKey: "missing_jev_key"
            }
        case let issue as DecisionIssue:
            "decision." + String(describing: issue)
        case let issue as PatientAIIssue:
            switch issue {
            case .patientUnavailable: "patient_unavailable"
            case .tooLong: "input_too_long"
            case .changed: "context_changed"
            case .noSources: "no_sources"
            }
        case let issue as PatientWikiGenerationIssue:
            switch issue {
            case .overviewTooLong: "overview_too_long"
            }
        case is IntegrationCredentialIssue: "credential_store"
        case is CancellationError: "cancelled"
        case let issue as VaultValidationIssue:
            switch issue.rule {
            case "wiki.revision_conflict": "revision_conflict"
            case "wiki.rollback_failed": "rollback_failed"
            default: "vault_validation"
            }
        default: "unknown_error"
        }
    }
}
