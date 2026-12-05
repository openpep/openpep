// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Combine
import OSLog
import SwiftUI

struct PatientWikiView: View {
    typealias TextRequester = @MainActor @Sendable (
        _ input: String,
        _ instructions: String,
        _ responseFormat: OpenAITextResponseFormat?
    ) async throws -> OpenAITextResult

    let patient: PatientSummary
    let context: PatientHistoryContext
    let canWrite: Bool
    var automaticallyUpdates = true
    var isEmbedded = false
    var textRequester: TextRequester? = nil
    @AppStorage(AITextSettings.enabledKey) private var allowsText = false
    @AppStorage(AITextSettings.autoWikiKey) private var autoWiki = false
    @State private var saved: PatientWikiSnapshot?
    @State private var sources: PatientWikiContext?
    @State private var corrections = ""
    @State private var issue: String?
    @State private var task: Task<Void, Never>?
    @State private var loading = false
    @State private var refreshID = UUID()
    @State private var invalidated = false
    @State private var verifiedFingerprint: String?
    @State private var sourcePreview: PatientHistoryEntry?
    @State private var noteDraft: ComplementaryNoteDraft?
    @State private var savingNote = false
    @State private var noteIssue: String?
    @Environment(\.authenticateDeviceOwner) private var authenticate
    @State private var showingCoverage = false
    @State private var lint: [PatientWikiLintFinding]?
    @State private var editingIPS = false

    private static let wikiLogger = Logger(subsystem: "org.openpep.OpenPEP", category: "PatientWiki")

    init(
        patient: PatientSummary,
        context: PatientHistoryContext,
        canWrite: Bool,
        automaticallyUpdates: Bool = true,
        isEmbedded: Bool = false,
        textRequester: TextRequester? = nil
    ) {
        self.isEmbedded = isEmbedded
        self.patient = patient
        self.context = context
        self.canWrite = canWrite
        self.automaticallyUpdates = automaticallyUpdates
        self.textRequester = textRequester
    }

    private var stale: Bool { saved?.summary?.sourceFingerprint != sources?.fingerprint }
    private var needsGeneration: Bool {
        Self.needsGeneration(
            summarySourceFingerprint: saved?.summary?.sourceFingerprint,
            summaryPromptVersion: saved?.summary?.promptVersion,
            sourceFingerprint: sources?.fingerprint,
            currentPromptVersion: PatientWikiGeneration.prompt.id
        )
    }

    var body: some View {
        // On the patient page the section button already names the IPS: no second frame or title.
        if isEmbedded { content } else {
            GroupBox("Resumo Internacional do Paciente") { content.padding(10) }
        }
    }

    private var content: some View {
            VStack(alignment: .leading, spacing: 12) {
                if isEmbedded { compactGenerationControls } else { generationControls }
                if let issue { Text(issue).foregroundStyle(.secondary).textSelection(.enabled) }
                if let error = saved?.summaryIssue { Text(error).foregroundStyle(.secondary) }
                if let error = saved?.correctionsIssue { Text(error).foregroundStyle(.secondary) }
                if let summary = saved?.summary {
                    if !isEmbedded {
                        Label("Última atualização · \(Self.displayDate(summary.generatedAt)) · IA", systemImage: "sparkles")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if invalidated || sources == nil {
                        Text("Atualização pendente: o resumo anterior ainda não foi conferido com as fontes.").font(.callout)
                    } else if stale {
                        Text(newSourceCount > 0
                            ? "Resumo desatualizado · \(newSourceCount) novas fontes. Atualize para conferir as fontes atuais."
                            : "Resumo desatualizado · fontes ou correções alteradas. Atualize o resumo.").font(.callout)
                    } else if needsGeneration {
                        Text("O resumo aguarda atualização para as instruções atuais.").font(.callout)
                    }

                } else {
                    Text("Problemas, medicamentos, procedimentos, alergias, exames, imunizações e estilo de vida aparecerão aqui para sua revisão.")
                        .foregroundStyle(.secondary)
                }
                if let summary = saved?.summary, let sources {
                    PatientWikiReviewView(summary: summary, sourceContext: sources,
                        historyContext: context, canWrite: canWrite && !invalidated && sources.writingAllowed
                            && !sources.patient.isArchived && task == nil,
                        onEditingChange: { editingIPS = $0 })
                }
                if let summary = saved?.summary {
                    if let pages = saved?.pages {
                        DisclosureGroup("Wiki e fontes") {
                            PatientWikiPagesView(pages: pages, sourceEntries: sourceEntries(for: summary),
                                findings: lint, onOpenSource: { sourcePreview = $0 })
                        }
                    } else {
                        if let pagesIssue = saved?.pagesIssue { Text(pagesIssue).foregroundStyle(.secondary) }
                        DisclosureGroup("Narrativa e fontes") {
                            PatientWikiSummaryView(summary: summary, sourceEntries: sourceEntries(for: summary),
                                onOpenSource: { sourcePreview = $0 })
                        }
                    }
                }
                if saved?.summary?.exclusions != nil {
                    Button(showingCoverage ? "Ocultar cobertura das fontes" : "Conferir cobertura das fontes",
                           systemImage: showingCoverage ? "chevron.up" : "doc.text.magnifyingglass") { showingCoverage.toggle() }
                        .accessibilityValue(showingCoverage ? "Expandido" : "Recolhido")
                    if showingCoverage {
                        if let exclusions = saved?.summary?.exclusions {
                            Text(exclusions.description).font(.caption).foregroundStyle(.secondary)
                        }
                        if stale, let sources {
                            Text("Fontes atuais. " + sources.exclusions.description).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                DisclosureGroup("Notas complementares do médico") { complementaryNotesSection }
            }
            .task(id: patient.url.path + refreshID.uuidString) {
            do {
                try await Task.sleep(for: .milliseconds(250))
                try Task.checkCancellation()
                await load()
            } catch { }
        }
        .onReceive(NotificationCenter.default.publisher(for: PatientClinicalChange.notification).receive(on: RunLoop.main)) { change in
            guard PatientClinicalChange.matches(change, patientURL: patient.url),
                  !PatientClinicalChange.isReview(change) else { return }
            invalidate()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Recheck external changes without disabling an unchanged editor.
            refreshID = UUID()
        }
        .onChange(of: task == nil) { _, idle in
            if idle && invalidated { refreshID = UUID() }
        }
        .onDisappear { task?.cancel() }
        .sheet(item: $noteDraft) { draft in
            ComplementaryNoteEditor(draft: draft, saving: savingNote, issue: noteIssue,
                onCancel: { noteDraft = nil }, onSave: recordNote)
        }
        .sheet(item: $sourcePreview) { entry in
            VStack(alignment: .leading, spacing: 14) {
                Text(entry.title + " · " + entry.displayDate).font(.headline)
                ScrollView { ClinicalFormattedText(text: entry.text) }
                Button("Fechar") { sourcePreview = nil }.keyboardShortcut(.cancelAction)
            }.padding(24).frame(minWidth: 600, minHeight: 450)
        }
    }

    private var newSourceCount: Int {
        let previous = Set(saved?.summary?.sources.map { $0.id + "|" + $0.path } ?? [])
        return sources?.entries.filter { !previous.contains($0.id + "|" + $0.source) }.count ?? 0
    }

    static func displayDate(_ timestamp: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp) else { return timestamp }
        return date.formatted(.dateTime.day().month().year().hour().minute().locale(Locale(identifier: "pt_BR")))
    }

    private var canGenerateIPS: Bool {
        canWrite && !invalidated && sources?.writingAllowed == true && sources?.patient.isArchived == false && allowsText
            && task == nil && !loading && sources?.entries.isEmpty == false
            && saved?.summaryIssue == nil && saved?.correctionsIssue == nil
    }

    /// One line on the patient page: when the IPS was written, and the button to rewrite it.
    private var compactGenerationControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                if let summary = saved?.summary {
                    Label("IPS por IA · \(Self.displayDate(summary.generatedAt))", systemImage: "sparkles")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if task != nil {
                    ProgressView("Gerando IPS…").controlSize(.small)
                    Button("Cancelar") { task?.cancel() }
                } else if loading {
                    ProgressView("Conferindo fontes locais…").controlSize(.small)
                }
                if invalidated && !loading && task == nil { Button("Verificar fontes", action: retryLoad) }
                Button(saved?.summary == nil ? "Gerar IPS" : "Atualizar IPS", systemImage: "arrow.clockwise", action: generate)
                    .disabled(!canGenerateIPS)
            }
            if !allowsText { Text("Ative a IA de texto em Configurações para gerar.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var generationControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(saved?.summary == nil ? "Gerar IPS" : "Atualizar IPS", systemImage: "arrow.clockwise", action: generate)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canGenerateIPS)
                if task != nil { ProgressView("Gerando IPS…").controlSize(.small) }
                else if loading { ProgressView("Conferindo fontes locais…").controlSize(.small) }
                if task != nil { Button("Cancelar") { task?.cancel() } }
                if invalidated && !loading && task == nil { Button("Verificar fontes", action: retryLoad) }
            }
            if !allowsText { Text("Ative a IA de texto em Configurações para gerar.").font(.caption).foregroundStyle(.secondary) }
            else if !autoWiki && (invalidated || needsGeneration) {
                Text("Atualização automática desativada. Atualize pelo botão acima.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var canWriteNotes: Bool {
        canWrite && !savingNote && task == nil && sources?.writingAllowed == true && sources?.patient.isArchived == false
    }

    @ViewBuilder private var complementaryNotesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Corrija a wiki e o IPS por nota complementar: ela fica no prontuário, prevalece sobre a IA e é seguida em toda reconstrução.")
                .font(.caption).foregroundStyle(.secondary)
            if !corrections.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Correções antigas, ainda usadas pela IA").font(.callout.weight(.semibold))
                    Text(corrections).font(.callout).textSelection(.enabled)
                    Button("Converter em nota complementar…") {
                        noteIssue = nil
                        noteDraft = ComplementaryNoteDraft(title: "Converter correções antigas", kind: .correcao,
                                                           body: corrections, isFixed: true)
                    }.disabled(!canWriteNotes || saved?.correctionsIssue != nil)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }
            Button("Registrar nota complementar…", systemImage: "square.and.pencil") {
                noteIssue = nil
                noteDraft = ComplementaryNoteDraft(title: "Registrar nota complementar", kind: .correcao, body: "")
            }.disabled(!canWriteNotes)
            ComplementaryNoteList(notes: sources?.patient.complementaryNotes ?? [], canWrite: canWriteNotes) { note in
                noteIssue = nil
                noteDraft = ComplementaryNoteDraft(title: "Substituir nota complementar", kind: note.metadata.kind,
                                                   body: note.body, supersedes: note.metadata.complementaryID)
            }
        }
    }

    /// Authenticates, writes one note and, for a conversion, clears the old corrections file
    /// only if it still holds exactly the converted text.
    private func recordNote(_ draft: ComplementaryNoteDraft) {
        guard canWriteNotes else { return }
        let legacyData = draft.isFixed ? saved?.corrections?.persistedData : nil
        if draft.isFixed, draft.body != corrections || legacyData == nil { return }
        savingNote = true
        noteIssue = nil
        let context = context, patient = patient
        Task { @MainActor in
            defer { savingNote = false }
            do {
                try await authenticate("Registrar nota complementar no OpenPEP")
                let request = ComplementaryNoteRecorder.Request(kind: draft.kind, refersTo: nil,
                    supersedes: draft.supersedes, body: draft.body)
                try await Task.detached { _ = try ComplementaryNoteRecorder.write([request], context: context) }.value
                noteDraft = nil
                if let legacyData {
                    do {
                        try await Task.detached {
                            let granted = context.authorizationURL.startAccessingSecurityScopedResource()
                            defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
                            _ = try PatientWikiStore().saveCorrections(for: patient, markdown: "", expectedData: legacyData)
                        }.value
                        issue = "Correções antigas convertidas em nota complementar."
                    } catch {
                        issue = "A nota complementar foi registrada, mas as correções antigas mudaram e foram mantidas. "
                            + error.localizedDescription
                    }
                } else {
                    issue = "Nota complementar registrada. A próxima atualização do IPS a seguirá."
                }
                invalidate()
            } catch {
                noteIssue = "A nota não foi registrada. " + error.localizedDescription
            }
        }
    }

    private func invalidate() {
        invalidated = true
        refreshID = UUID()
    }

    private func retryLoad() {
        issue = nil
        refreshID = UUID()
    }

    static func needsGeneration(
        summarySourceFingerprint: String?,
        summaryPromptVersion: String?,
        sourceFingerprint: String?,
        currentPromptVersion: String
    ) -> Bool {
        guard summarySourceFingerprint != nil else { return sourceFingerprint != nil }
        return summarySourceFingerprint != sourceFingerprint || summaryPromptVersion != currentPromptVersion
    }

    private func sourceEntries(for summary: PatientWikiSummary) -> [String: PatientHistoryEntry] {
        guard let sources else { return [:] }
        return Dictionary(uniqueKeysWithValues: summary.sources.enumerated().compactMap { index, source in
            guard let entry = sources.entries.first(where: { $0.id == source.id && $0.source == source.path
                && PatientAIContext.digest(Data($0.text.utf8)) == source.sha256 }) else {
                return nil
            }
            return ("F\(index + 1)", entry)
        })
    }

    @MainActor
    private func load() async {
        guard task == nil else { return }
        let previousFingerprint = verifiedFingerprint
        let updatesAfterChange = invalidated
        loading = sources == nil || invalidated
        defer { loading = false }
        do {
            let patient = patient, context = context
            let (result, current, findings) = try await Task.detached {
                let granted = context.authorizationURL.startAccessingSecurityScopedResource()
                defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
                let saved = try PatientWikiStore().load(for: patient)
                let sources = try PatientWikiContext.load(context: context, corrections: saved.corrections?.markdown ?? "")
                // The checks run again on every load: sources can change after the generation.
                var findings: [PatientWikiLintFinding]?
                if let pages = saved.pages, let summary = saved.summary {
                    findings = PatientWikiLint.run(pages, state: .current(for: sources.patient, pages: pages,
                        generationSourceIDs: Set(summary.sources.map(\.id))))
                }
                return (saved, sources, findings)
            }.value
            try Task.checkCancellation()
            if saved?.summary?.persistedData != result.summary?.persistedData
                || saved?.corrections?.persistedData != result.corrections?.persistedData
                || saved?.summaryIssue != result.summaryIssue || saved?.correctionsIssue != result.correctionsIssue
                || saved?.pages != result.pages || saved?.pagesIssue != result.pagesIssue {
                saved = result
            }
            corrections = result.corrections?.markdown ?? ""
            if lint != findings { lint = findings }
            if sources?.fingerprint != current.fingerprint || sources?.writingAllowed != current.writingAllowed
                || sources?.patient.isArchived != current.patient.isArchived { sources = current }
            verifiedFingerprint = current.fingerprint
            invalidated = false
            if (automaticallyUpdates || (updatesAfterChange && previousFingerprint != nil && previousFingerprint != current.fingerprint)) && allowsText && autoWiki && canWrite && !editingIPS
                && current.writingAllowed && !current.patient.isArchived && needsGeneration
                && result.summaryIssue == nil && result.correctionsIssue == nil && !current.entries.isEmpty {
                generate()
            }
        } catch is CancellationError { }
        catch {
            invalidated = true
            issue = "Não foi possível conferir as fontes. " + error.localizedDescription
        }
    }

    private func generate() {
        guard task == nil, canWrite, allowsText,
              sources?.writingAllowed == true, sources?.patient.isArchived == false else { return }
        let expectedSummary = saved?.summary?.persistedData
        let expectedCorrections = saved?.corrections?.persistedData
        let correctionText = corrections
        let attemptID = UUID().uuidString.lowercased()
        let attemptStarted = DispatchTime.now().uptimeNanoseconds
        issue = nil
        task = Task { @MainActor in
            var generationDiagnostic: PatientWikiGenerationDiagnostic?
            var factDiagnostic: PatientWikiFactBindingDiagnostic?
            var attemptSourceCount = 0
            var attemptInputBytes = 0
            var attemptResponseBytes = 0
            var omittedFactCount = 0
            var lintCount = 0
            defer { task = nil }
            do {
                let context = context
                let captured = try await Task.detached {
                    try PatientWikiContext.load(context: context, corrections: correctionText)
                }.value
                guard !captured.entries.isEmpty else { throw PatientAIIssue.noSources }
                attemptSourceCount = captured.entries.count
                attemptInputBytes = captured.input.utf8.count
                Self.logAttempt(attemptID, phase: "start", started: attemptStarted,
                    sourceCount: attemptSourceCount, inputBytes: attemptInputBytes)
                try Task.checkCancellation()
                let result = try await requestText(input: captured.input,
                    instructions: PatientWikiGeneration.instructions, responseFormat: .patientWiki)
                attemptResponseBytes = result.text.utf8.count
                Self.logAttempt(attemptID, phase: "providerReceived", started: attemptStarted,
                    sourceCount: attemptSourceCount, inputBytes: attemptInputBytes,
                    responseBytes: attemptResponseBytes)
                let generation: PatientWikiGeneration
                do {
                    generation = try PatientWikiGeneration.decode(result.text,
                        sourceCount: captured.entries.count,
                        diagnostic: { generationDiagnostic = $0 })
                    Self.logAttempt(attemptID, phase: "decode", started: attemptStarted,
                        sourceCount: attemptSourceCount, inputBytes: attemptInputBytes,
                        responseBytes: attemptResponseBytes)
                } catch {
                    Self.logAttempt(attemptID, phase: "decode", started: attemptStarted,
                        sourceCount: attemptSourceCount, inputBytes: attemptInputBytes,
                        responseBytes: attemptResponseBytes,
                        diagnostic: generationDiagnostic.map { "wiki.\($0.code.rawValue)" }
                            ?? Self.safeErrorCode(error))
                    throw error
                }
                // Optional: labels the exact matcher cannot code go to the decision model. A failure
                // leaves them textual and never blocks the wiki.
                var codings: [String: PatientIPSCoding] = [:]
                let uncoded = generation.facts.filter {
                    $0.ips != nil && PatientIPSTerminology.bundled?.match(label: $0.label, kind: $0.kind) == nil
                }.map { SNOMEDDecisionCoder.Item(label: $0.label, kind: $0.kind) }
                if !uncoded.isEmpty, AITextSettings.decisionProvider() != nil {
                    do {
                        codings = try await AITextSettings.configuredSNOMEDCodings(uncoded)
                        Self.logAttempt(attemptID, phase: "coding", started: attemptStarted,
                            diagnostic: "coded.\(codings.count).of.\(uncoded.count)")
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        Self.logAttempt(attemptID, phase: "coding", started: attemptStarted,
                            diagnostic: "skipped." + Self.safeErrorCode(error))
                    }
                }
                let current = try await Task.detached {
                    try PatientWikiContext.load(context: context, corrections: correctionText)
                }.value
                try Task.checkCancellation()
                guard current.writingAllowed, current.fingerprint == captured.fingerprint else { throw PatientAIIssue.changed }
                let granted = context.authorizationURL.startAccessingSecurityScopedResource()
                defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
                let proposals: [PatientWikiFact]
                do {
                    let binding = try PatientWikiFact.bindPartially(generation.facts, to: captured,
                        codings: codings, diagnostic: { factDiagnostic = $0 })
                    proposals = binding.facts
                    omittedFactCount = binding.omittedCount
                    Self.logAttempt(attemptID, phase: "bind", started: attemptStarted,
                        sourceCount: attemptSourceCount, inputBytes: attemptInputBytes,
                        responseBytes: attemptResponseBytes,
                        diagnostic: omittedFactCount == 0
                            ? "none"
                            : "facts_omitted.\(factDiagnostic?.code.rawValue ?? "unknown")")
                    // An omitted fact is a successful partial result. A later
                    // global publication error must use its own reason.
                    factDiagnostic = nil
                } catch {
                    Self.logAttempt(attemptID, phase: "bind", started: attemptStarted,
                        sourceCount: attemptSourceCount, inputBytes: attemptInputBytes,
                        responseBytes: attemptResponseBytes,
                        diagnostic: factDiagnostic.map { "fact.\($0.code.rawValue)" }
                            ?? Self.safeErrorCode(error))
                    throw error
                }
                // Citations point to the file hash of each source sent, checked again at publication.
                let sent = try current.sentCitations()
                let publication = generation.publication(context: captured, sent: sent, proposals: proposals,
                    omittedFactCount: omittedFactCount, model: result.model,
                    generatedAt: ISO8601DateFormatter().string(from: Date()),
                    state: PatientWikiSourceState.current(for: current.patient, paths: Set(sent.map(\.path)),
                        generationSourceIDs: Set(sent.map(\.id))))
                lintCount = publication.log.findings.count
                _ = try PatientWikiStore().publishWiki(for: current.patient, publication: publication,
                    expectedSummaryData: expectedSummary, expectedCorrectionsData: expectedCorrections,
                    validateSources: {
                        let latest = try PatientWikiContext.load(context: context, corrections: correctionText)
                        guard latest.writingAllowed, latest.fingerprint == captured.fingerprint,
                              try latest.sentCitations() == sent else { throw PatientAIIssue.changed }
                        try Task.checkCancellation()
                    })
                saved = try PatientWikiStore().load(for: current.patient)
                sources = current
                Self.logAttempt(attemptID, phase: "published", started: attemptStarted,
                    sourceCount: attemptSourceCount, inputBytes: attemptInputBytes,
                    responseBytes: attemptResponseBytes)
                if proposals.isEmpty && omittedFactCount > 0 {
                    issue = "A IA respondeu, mas nenhum item passou pela validação das fontes. Dados não incluídos no IPS: \(omittedFactCount). A narrativa foi salva; o IPS ainda precisa de revisão."
                } else if proposals.isEmpty {
                    issue = "A narrativa foi atualizada, mas a IA não retornou itens para os cards do IPS. Confira as fontes antes de concluir a revisão."
                } else {
                    issue = omittedFactCount > 0
                        ? "IPS atualizado. Dados não incluídos no IPS: \(omittedFactCount). Confira as fontes."
                        : "IPS atualizado."
                }
                if lintCount > 0 {
                    issue = (issue ?? "") + " A conferência da wiki encontrou \(lintCount) \(lintCount == 1 ? "aviso" : "avisos")."
                }
            } catch is CancellationError {
                Self.logAttempt(attemptID, phase: "cancel", started: attemptStarted,
                    sourceCount: attemptSourceCount, inputBytes: attemptInputBytes,
                    responseBytes: attemptResponseBytes, diagnostic: "cancelled")
                issue = "Geração cancelada. O resumo anterior foi mantido."
            }
            catch {
                Self.logAttempt(attemptID, phase: "failed", started: attemptStarted,
                    sourceCount: attemptSourceCount, inputBytes: attemptInputBytes,
                    responseBytes: attemptResponseBytes,
                    diagnostic: generationDiagnostic.map { "wiki.\($0.code.rawValue)" }
                        ?? factDiagnostic.map { "fact.\($0.code.rawValue)" }
                        ?? Self.safeErrorCode(error))
                issue = generationDiagnostic?.message ?? factDiagnostic?.message ?? error.localizedDescription
            }
        }
    }

    private static func logAttempt(_ attemptID: String, phase: String, started: UInt64,
                                   sourceCount: Int = 0, inputBytes: Int = 0,
                                   responseBytes: Int = 0, diagnostic: String = "none") {
        let fields = "attempt=\(attemptID) phase=\(phase) elapsedMs=\(elapsedMilliseconds(since: started)) "
            + "sourceCount=\(sourceCount) inputBytes=\(inputBytes) responseBytes=\(responseBytes) "
            + "diagnostic=\(diagnostic)"
        if phase == "failed" {
            wikiLogger.error("\(fields, privacy: .public)")
        } else {
            wikiLogger.notice("\(fields, privacy: .public)")
        }
    }

    private static func elapsedMilliseconds(since started: UInt64) -> Int {
        Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
    }

    private static func safeErrorCode(_ error: Error) -> String {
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

    @MainActor
    private func requestText(
        input: String,
        instructions: String,
        responseFormat: OpenAITextResponseFormat?
    ) async throws -> OpenAITextResult {
        if let textRequester {
            return try await textRequester(input, instructions, responseFormat)
        }
        return try await AITextSettings.configuredRequest(
            input: input, instructions: instructions, responseFormat: responseFormat)
    }
}
