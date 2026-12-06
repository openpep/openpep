// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Combine
import SwiftUI

/// Which part of the generation a screen shows: on the patient page the full summary and the IPS
/// are separate tabs of the same job; elsewhere one view shows both.
enum PatientWikiPart: Sendable {
    case all
    case summary
    case ips
}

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
    var part: PatientWikiPart = .all
    var textRequester: TextRequester? = nil
    /// The wiki page to open first, as when following a concept page to this patient.
    var initialPage: String? = nil
    var concepts: [VaultConceptLink] = []
    var onOpenConcept: ((String) -> Void)? = nil
    /// The IPS version the patient page shows: nil or 0 is the current IPS, with its editable boxes and the
    /// export icon; another number is an exported version, read only, drawn by the page instead.
    var ipsVersion: Binding<Int?>? = nil
    private var showsIPSBoard: Bool { (ipsVersion?.wrappedValue ?? 0) == 0 }
    @State private var showingWikiExport = false
    @AppStorage(AITextSettings.enabledKey) private var allowsText = false
    @AppStorage(AITextSettings.autoWikiKey) private var autoWiki = false
    @State private var saved: PatientWikiSnapshot?
    @State private var sources: PatientWikiContext?
    @State private var corrections = ""
    @State private var issue: String?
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
    @State private var showsPages = false
    @Environment(\.patientWikiJobs) private var injectedJobs

    private var jobs: PatientWikiJobs { injectedJobs ?? .shared }
    private var job: PatientWikiJobs.Status { jobs.status(for: patient.url) }
    private var busy: Bool { job.phase != .idle }
    private var jobLabel: String { job.phase == .queued ? "Na fila para atualizar…" : "Atualizando resumo e IPS…" }
    private var showsSummary: Bool { part != .ips }
    private var showsIPS: Bool { part != .summary }

    init(
        patient: PatientSummary,
        context: PatientHistoryContext,
        canWrite: Bool,
        automaticallyUpdates: Bool = true,
        isEmbedded: Bool = false,
        part: PatientWikiPart = .all,
        textRequester: TextRequester? = nil,
        initialPage: String? = nil,
        concepts: [VaultConceptLink] = [],
        onOpenConcept: ((String) -> Void)? = nil,
        ipsVersion: Binding<Int?>? = nil
    ) {
        self.ipsVersion = ipsVersion
        self.isEmbedded = isEmbedded
        self.part = part
        self.patient = patient
        self.context = context
        self.canWrite = canWrite
        self.automaticallyUpdates = automaticallyUpdates
        self.textRequester = textRequester
        self.initialPage = initialPage
        self.concepts = concepts
        self.onOpenConcept = onOpenConcept
        _showsPages = State(initialValue: initialPage != nil)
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
                if let message = job.message, !message.isEmpty, message != issue {
                    Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                }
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

                } else if saved == nil && issue == nil {
                    // Still reading the folder: no "not written yet" before knowing.
                    ProgressView().controlSize(.small)
                } else if part == .summary {
                    Text("O resumo completo aparece aqui depois da primeira atualização: um assunto por problema, medicamento, alergia ou procedimento, com as fontes citadas.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Problemas, medicamentos, procedimentos, alergias, exames, imunizações e estilo de vida aparecerão aqui para sua revisão.")
                        .foregroundStyle(.secondary)
                }
                if showsIPS, showsIPSBoard, let summary = saved?.summary, let sources {
                    PatientWikiReviewView(summary: summary, sourceContext: sources,
                        historyContext: context, canWrite: canWrite && !invalidated && sources.writingAllowed
                            && !sources.patient.isArchived && job.phase != .running,
                        onEditingChange: { editingIPS = $0 }, showingExport: $showingWikiExport)
                }
                if showsSummary, let summary = saved?.summary {
                    if let pages = saved?.pages {
                        if part == .summary {
                            PatientWikiPagesView(pages: pages, sourceEntries: sourceEntries(for: summary),
                                findings: lint, onOpenSource: { sourcePreview = $0 }, initialPage: initialPage,
                                concepts: concepts, onOpenConcept: onOpenConcept)
                        } else {
                            DisclosureGroup("Resumo completo e fontes", isExpanded: $showsPages) {
                                PatientWikiPagesView(pages: pages, sourceEntries: sourceEntries(for: summary),
                                    findings: lint, onOpenSource: { sourcePreview = $0 }, initialPage: initialPage,
                                    concepts: concepts, onOpenConcept: onOpenConcept)
                            }
                        }
                    } else {
                        if let pagesIssue = saved?.pagesIssue { Text(pagesIssue).foregroundStyle(.secondary) }
                        if part == .summary {
                            // A summary written before the pages: its single narrative, open.
                            PatientWikiSummaryView(summary: summary, sourceEntries: sourceEntries(for: summary),
                                onOpenSource: { sourcePreview = $0 })
                        } else {
                            DisclosureGroup("Narrativa e fontes") {
                                PatientWikiSummaryView(summary: summary, sourceEntries: sourceEntries(for: summary),
                                    onOpenSource: { sourcePreview = $0 })
                            }
                        }
                    }
                }
                if showsSummary, saved?.summary?.exclusions != nil {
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
                if part != .ips {
                    DisclosureGroup("Notas complementares do médico") { complementaryNotesSection }
                }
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
        // Only a change seen during the job reloads; a failed job is not retried by its own end.
        .onChange(of: busy) { _, running in
            if !running && invalidated { refreshID = UUID() }
        }
        .onChange(of: editingIPS) { _, editing in jobs.hold(patient.url, editing) }
        .onDisappear { jobs.hold(patient.url, false) }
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
            && !busy && !loading && sources?.entries.isEmpty == false
            && saved?.summaryIssue == nil && saved?.correctionsIssue == nil
    }

    /// One line on the patient page: when the IPS was written, and the button to rewrite it.
    private var compactGenerationControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                if let summary = saved?.summary {
                    Label("\(part == .ips ? "IPS" : "Resumo") por IA · \(Self.displayDate(summary.generatedAt))", systemImage: "sparkles")
                        .font(.caption).foregroundStyle(.secondary)
                    if part == .ips, summary.omittedFactCount > 0 {
                        // Discreet: the count matters only to whoever checks the sources.
                        Image(systemName: "tray.and.arrow.down").font(.caption).foregroundStyle(.tertiary)
                            .help("\(summary.omittedFactCount) \(summary.omittedFactCount == 1 ? "dado das fontes não entrou" : "dados das fontes não entraram") no IPS. Confira os documentos.")
                            .accessibilityLabel("Dados não incluídos no IPS: \(summary.omittedFactCount)")
                    }
                }
                Spacer()
                if busy {
                    ProgressView(jobLabel).controlSize(.small)
                    Button("Cancelar") { jobs.cancel(patient.url) }
                } else if loading {
                    ProgressView("Conferindo fontes locais…").controlSize(.small)
                }
                if invalidated && !loading && !busy { Button("Verificar fontes", action: retryLoad) }
                Button(saved?.summary == nil ? "Gerar resumo e IPS" : "Atualizar resumo e IPS", systemImage: "arrow.clockwise") { generate(.update) }
                    .disabled(!canGenerateIPS)
                    .help("Uma atualização reescreve o resumo completo e as propostas do IPS a partir das fontes.")
                if saved?.summary != nil {
                    Button("Reconstruir") { generate(.rebuild) }.disabled(!canGenerateIPS)
                }
                if part == .ips, let ipsVersion, saved?.summary != nil {
                    PatientIPSExportMenu(patient: patient, context: context, canWrite: canWrite && !busy,
                                         selectedVersion: ipsVersion, onExportWiki: { showingWikiExport = true })
                }
            }
            if !allowsText { Text("Ative a IA de texto em Configurações para gerar.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var generationControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(saved?.summary == nil ? "Gerar resumo e IPS" : "Atualizar resumo e IPS", systemImage: "arrow.clockwise") { generate(.update) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canGenerateIPS)
                if saved?.summary != nil {
                    Button("Reconstruir") { generate(.rebuild) }.disabled(!canGenerateIPS)
                }
                if busy { ProgressView(jobLabel).controlSize(.small) }
                else if loading { ProgressView("Conferindo fontes locais…").controlSize(.small) }
                if busy { Button("Cancelar") { jobs.cancel(patient.url) } }
                if invalidated && !loading && !busy { Button("Verificar fontes", action: retryLoad) }
            }
            if !allowsText { Text("Ative a IA de texto em Configurações para gerar.").font(.caption).foregroundStyle(.secondary) }
            else if !autoWiki && (invalidated || needsGeneration) {
                Text("Atualização automática desativada. Atualize pelo botão acima.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var canWriteNotes: Bool {
        canWrite && !savingNote && !busy && sources?.writingAllowed == true && sources?.patient.isArchived == false
    }

    @ViewBuilder private var complementaryNotesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Corrija o resumo e o IPS por nota complementar: ela fica no prontuário, prevalece sobre a IA e é seguida em toda reconstrução.")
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
                    issue = "Nota complementar registrada. A próxima atualização do resumo e do IPS a seguirá."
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
        guard !busy else { return }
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
            if saved == nil || saved?.summary?.persistedData != result.summary?.persistedData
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
                generate(.automatic)
            }
        } catch is CancellationError { }
        catch {
            invalidated = true
            issue = "Não foi possível conferir as fontes. " + error.localizedDescription
        }
    }

    /// The job belongs to the app: leaving this screen does not cancel it.
    private func generate(_ mode: PatientWikiUpdateMode) {
        guard !busy, canWrite, allowsText,
              sources?.writingAllowed == true, sources?.patient.isArchived == false else { return }
        issue = nil
        jobs.enqueue(context, patientURL: patient.url, mode: mode, requester: textRequester)
    }
}
