// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// A single, persistent representation of the consultation currently being captured.
///
/// The strip intentionally receives the session rather than duplicating its state. It can
/// therefore remain visible while the physician navigates to another record without making
/// that record look like the source of the capture.
struct ConsultationLiveStatusStrip: View {
    @ObservedObject var session: EncounterTranscriptionSession
    let onReturn: () -> Void
    let onShowSummary: () -> Void

    var body: some View {
        if let binding = session.binding {
            ViewThatFits(in: .horizontal) {
                wideContent(binding: binding)
                compactContent(binding: binding)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            .accessibilityElement(children: .contain)
        }
    }

    private func wideContent(binding: EncounterTranscriptionBinding) -> some View {
        HStack(alignment: .center, spacing: 16) {
            consultationIdentity(binding)
            Divider().frame(height: 38)
            duration
            captureState
            audioLevels
            Spacer(minLength: 8)
            summaryState
            stripActions
        }
    }

    private func compactContent(binding: EncounterTranscriptionBinding) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                consultationIdentity(binding)
                Spacer(minLength: 8)
                duration
                if session.isRecording {
                    stopButton
                }
            }
            HStack(spacing: 12) {
                captureState
                audioLevels
                Spacer(minLength: 8)
                Button("Resumo", action: onShowSummary)
                if !session.isRecording && session.canReset {
                    Button { _ = session.reset() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Fechar acompanhamento da consulta")
                }
            }
            summaryState
        }
    }

    private func consultationIdentity(_ binding: EncounterTranscriptionBinding) -> some View {
        Button(action: onReturn) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Consulta de \(binding.patientName)")
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text("Voltar à consulta de origem")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Voltar à consulta de \(binding.patientName)")
        .accessibilityHint("Retoma o rascunho que recebe esta transcrição e seus resumos")
    }

    private var duration: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = capturedSeconds(at: context.date)
            Text(Self.durationLabel(seconds))
                .font(.body.monospacedDigit())
                .accessibilityLabel("Duração capturada: \(Self.accessibleDuration(seconds))")
        }
    }

    private var captureState: some View {
        Label(captureStatus, systemImage: captureSymbol)
            .font(.callout)
            .lineLimit(2)
            .accessibilityLabel("Captura: \(captureStatus)")
    }

    private var audioLevels: some View {
        HStack(spacing: 10) {
            ConsultationAudioLevel(label: "Microfone", level: session.microphoneLevel)
            if session.progressiveWork?.capture.source == .telecall || session.callLevel > 0 {
                ConsultationAudioLevel(label: "Chamada", level: session.callLevel)
            }
        }
    }

    private var summaryState: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(summaryStatus, systemImage: summarySymbol)
                .font(.caption)
                .lineLimit(1)
            if !session.progressiveSaveStatus.isEmpty {
                Label(session.progressiveSaveStatus, systemImage: saveStatusSymbol)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Resumo: \(summaryStatus). \(session.progressiveSaveStatus)")
    }

    @ViewBuilder
    private var stripActions: some View {
        Button("Ver resumo", action: onShowSummary)
        if session.isRecording {
            stopButton
        } else if session.canReset {
            Button { _ = session.reset() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("Fechar acompanhamento da consulta")
                .help("Fechar acompanhamento")
        }
    }

    private var stopButton: some View {
        Button("Parar gravação", systemImage: "stop.fill") { session.stop() }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .accessibilityHint("Encerra a captura e mantém o rascunho para completar o trecho final")
    }

    private var captureStatus: String {
        if session.isPaused { return "Gravação pausada · áudio não está sendo captado" }
        if session.isRecording {
            if session.summaryIsUpdating { return "Gravando · resumo em atualização" }
            if session.partialTranscript.isEmpty && session.stableTranscript.isEmpty { return "Gravando · aguardando fala" }
            return "Gravando · transcrição em andamento"
        }
        if session.isBusy { return session.status }
        return session.status
    }

    private var captureSymbol: String {
        if session.isPaused { return "pause.circle" }
        if session.isRecording { return "record.circle" }
        if session.isBusy { return "arrow.triangle.2.circlepath" }
        return "waveform"
    }

    private var summaryStatus: String {
        if let work = session.progressiveWork, !work.pendingRanges.isEmpty {
            return "Transcrição interrompida · o resumo cobre somente o texto estabilizado"
        }
        if let error = session.progressiveWork?.lastError, !error.isEmpty {
            return "Resumo precisa de revisão: \(error)"
        }
        if session.summaryIsUpdating { return "Resumo em atualização" }
        if !session.progressiveSummaryText.isEmpty {
            return "Resumo até \(Self.durationLabel(session.progressiveSummaryCoveredThrough))"
        }
        if session.isRecording, session.progressiveWork?.summaryEngine != "openai/responses" {
            return "Resumo Apple ao encerrar a gravação"
        }
        if !session.stableTranscript.isEmpty { return "Aguardando o próximo intervalo do resumo" }
        return "Aguardando texto estabilizado"
    }

    private var summarySymbol: String {
        if session.progressiveWork?.lastError?.isEmpty == false { return "exclamationmark.triangle" }
        return session.summaryIsUpdating ? "sparkles" : "doc.text"
    }

    private var saveStatusSymbol: String {
        session.progressiveSaveStatus.hasPrefix("Não foi possível")
            ? "exclamationmark.triangle" : "checkmark.circle"
    }

    private func capturedSeconds(at date: Date) -> Double {
        let stored = session.progressiveWork?.capture.capturedSeconds ?? 0
        return stored
    }

    static func durationLabel(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func accessibleDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let minutes = total / 60
        let remainder = total % 60
        return minutes == 0 ? "\(remainder) segundos" : "\(minutes) minutos e \(remainder) segundos"
    }
}

private struct ConsultationAudioLevel: View {
    let label: String
    let level: Double

    private var normalizedLevel: Double { min(1, max(0, level)) }
    private var percentage: Int { Int((normalizedLevel * 100).rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2)
            GeometryReader { geometry in
                Capsule()
                    .fill(.quaternary)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(.primary)
                            .frame(width: geometry.size.width * normalizedLevel)
                    }
            }
            .frame(width: 54, height: 6)
            Text("\(percentage)%").font(.caption2.monospacedDigit())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Nível de áudio do \(label): \(percentage) por cento")
        .accessibilityValue("\(percentage) por cento")
    }
}

struct ConsultationTranscriptPanel: View {
    let segments: [ConsultationTranscriptSegment]
    let partialText: String
    @Binding var targetID: String?

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if segments.isEmpty {
                        Text("Aguardando transcrição…")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(segments) { segment in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(
                                "\(ConsultationLiveStatusStrip.durationLabel(segment.range.startSeconds))–\(ConsultationLiveStatusStrip.durationLabel(segment.range.endSeconds))"
                            )
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            Text(segment.text).textSelection(.enabled)
                        }
                        .id(segment.id)
                    }
                    if !partialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Frase provisória")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(partialText)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("Frase provisória, ainda não estabilizada pelo motor: \(partialText)")
                    }
                }
                .padding(.vertical, 2)
            }
            .onChange(of: targetID) { _, id in
                guard let id else { return }
                withAnimation(.none) { reader.scrollTo(id, anchor: .center) }
                targetID = nil
            }
        }
        .accessibilityLabel("Transcrição da consulta")
    }
}
/// Compact capture controls anchored outside the document scroll view.
struct ConsultationRecordingFooter: View {
    @ObservedObject var session: EncounterTranscriptionSession
    let onReturn: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Label(session.isRecording ? (session.isPaused ? "Pausado" : "Gravando") : (session.isBusy ? "Processando" : "Gravação encerrada"),
                  systemImage: session.isRecording ? "record.circle" : "waveform")
                .foregroundStyle(session.isRecording && !session.isPaused ? Color.red : .secondary)
            Text(ConsultationLiveStatusStrip.durationLabel(session.progressiveWork?.capture.capturedSeconds ?? 0))
                .monospacedDigit().accessibilityLabel("Tempo de gravação")
            Spacer()
            Button("Ver transcrição", action: onReturn)
            if session.isRecording {
                Button("Parar", systemImage: "stop.fill") { session.stop() }
            }
        }
        .font(.callout).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
    }
}
