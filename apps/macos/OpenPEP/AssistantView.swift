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
    @AppStorage(AITextSettings.enabledKey) private var allowsText = false
    @AppStorage(AITextSettings.assistantEnabledKey) private var allowsAssistant = false

    @AppStorage(AITextSettings.assistantVoiceEnabledKey) private var allowsVoice = false
    @State private var showsSources = false

    var body: some View {
        // In the side panel the content scrolls, so its minimum size never depends on the
        // text shown (a changing minimum loops the split view's constraint passes).
        ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 16) {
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
            ZStack(alignment: .topLeading) {
                AssistantPromptEditor(text: Binding(
                    get: { voice.isActive ? voice.preview : session.prompt },
                    set: { if !voice.isActive { session.prompt = $0 } }),
                    focusRequest: focusRequest,
                    submit: { if !voice.isActive { submit() } }, close: close)
                    .disabled(voice.isActive)
                    .frame(height: 80)
                if session.prompt.isEmpty && !voice.isActive {
                    Text("Busque o paciente Ana Fictícia")
                        .font(.title3).foregroundStyle(.secondary)
                        .padding(.leading, 5).allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .searchClearButton(Binding(get: { session.prompt }, set: { voice.cancel(); session.prompt = $0 }))
            if let contextLabel {
                HStack {
                    Text("Paciente da tela: \(contextLabel)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if let readWiki {
                        Button("Wiki e IPS", systemImage: "book") {
                            session.readWiki(using: readWiki, context: .init(patientID: contextPatientID, patientName: contextLabel))
                        }
                            .disabled(session.isBusy || voice.isActive)
                            .help("Consultar os arquivos atuais no Mac")
                    }
                }
            }
            Divider()
            if !allowsText || !allowsAssistant {
                Text("Ative o assistente nas configurações.")
                    .foregroundStyle(.secondary)
                Button("Abrir configurações", action: settings)
            }
            if let message = voice.message {
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if voice.isActive {
                Text(voice.state == .listening ? "Ouvindo… o pedido segue quando você parar de falar." :
                     (voice.state == .finishing ? "Concluindo o reconhecimento…" : "Preparando a voz…"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let context = session.requestContext {
                Text(context.patientName.map { "Pedido enviado com o paciente da tela: \($0)" } ?? "Pedido enviado sem paciente na tela")
                    .font(.caption).foregroundStyle(.secondary)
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
                Button("Abrir compositor") { session.openDocumentComposer() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.isBusy || !session.canOpenDocumentComposer)
            }
            if !session.candidates.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(session.candidates, id: \.patientID) { patient in
                            Button(patient.displayName + " · " + (patient.record?.birthDate ?? "Nascimento não informado")) { session.choose(patient) }
                                .disabled(session.isBusy)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 160)
            }
            if let reading = session.localReading {
                AssistantWikiReadingView(snapshot: reading, source: $session.source)
            }
            if session.answer == nil, let text = session.streamingText {
                if let name = session.answerPatientName { Text("Resposta sobre \(name)").font(.headline) }
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Escrevendo a resposta…").font(.caption).foregroundStyle(.secondary)
                }
                // Fixed height, like the final answer: growing text never changes the panel's size.
                ScrollView {
                    ClinicalFormattedText(text: AssistantAnswerPresentation.previewText(text))
                        .padding(.trailing, 8)
                }.frame(height: 300).defaultScrollAnchor(.bottom)
            }
            if let answer = session.answer {
                if let name = session.answerPatientName {
                    Text("Resposta sobre \(name)").font(.headline)
                    if session.answerIsAboutAnotherPatient(screenPatientID: contextPatientID) {
                        Label("A tela mostra outro paciente.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if session.source != nil {
                    Button("Voltar à resposta", systemImage: "chevron.left") { session.source = nil }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let source = session.source {
                            Text(source.title).font(.headline)
                            Text(source.displayDate + " · " + source.status).font(.caption).foregroundStyle(.secondary)
                            ClinicalFormattedText(text: source.text).textSelection(.enabled)
                        } else {
                            Text("Proposta para revisão").font(.caption).foregroundStyle(.secondary)
                            ClinicalFormattedText(text: AssistantAnswerPresentation.plainText(answer.result.text))
                            DisclosureGroup("Ver fontes", isExpanded: $showsSources) {
                                AssistantAnswerSources(answer: answer, source: $session.source)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
                }.frame(height: 300).id(session.source?.id ?? "answer")
            }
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
                } else if session.documentPatient != nil {
                    Button("Cancelar preparação") { session.reset() }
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
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .onExitCommand(perform: close)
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
            voice.cancel()
            session.prompt = initialPrompt
        }
        if startVoice { beginVoice(submit: submit, permitted: voicePermitted) } else if autoSubmit { submit() }
    }

    /// Dictation belongs to the patient on screen when it started; changing patient stops it.
    func beginVoice(submit: @escaping () -> Void, permitted: @escaping () -> Bool) {
        session.cancel(); session.showMessage(nil)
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
        } else if let reading = session.localReading, let patientURL,
                  patientURL == reading.patient.url.standardizedFileURL {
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
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 300, height: 80)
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
