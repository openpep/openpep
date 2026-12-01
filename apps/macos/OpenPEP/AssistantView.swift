// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI

private struct OpenPEPAssistantActionKey: FocusedValueKey { typealias Value = () -> Void }
extension FocusedValues {
    var openPEPAssistant: (() -> Void)? {
        get { self[OpenPEPAssistantActionKey.self] }
        set { self[OpenPEPAssistantActionKey.self] = newValue }
    }
}

struct AssistantView: View {
    @Bindable var session: AssistantSession
    @Bindable var voice: AssistantVoiceSession
    let contextLabel: String?
    var contextPatientID: String? = nil
    var focusRequest = 0
    let startVoice: () -> Void
    let submit: () -> Void
    let close: () -> Void
    let settings: () -> Void
    var readWiki: AssistantSession.ReadWiki? = nil
    /// The capture whose notes can receive a line from an answer about the same patient.
    var noteTarget: AssistantNoteTarget? = nil
    @AppStorage(AITextSettings.enabledKey) private var allowsText = false
    @AppStorage(AITextSettings.assistantEnabledKey) private var allowsAssistant = false

    @AppStorage(AITextSettings.assistantVoiceEnabledKey) private var allowsVoice = false
    /// True while the conversation is scrolled to its end. Only a scroll changes it, never
    /// text arriving, so a clinician reading above is left where they are.
    @State private var followsEnd = true

    var body: some View {
        // Only the conversation scrolls. Header and composer have fixed heights, so the
        // panel's minimum size never depends on the text shown (a changing minimum loops
        // the split view's constraint passes).
        VStack(spacing: 0) {
            HStack {
                Label("Assistente", systemImage: "sparkles").font(.headline)
                Spacer()
                Button(action: settings) { Image(systemName: "gearshape") }
                    .buttonStyle(.plain).frame(width: 24, height: 24)
                    .accessibilityLabel("Configurar assistente").help("Assistência de IA")
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.plain).frame(width: 24, height: 24)
                    .accessibilityLabel("Fechar assistente").help("Fechar · Esc")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            conversation
            Divider()
            composer
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .onExitCommand(perform: close)
    }

    /// Oldest first; the view follows the end while an answer is written.
    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
              VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 20) {
                    if !allowsText || !allowsAssistant {
                        Text("Ative o assistente nas configurações.").foregroundStyle(.secondary)
                        Button("Abrir configurações", action: settings)
                    }
                    ForEach(session.turns) { turn in
                        AssistantRequestBubble(turn: turn)
                        AssistantPastReply(turn: turn)
                    }
                    if let turn = session.currentTurn {
                        AssistantRequestBubble(turn: turn)
                        currentReply(turn)
                    } else if let message = session.message {
                        Text(message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if let message = voice.message {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                // After the padding: scrolling to it reaches the very end of the conversation.
                Color.clear.frame(height: 1).id(Self.end)
              }
            }
            .defaultScrollAnchor(.top, for: .alignment)
            .frame(minHeight: 0, maxHeight: .infinity)
            .onScrollGeometryChange(for: AssistantScrollPlace.self) { geometry in
                AssistantScrollPlace(offset: geometry.contentOffset.y,
                    atEnd: geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 40)
            } action: { old, new in
                if old.offset != new.offset { followsEnd = new.atEnd }
            }
            .onChange(of: session.currentTurn?.id) { followsEnd = true; proxy.scrollTo(Self.end, anchor: .bottom) }
            .onChange(of: session.streamingText) { if followsEnd { proxy.scrollTo(Self.end, anchor: .bottom) } }
        }
    }

    private static let end = "assistant-conversation-end"

    @ViewBuilder private func currentReply(_ turn: AssistantTurn) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            AssistantReplyStatus(turn: turn, isWorking: session.isBusy,
                patientName: session.answer != nil || session.streamingText != nil ? session.answerPatientName : nil)
            if session.answer != nil, session.answerIsAboutAnotherPatient(screenPatientID: contextPatientID) {
                Label("Resposta sobre \(session.answerPatientName ?? "outro paciente"), não sobre o paciente da tela.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
            }
            if let records = session.recordsAnswer {
                AssistantRecordsView(records: records)
            }
            if let answer = session.answer {
                AssistantAnswerContent(answer: answer, source: $session.source)
                noteOffer
            } else if let text = session.streamingText {
                AssistantParagraphs(paragraphs: AssistantAnswerPresentation.previewParagraphs(text))
                // The actions' room is kept while the text arrives, so nothing moves when it ends.
                AssistantAnswerActions(answer: nil, source: .constant(nil)).hidden()
                noteOffer
            }
            if let message = session.message {
                Text(message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let patient = session.documentPatient {
                Text(patient.displayName).font(.headline)
                TextField("Finalidade ou título", text: $session.documentTitle)
                    .accessibilityLabel("Finalidade ou título do documento")
                TextEditor(text: $session.documentText).frame(height: 160)
                    .accessibilityLabel("Texto do documento informado pelo profissional")
                Text("Informe o conteúdo para revisão profissional. Preparar não emite, assina ou envia o documento.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Cancelar preparação") { session.cancelPreparation() }
                    Button("Abrir compositor") { session.openDocumentComposer() }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.isBusy || !session.canOpenDocumentComposer)
                }
            }
            if session.confirmsOtherPatient, let patient = session.candidates.first {
                HStack {
                    Button("Cancelar") { session.declineOtherPatient() }
                    Button("Responder sobre \(patient.displayName)") { session.choose(patient) }
                        .buttonStyle(.borderedProminent)
                }
                .disabled(session.isBusy)
            } else if !session.candidates.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(session.candidates, id: \.patientID) { patient in
                        Button(patient.displayName + " · " + (patient.record?.birthDate ?? "Nascimento não informado")) { session.choose(patient) }
                            .disabled(session.isBusy)
                    }
                }
            }
            if let reading = session.localReading {
                AssistantWikiReadingView(snapshot: reading, source: $session.source)
            }
            if let note = turn.note, session.answer == nil, session.message == nil {
                Text(note).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Offered only for an answer about the patient being recorded. Nothing enters the
    /// notes without the professional's click; the summary is never touched.
    @ViewBuilder private var noteOffer: some View {
        if let target = noteTarget, session.answerPatientID == target.patientID {
            if session.answer == nil, let partial = session.streamingText {
                // Shown while the answer is written, so the offer does not appear late; it can
                // be edited and included once the answer is complete.
                noteOfferBox(line: .constant(AssistantSession.previewNoteLine(partial)), ready: false, target: target)
            } else if session.isBusy {
                EmptyView()
            } else if session.noteLineIncluded {
                Label("Incluído nas suas anotações.", systemImage: "checkmark")
                    .font(.callout).foregroundStyle(.secondary)
            } else if session.noteLine != nil {
                noteOfferBox(line: Binding(get: { session.noteLine ?? "" }, set: { session.noteLine = $0 }),
                             ready: true, target: target)
            }
        }
    }

    private func noteOfferBox(line: Binding<String>, ready: Bool, target: AssistantNoteTarget) -> some View {
        let tooLong = line.wrappedValue.count > EncounterTranscriptionSession.doctorNoteLineLimit
        return VStack(alignment: .leading, spacing: 8) {
            Text("Quer que eu inclua nas anotações?").font(.callout.weight(.semibold))
            TextField("Linha para as anotações", text: line, axis: .vertical)
                .lineLimit(1...5)
                .disabled(!ready)
                .accessibilityLabel("Linha a incluir nas suas anotações")
            if tooLong {
                Text("Encurte para até 1.000 caracteres.").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Agora não") { session.declineNoteLine() }
                    .disabled(!ready)
                Button("Incluir") { session.includeNoteLine(using: target.insert) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ready || tooLong || line.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if voice.isActive {
                    Text(voice.statusLine)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text(contextLabel.map { "Paciente da tela: \($0)" } ?? "Nenhum paciente na tela")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let readWiki, contextLabel != nil, !voice.isActive {
                    Button("Wiki e IPS", systemImage: "book") {
                        session.readWiki(using: readWiki, context: .init(patientID: contextPatientID, patientName: contextLabel))
                    }
                    .controlSize(.small)
                    .disabled(session.isBusy || voice.isActive)
                    .help("Consultar os arquivos atuais no Mac")
                }
            }
            .frame(height: 30)
            ZStack(alignment: .topLeading) {
                AssistantPromptEditor(text: Binding(
                    get: { voice.isActive ? voice.preview : session.prompt },
                    set: { if !voice.isActive { session.prompt = $0 } }),
                    focusRequest: focusRequest,
                    submit: { if !voice.isActive && !session.isBusy { submit() } }, close: close)
                    .disabled(voice.isActive)
                    .frame(height: AssistantPromptEditor.height)
                if session.prompt.isEmpty && !voice.isActive {
                    Text("Peça qualquer coisa…")
                        .font(.title3).foregroundStyle(.secondary)
                        .padding(.leading, 5).allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .searchClearButton(Binding(get: { session.prompt }, set: { voice.cancel(); session.prompt = $0 }))
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
            HStack {
                Spacer()
                if voice.isActive {
                    Button("Cancelar") { voice.cancel() }
                    if voice.state == .listening {
                        Button("Concluir e enviar") { voice.finish(interpret: true) }
                            .buttonStyle(.borderedProminent)
                    } else { ProgressView().controlSize(.small) }
                } else if session.isBusy {
                    ProgressView().controlSize(.small).accessibilityLabel("Interpretando pedido")
                    Button("Cancelar") { session.cancel() }
                } else {
                    if allowsVoice {
                        Button(action: startVoice) { Label("Falar", systemImage: "mic") }
                            .disabled(!allowsText || !allowsAssistant)
                    }
                    Button("Enviar", action: submit)
                        .buttonStyle(.borderedProminent)
                        .disabled(!allowsText || !allowsAssistant || session.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .frame(height: 28)
        }
        .padding(12)
    }
}

private struct AssistantScrollPlace: Equatable {
    let offset: CGFloat
    let atEnd: Bool
}

/// The clinician's request: the only text in a bubble, aligned to the trailing edge,
/// with the screen patient it was sent with.
private struct AssistantRequestBubble: View {
    let turn: AssistantTurn
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(turn.request)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Text(turn.context?.patientName.map { "Paciente da tela: \($0)" } ?? "Sem paciente na tela")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.leading, 56)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// A discreet line above each reply: "Pensando…" while it is written, then the time it took.
private struct AssistantReplyStatus: View {
    let turn: AssistantTurn
    let isWorking: Bool
    let patientName: String?
    var body: some View {
        Text([isWorking ? "Pensando…" : turn.duration.map(Self.worked), patientName.map { "sobre \($0)" }]
            .compactMap { $0 }.joined(separator: " · "))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    static func worked(_ duration: Duration) -> String {
        let seconds = max(1, Int((Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18).rounded()))
        return seconds < 60 ? "Trabalhou por \(seconds) s" : "Trabalhou por \(seconds / 60) min \(seconds % 60) s"
    }
}

/// An answer about many patients: a label that says so, the direct answer, one line per
/// patient with the name from the app's records, and what was consulted.
private struct AssistantRecordsView: View {
    let records: AssistantRecordsAnswer
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Todos os pacientes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
            if !records.summary.isEmpty {
                Text(records.summary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(records.rows) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.patientName).font(.body.weight(.semibold))
                    Text(row.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            Text(records.coverage).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Proposta para revisão").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An earlier turn, read-only: lists to choose from and forms are not kept.
private struct AssistantPastReply: View {
    let turn: AssistantTurn
    @State private var source: PatientHistoryEntry?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AssistantReplyStatus(turn: turn, isWorking: false, patientName: turn.answer == nil ? nil : turn.answerPatientName)
            if let answer = turn.answer { AssistantAnswerContent(answer: answer, source: $source) }
            if let records = turn.records { AssistantRecordsView(records: records) }
            if let reading = turn.reading { AssistantWikiReadingView(snapshot: reading, source: $source) }
            if let message = turn.message {
                Text(message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let note = turn.note, turn.answer == nil, turn.message == nil {
                Text(note).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Running text over the panel's full width, without a bubble.
private struct AssistantParagraphs: View {
    let paragraphs: [AttributedString]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// A validated answer: its text, then small actions and the collapsed sources. An opened
/// source takes the answer's place in the same turn until "Voltar à resposta".
private struct AssistantAnswerContent: View {
    let answer: PatientAIAnswer
    @Binding var source: PatientHistoryEntry?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let source {
                Button("Voltar à resposta", systemImage: "chevron.left") { self.source = nil }
                Text(source.title).font(.headline)
                Text(source.displayDate + " · " + source.status).font(.caption).foregroundStyle(.secondary)
                ClinicalFormattedText(text: source.text)
            } else {
                AssistantParagraphs(paragraphs: AssistantAnswerPresentation.paragraphs(answer.result.text))
                AssistantAnswerActions(answer: answer, source: $source)
            }
        }
    }
}

/// Copy, the review notice and the collapsed sources. Without an answer it only holds the room.
private struct AssistantAnswerActions: View {
    let answer: PatientAIAnswer?
    @Binding var source: PatientHistoryEntry?
    @State private var showsSources = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    guard let answer else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AssistantAnswerPresentation.plainText(answer.result.text), forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Copiar resposta").help("Copiar")
                Text("Proposta para revisão").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Ver fontes", isExpanded: $showsSources) {
                if let answer { AssistantAnswerSources(answer: answer, source: $source) }
            }
        }
    }
}

/// The answer's sources stay collapsed, so the answer reads without source markers.
/// Cited sources come first; the rest of what was consulted follows.
private struct AssistantAnswerSources: View {
    let answer: PatientAIAnswer
    @Binding var source: PatientHistoryEntry?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let cited = answer.citedSourceNumbers
            let entries = Array(answer.entries.enumerated())
            ForEach(entries.filter { cited.contains($0.offset + 1) }, id: \.offset) { _, entry in
                Button("\(entry.title) · \(entry.displayDate)") { source = entry }.buttonStyle(.link)
            }
            if cited.count < answer.entries.count {
                Text("Também consultadas").font(.caption).foregroundStyle(.secondary)
                ForEach(entries.filter { !cited.contains($0.offset + 1) }, id: \.offset) { _, entry in
                    Button("\(entry.title) · \(entry.displayDate)") { source = entry }.buttonStyle(.link)
                }
            }
            Text("Rascunhos e documentos sem texto disponível não foram consultados.")
                .font(.caption).foregroundStyle(.secondary)
            if !answer.corrections.isEmpty {
                DisclosureGroup("Correções humanas consideradas") { Text(answer.corrections).textSelection(.enabled) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
    }
}

/// Where an answer's line can go: the notes of the capture running for `patientID`.
struct AssistantNoteTarget {
    let patientID: String
    let insert: @MainActor (String) -> Bool
}

/// Assistant state for one window, shown in the window's trailing side panel.
/// One session lasts the clinician's whole entry (from unlocking until locking, opening
/// another vault or leaving): hiding the panel, losing focus, opening a sheet, navigating or
/// changing patient keep it. The patient on screen goes with each request as its context.
/// Navigation requested by the assistant is refused while a sheet is open.
@MainActor @Observable
final class AssistantPanelController {
    let voice: AssistantVoiceSession
    @ObservationIgnored weak var owner: NSWindow?
    private(set) var isPresented = false
    private(set) var contextPatientID: String?
    /// Changes each time the panel is explicitly shown, so the prompt takes focus then.
    private(set) var focusRequest = 0
    let session = AssistantSession()
    @ObservationIgnored private weak var previousResponder: NSResponder?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(voice: AssistantVoiceSession = AssistantVoiceSession()) {
        self.voice = voice
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: PatientClinicalChange.notification, object: nil, queue: .main) { [weak self] note in
                let patientURL = (note.object as? URL)?.standardizedFileURL
                MainActor.assumeIsolated { self?.clinicalChange(patientURL: patientURL) }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applicationDidBecomeActive() }
            },
        ]
    }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    var canNavigate: Bool { owner != nil && owner?.attachedSheet == nil }

    /// A request from Home (`initialPrompt`, `autoSubmit`, `startVoice`) replaces the
    /// current prompt even when the panel is already open. A plain show keeps the session.
    func show(initialPrompt: String = "", autoSubmit: Bool = false, startVoice: Bool = false,
              submit: @escaping () -> Void,
              voicePermitted: @escaping () -> Bool = { !AssistantVoiceSession.clinicalCaptureActive }) {
        if !isPresented, let responder = owner?.firstResponder,
           !(responder is AssistantPromptEditor.PromptTextView) {
            previousResponder = responder
        }
        isPresented = true
        focusRequest += 1
        if startVoice || autoSubmit || !initialPrompt.isEmpty {
            // A request from Home replaces one still running, as sending a new one would.
            voice.cancel(); session.cancel()
            session.prompt = initialPrompt
        }
        if startVoice { beginVoice(submit: submit, permitted: voicePermitted) } else if autoSubmit { submit() }
    }

    /// Dictation belongs to the patient on screen when it started; changing patient stops it.
    func beginVoice(submit: @escaping () -> Void, permitted: @escaping () -> Bool) {
        // Dictation continues what is typed, never a cancelled request put back in the field.
        let typed = session.prompt
        session.cancel(); session.prompt = typed; session.showMessage(nil)
        let patientID = contextPatientID
        voice.start(basePrompt: session.prompt, permitted: permitted) { [weak self] text, interpret in
            guard let self, self.isPresented, self.contextPatientID == patientID else { return }
            self.session.prompt = text
            if interpret { submit() }
        }
    }

    /// Hides the panel and keeps the session.
    func close(restoreFocus: Bool = true) {
        voice.cancel()
        guard isPresented else { return }
        isPresented = false
        if restoreFocus, let owner, let previousResponder { owner.makeFirstResponder(previousResponder) }
        previousResponder = nil
    }

    /// Changing patient keeps the conversation and its last result, which names its patient.
    /// A request still running is cancelled before it sends more data about the old context.
    func setContext(patientID: String?) {
        guard patientID != contextPatientID else { return }
        voice.cancel()
        if session.isBusy && !session.isNavigating {
            session.cancel()
            session.showMessage("O paciente da tela mudou e o pedido foi cancelado. Envie novamente se quiser.")
        }
        contextPatientID = patientID
    }

    /// Cancels pending work, for example after an AI setting changes.
    func cancelRequests() {
        voice.cancel()
        session.cancel()
    }

    /// Ends the session: another vault was opened or the clinician left the Mac.
    func resetAll() {
        voice.cancel()
        session.reset()
    }

    /// A hidden panel also drops a wiki reading that a clinical change made stale.
    func clinicalChange(patientURL: URL?) {
        if session.isReadingWiki {
            // No patient snapshot is published yet. Conservatively cancel
            // the pending local read rather than publish a late projection.
            session.invalidateLocalReading()
        } else if let patientURL, ([session.localReading] + session.turns.map(\.reading)).contains(where: {
            $0?.patient.url.standardizedFileURL == patientURL
        }) {
            session.invalidateLocalReading()
        }
    }

    func applicationDidBecomeActive() { session.invalidateLocalReading() }
}

struct AssistantWindowAnchor: NSViewRepresentable {
    let controller: AssistantPanelController
    func makeNSView(context: Context) -> Anchor { Anchor(controller: controller) }
    func updateNSView(_ nsView: Anchor, context: Context) {}
    final class Anchor: NSView {
        let controller: AssistantPanelController
        init(controller: AssistantPanelController) { self.controller = controller; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); controller.owner = window }
    }
}

/// This text view belongs exclusively to the assistant prompt. It keeps its own undo
/// manager, so typing a request never enters the clinical draft's undo history.
struct AssistantPromptEditor: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var text: String
    var focusRequest = 0
    let submit: () -> Void
    let close: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    /// A fixed answer keeps SwiftUI from measuring the AppKit text view, whose own frame
    /// follows the width it was given and would otherwise feed back into the layout.
    static let height: CGFloat = 64
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 300, height: Self.height)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        let editor = PromptTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 80))
        editor.isRichText = false; editor.allowsUndo = true; editor.drawsBackground = false
        editor.font = .preferredFont(forTextStyle: .title3)
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = context.coordinator
        editor.string = text
        editor.setAccessibilityLabel("Pedido ao assistente")
        scroll.documentView = editor
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        if let editor = scroll.documentView as? NSTextView {
            editor.isEditable = isEnabled
            if editor.string != text { editor.string = text }
            if context.coordinator.focusRequest != focusRequest {
                context.coordinator.focusRequest = focusRequest
                DispatchQueue.main.async { [weak editor] in
                    guard let editor, let window = editor.window else { return }
                    window.makeFirstResponder(editor)
                }
            }
        }
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AssistantPromptEditor
        var focusRequest: Int
        let undo: UndoManager
        @MainActor init(parent: AssistantPromptEditor) {
            self.parent = parent; focusRequest = parent.focusRequest; undo = UndoManager()
        }
        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string
        }
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.submit(); return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.close(); return true
            }
            return false
        }
    }
    final class PromptTextView: NSTextView {
        override func keyDown(with event: NSEvent) {
            if [36, 76].contains(event.keyCode), event.modifierFlags.contains(.shift), !hasMarkedText() {
                insertNewlineIgnoringFieldEditor(nil)
                return
            }
            super.keyDown(with: event)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let target = window else { return }
            DispatchQueue.main.async { [weak self, weak target] in
                guard let self, let target, self.window === target else { return }
                target.makeFirstResponder(self)
            }
        }
    }
}
