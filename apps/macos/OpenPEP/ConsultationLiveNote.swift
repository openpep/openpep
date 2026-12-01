// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// The consultation note while a capture runs. One block: the professional's notes on top, a
/// thin line, and the AI summary below. The summary is read-only here; when the recording ends
/// it becomes the note and is edited in the draft.
struct ConsultationLiveNote: View {
    @ObservedObject var session: EncounterTranscriptionSession
    var minimumHeight: CGFloat = 420
    /// The recording ended and the final note is being written into the draft.
    var isFinishing = false
    @State private var notesText = ""
    @State private var showsHistory = false
    @FocusState private var notesFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                notesEditor
                Divider().padding(.vertical, 12)
                summaryBody
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
        }
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .topLeading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
        .onAppear { loadNotes() }
        .onChange(of: session.progressiveWork?.sessionID) { _, _ in loadNotes() }
        // A line the assistant added with the professional's confirmation.
        .onChange(of: session.progressiveDoctorNotes) { _, notes in
            if notes != notesText { notesText = notes }
        }
        .sheet(isPresented: $showsHistory) {
            ConsultationSummaryHistory(session: session) { showsHistory = false }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text("Nota da consulta").font(.headline)
            Text("Escrita pela IA a partir da conversa e das suas anotações")
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if isFinishing || session.summaryIsUpdating || (session.isBusy && !session.isRecording) {
                ProgressView().controlSize(.small)
                Text(session.isRecording ? "Atualizando" : "Concluindo a nota")
                    .font(.callout).foregroundStyle(.secondary)
            } else if session.progressiveSummaryCoveredThrough > 0 {
                Text("Cobre até \(ConsultationLiveStatusStrip.durationLabel(session.progressiveSummaryCoveredThrough))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Menu {
                Button("Histórico do resumo") { showsHistory = true }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Mais opções da nota")
        }
    }

    /// The professional's own notes: editable while the capture runs and never rewritten.
    private var notesEditor: some View {
        ZStack(alignment: .topLeading) {
            if notesText.isEmpty {
                Text("Acrescente aqui suas anotações")
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 0)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $notesText)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 44, maxHeight: 132)
                .fixedSize(horizontal: false, vertical: true)
                .focused($notesFocused)
                .disabled(!session.acceptsDoctorNotes)
                .accessibilityLabel("Suas anotações da consulta")
                .accessibilityHint("Entram na nota com prioridade sobre a conversa e não são alteradas pela IA")
                .onChange(of: notesText) { _, text in
                    guard text != session.progressiveDoctorNotes else { return }
                    session.editDoctorNotes(text)
                }
        }
    }

    @ViewBuilder
    private var summaryBody: some View {
        if let error = session.progressiveWork?.lastError, !error.isEmpty {
            Label("Não foi possível atualizar a nota: \(error)", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.red)
                .textSelection(.enabled)
                .padding(.bottom, 10)
        }
        let items = session.progressiveWork?.summary?.items ?? []
        if items.isEmpty {
            Text(emptySummaryDescription)
                .font(.body).foregroundStyle(.secondary)
                .padding(.horizontal, 5)
        } else {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(sections, id: \.title) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        if !section.title.isEmpty {
                            Text(section.title.uppercased())
                                .font(.caption.weight(.semibold))
                                .tracking(0.6)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(section.items) { item in
                            // Provisional: slightly lighter than the final note that replaces it.
                            Text(item.text)
                                .font(.body)
                                .foregroundStyle(Color.primary.opacity(0.72))
                                .lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 5)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Nota proposta pela IA: \(session.progressiveSummaryText)")
        }
    }

    /// Items without a block first, then each block that has items, as in the inserted note.
    private var sections: [(title: String, items: [ConsultationSummaryItem])] {
        let items = session.progressiveWork?.summary?.items ?? []
        let titles = session.progressiveNoteBlocks
        let loose = items.filter { item in item.block.map { !titles.indices.contains($0 - 1) } ?? true }
        var result: [(title: String, items: [ConsultationSummaryItem])] = loose.isEmpty ? [] : [("", loose)]
        for (index, title) in titles.enumerated() {
            let inBlock = items.filter { $0.block == index + 1 }
            if !inBlock.isEmpty { result.append((title, inBlock)) }
        }
        return result
    }

    private var emptySummaryDescription: String {
        if session.progressiveWork?.summaryEngine != "openai/responses" {
            return "A nota será escrita ao encerrar a gravação."
        }
        return "A nota começa a aparecer aqui quando houver conversa suficiente."
    }

    private func loadNotes() {
        notesText = session.progressiveDoctorNotes
        if session.acceptsDoctorNotes { notesFocused = true }
    }
}

/// The capture, at the top of the side panel: state, time, controls, the last words heard and
/// the microphone level. The full transcript opens on request.
struct ConsultationRecordingCard: View {
    @ObservedObject var session: EncounterTranscriptionSession
    let onResume: (() -> Void)?
    @State private var showsTranscript = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(stateColor).frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(stateLabel).font(.callout.weight(.semibold))
                    .foregroundStyle(isLive ? Color.red : Color.primary)
                Text(ConsultationLiveStatusStrip.durationLabel(session.progressiveWork?.capture.capturedSeconds ?? 0))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityLabel("Tempo de gravação")
                Spacer(minLength: 8)
                controls
            }
            lastWords
            HStack(spacing: 10) {
                if session.isRecording {
                    Image(systemName: "mic").foregroundStyle(.secondary).accessibilityHidden(true)
                    level
                }
                Spacer(minLength: 8)
                Button("Ver transcrição") { showsTranscript = true }
                    .buttonStyle(.link)
                    .disabled(session.progressiveWork?.segments.isEmpty != false && session.partialTranscript.isEmpty)
            }
        }
        .padding(16)
        .sheet(isPresented: $showsTranscript) {
            NavigationStack {
                ConsultationTranscriptPanel(
                    segments: session.progressiveWork?.segments ?? [],
                    partialText: session.partialTranscript,
                    targetID: .constant(nil)
                )
                .padding(20)
                .navigationTitle("Transcrição da consulta")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Concluir") { showsTranscript = false }
                    }
                }
            }
            .frame(minWidth: 560, minHeight: 480)
        }
    }

    private var isLive: Bool { session.isRecording && !session.isPaused }

    private var stateColor: Color {
        if isLive { return .red }
        return .secondary
    }

    private var stateLabel: String {
        if session.isPaused { return "Pausado" }
        if session.isRecording { return "Gravando" }
        if session.isBusy || session.summaryIsUpdating { return "Encerrando" }
        return "Gravação encerrada"
    }

    @ViewBuilder
    private var controls: some View {
        if session.isRecording {
            if session.canPauseLiveCapture || session.isPauseTransitioning {
                Button {
                    session.togglePause()
                } label: {
                    Image(systemName: session.isPaused ? "play.fill" : "pause.fill")
                        .frame(width: 28, height: 28)
                }
                .disabled(session.isPauseTransitioning)
                .accessibilityLabel(session.isPaused ? "Continuar gravação" : "Pausar gravação")
                .help(session.isPaused ? "Continuar" : "Pausar")
            }
            Button {
                session.stop()
            } label: {
                Image(systemName: "stop.fill").frame(width: 28, height: 28)
            }
            .accessibilityLabel("Encerrar gravação")
            .accessibilityHint("Encerra a captura; a nota fica pronta para revisão, sem finalizar a consulta")
            .help("Encerrar gravação")
        } else if let onResume, !session.isBusy {
            Button(session.progressiveSummaryWasAccepted ? "Nova transcrição" : "Retomar", action: onResume)
                .disabled(!session.canResumeCapture)
        }
    }

    @ViewBuilder
    private var lastWords: some View {
        let stable = session.progressiveWork?.segments.last?.text ?? ""
        let partial = session.partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 4) {
            if stable.isEmpty && partial.isEmpty {
                Text(session.isRecording ? "Aguardando fala…" : "Sem transcrição.")
                    .foregroundStyle(.secondary)
            } else {
                if !stable.isEmpty {
                    Text(stable).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                if !partial.isEmpty {
                    Text(partial).lineLimit(1).truncationMode(.head)
                }
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Últimas palavras transcritas")
    }

    private var level: some View {
        let value = min(1, max(0, session.microphoneLevel))
        return GeometryReader { geometry in
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule().fill(.primary).frame(width: geometry.size.width * value)
                }
        }
        .frame(height: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Nível do microfone")
        .accessibilityValue("\(Int((value * 100).rounded())) por cento")
    }
}

/// Revisions of the AI summary, with what changed in each.
struct ConsultationSummaryHistory: View {
    @ObservedObject var session: EncounterTranscriptionSession
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            List(session.progressiveWork?.summary?.revisions.reversed() ?? []) { revision in
                VStack(alignment: .leading, spacing: 6) {
                    Text("Revisão \(revision.sequence) · \(revision.origin == .model ? "IA" : "profissional")")
                        .font(.headline)
                    Text(revision.savedAt, format: .dateTime.day().month().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                    Text(revision.computedDiff.isEmpty ? "Sem alteração no resumo." : revision.computedDiff)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
                .padding(.vertical, 4)
            }
            .navigationTitle("Histórico do resumo")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Concluir", action: onDone) }
            }
        }
        .frame(minWidth: 560, minHeight: 420)
    }
}
