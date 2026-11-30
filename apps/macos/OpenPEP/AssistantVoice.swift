// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

@preconcurrency import AVFoundation
import Observation
import SwiftUI

enum AssistantVoiceIssue: LocalizedError {
    case permission, occupied, failed, tooLong
    var errorDescription: String? {
        switch self {
        case .permission: "Prepare a voz em Assistência de IA. Se o microfone estiver bloqueado, libere o OpenPEP em Ajustes do Sistema > Privacidade e Segurança > Microfone."
        case .occupied: "A captura da consulta está em uso. Escreva o pedido no assistente."
        case .failed: "Não foi possível concluir o comando por voz. Nenhum pedido foi enviado."
        case .tooLong: "O comando ultrapassou 4.000 caracteres. Reduza o pedido antes de interpretar."
        }
    }
}

@MainActor protocol AssistantMicrophoneCapturing: AnyObject {
    var isAuthorized: Bool { get }
    func start() throws -> AsyncThrowingStream<EncounterAudioChunk, any Error>
    func stop()
}

/// PCM exists only in bounded memory. This capture has no file destination.
@MainActor final class AssistantMicrophoneCapture: AssistantMicrophoneCapturing {
    private var engine: AVAudioEngine?
    private var continuation: AsyncThrowingStream<EncounterAudioChunk, any Error>.Continuation?
    var isAuthorized: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    func start() throws -> AsyncThrowingStream<EncounterAudioChunk, any Error> {
        guard engine == nil, isAuthorized else { throw AssistantVoiceIssue.permission }
        let engine = AVAudioEngine(), input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate >= 8_000, format.channelCount > 0, !format.isInterleaved else {
            throw EncounterLiveAudioIssue.invalidAudioFormat
        }
        let (stream, continuation) = AsyncThrowingStream<EncounterAudioChunk, any Error>.makeStream(bufferingPolicy: .bufferingOldest(32))
        input.installTap(onBus: 0, bufferSize: 2_400, format: format) { @Sendable buffer, _ in
            do {
                let pcm = try AppleEncounterLiveMicrophoneCapture.monoPCM16(from: buffer)
                let chunk = try EncounterAudioChunk(pcm16: pcm, samplePosition: 0,
                    monotonicTime: ProcessInfo.processInfo.systemUptime,
                    format: EncounterAudioFormat(sampleRate: Int(buffer.format.sampleRate.rounded()), channelCount: 1),
                    source: .microphone, level: 0)
                switch continuation.yield(chunk) {
                case .enqueued: break
                case .dropped: continuation.finish(throwing: AssistantVoiceIssue.failed)
                case .terminated: break
                @unknown default: continuation.finish(throwing: AssistantVoiceIssue.failed)
                }
            } catch { continuation.finish(throwing: AssistantVoiceIssue.failed) }
        }
        do { try engine.start() } catch {
            input.removeTap(onBus: 0); continuation.finish(); throw AssistantVoiceIssue.failed
        }
        self.engine = engine; self.continuation = continuation
        return stream
    }
    func stop() {
        engine?.stop(); engine?.inputNode.removeTap(onBus: 0)
        engine = nil; continuation?.finish(); continuation = nil
    }
}

/// Who is turning the spoken command into text. OpenAI listens when the
/// doctor allowed it and a key is stored; Apple, on this Mac, is the fallback.
enum AssistantVoiceEngine: Equatable, Sendable {
    case openAI, apple
}

@MainActor @Observable final class AssistantVoiceSession {
    enum State { case idle, preparing, listening, finishing }
    private(set) var state: State = .idle
    private(set) var preview = ""
    private(set) var message: String?
    /// The engine listening now, or the one being connected while preparing.
    private(set) var engine: AssistantVoiceEngine?
    /// True while a failed OpenAI connection hands the command to Apple.
    private(set) var isSwitching = false
    var isActive: Bool { state != .idle }
    static let maximumDuration: Duration = .seconds(60)
    /// Pause after the last recognized words that ends the turn and sends the
    /// request. Any new recognizer update restarts it; silence alone never sends.
    /// 2.5 s, calibrated with real speech: 1.5 s cut a pause to recall a name.
    static let endOfTurnSilence: Duration = .milliseconds(2_500)
    /// A command waits this long for OpenAI before listening with Apple instead.
    static let openAIConnectTimeout: Duration = .seconds(4)
    /// After the last audio is committed, OpenAI's final text replaces the
    /// streamed text. Without it in time, the streamed text is used.
    static let openAIFinalTimeout: Duration = .seconds(4)
    /// Audio kept while Apple starts after an OpenAI failure (about 20 s).
    static let maximumPendingChunks = 400
    private static weak var activeSession: AssistantVoiceSession?
    private static let clinicalSessions = NSHashTable<EncounterTranscriptionSession>.weakObjects()
    static func observeClinical(_ session: EncounterTranscriptionSession) { clinicalSessions.add(session) }
    static func suspendForClinicalCapture() {
        guard let activeSession else { return }
        activeSession.cancel()
        activeSession.message = AssistantVoiceIssue.occupied.localizedDescription
    }
    static var clinicalCaptureActive: Bool {
        clinicalSessions.allObjects.contains { $0.isRecording || $0.isStartingRecording || $0.isPaused }
    }

    typealias RecognizerFactory = (@escaping @MainActor @Sendable (AppleLiveTranscriptionEvent) -> Void) -> any AppleLiveTranscribing
    typealias RealtimeFactory = (@escaping @MainActor @Sendable (OpenAIRealtimeEvent) -> Void) -> OpenAIRealtimeTranscription
    private let capture: any AssistantMicrophoneCapturing
    private let factory: RecognizerFactory
    private let realtimeFactory: RealtimeFactory
    private let openAIKey: @MainActor () -> String?
    private let duration: Duration
    private let endOfTurn: Duration?
    private let connectTimeout: Duration
    private let finalTimeout: Duration
    private var recognizer: (any AppleLiveTranscribing)?
    private var realtime: OpenAIRealtimeTranscription?
    private var operation: Task<Void, Never>?
    private var switchTask: Task<Void, Never>?
    private var audioTask: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var turnTimer: Task<Void, Never>?
    private var generation = UUID()
    private var basePrompt = ""
    /// Words already recognized by OpenAI before it failed and Apple took over.
    private var carried = ""
    private var finalParts: [String] = []
    private var partial = ""
    private var itemOrder: [String] = []
    private var itemText: [String: String] = [:]
    private var position: Int64 = 0
    private var pending: [EncounterAudioChunk] = []
    private var onReady: ((String, Bool) -> Void)?
    private var permitted: (() -> Bool)?

    init(capture: any AssistantMicrophoneCapturing = AssistantMicrophoneCapture(),
         maximumDuration: Duration = AssistantVoiceSession.maximumDuration,
         endOfTurnSilence: Duration? = AssistantVoiceSession.endOfTurnSilence,
         openAIKey: @escaping @MainActor () -> String? = { AITextSettings.assistantVoiceOpenAIKey() },
         realtimeFactory: @escaping RealtimeFactory = { OpenAIRealtimeTranscription(eventHandler: $0) },
         openAIConnectTimeout: Duration = AssistantVoiceSession.openAIConnectTimeout,
         openAIFinalTimeout: Duration = AssistantVoiceSession.openAIFinalTimeout,
         factory: @escaping RecognizerFactory = { AppleLiveTranscription(eventHandler: $0) }) {
        self.capture = capture; self.factory = factory; self.realtimeFactory = realtimeFactory
        self.openAIKey = openAIKey; duration = maximumDuration; endOfTurn = endOfTurnSilence
        connectTimeout = openAIConnectTimeout; finalTimeout = openAIFinalTimeout
    }

    /// One discreet line for the panel: what is happening and who is listening.
    var statusLine: String {
        switch state {
        case .idle: return ""
        case .preparing:
            if isSwitching { return "A OpenAI não respondeu. Preparando a Apple neste Mac…" }
            return engine == .openAI ? "Conectando à OpenAI…" : "Preparando a voz…"
        case .listening:
            if isSwitching { return "A OpenAI falhou. Passando para a Apple neste Mac…" }
            return engine == .openAI
                ? "Ouvindo pela OpenAI. O pedido segue quando você parar de falar."
                : "Ouvindo pela Apple, neste Mac. O pedido segue quando você parar de falar."
        case .finishing: return "Concluindo o reconhecimento…"
        }
    }

    func start(basePrompt: String, permitted: @escaping () -> Bool, onReady: @escaping (String, Bool) -> Void) {
        guard !isActive else { return }
        guard Self.activeSession == nil, permitted() else { message = AssistantVoiceIssue.occupied.localizedDescription; return }
        guard capture.isAuthorized else { message = AssistantVoiceIssue.permission.localizedDescription; return }
        cancel()
        Self.activeSession = self
        let id = generation
        self.basePrompt = basePrompt; self.preview = basePrompt
        self.permitted = permitted; self.onReady = onReady
        state = .preparing; message = nil
        let key = openAIKey()
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                var listening = false
                if let key { listening = await self.connectOpenAI(key: key, id: id) }
                guard self.generation == id, !Task.isCancelled else { return }
                if !listening { try await self.startApple(id: id) }
                guard self.generation == id, !Task.isCancelled else { return }
                guard permitted() else { throw AssistantVoiceIssue.occupied }
                let stream = try self.capture.start()
                self.state = .listening
                self.audioTask = Task { [weak self] in
                    do {
                        for try await chunk in stream {
                            guard let self, self.generation == id, !Task.isCancelled else { return }
                            guard permitted() else { throw AssistantVoiceIssue.occupied }
                            try self.feed(chunk, id: id)
                        }
                    } catch { self?.fail(error, id: id) }
                }
                self.timer = Task { [weak self] in
                    do { try await Task.sleep(for: self?.duration ?? .seconds(60)) } catch { return }
                    guard let self, self.generation == id else { return }
                    self.finish(interpret: false)
                }
            } catch { self.fail(error, id: id) }
        }
    }

    func finish(interpret: Bool) {
        guard state == .listening else { return }
        let id = generation
        state = .finishing; timer?.cancel(); timer = nil; turnTimer?.cancel(); turnTimer = nil
        capture.stop()
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                await self.audioTask?.value
                await self.switchTask?.value
                guard self.generation == id, !Task.isCancelled else { return }
                if let realtime = self.realtime {
                    // A late or missing final keeps the streamed words: the
                    // command never waits on OpenAI beyond a few seconds.
                    do {
                        try await realtime.drainAndCommit()
                        try await realtime.waitForFinalTranscripts(timeout: self.finalTimeout)
                    } catch is CancellationError { return } catch {}
                } else if let recognizer = self.recognizer {
                    try await recognizer.finish()
                } else { throw AssistantVoiceIssue.failed }
                guard self.generation == id, !Task.isCancelled else { return }
                guard self.permitted?() == true else { throw AssistantVoiceIssue.occupied }
                let spoken = self.spoken(includingPartial: false)
                guard !spoken.isEmpty else { throw AssistantVoiceIssue.failed }
                let text = self.combine(spoken)
                guard text.count <= 4_000 else { throw AssistantVoiceIssue.tooLong }
                let ready = self.onReady
                self.cancel()
                if !interpret { self.message = "Limite de um minuto atingido. Revise o pedido e clique em Enviar." }
                ready?(text, interpret)
            } catch { self.fail(error, id: id) }
        }
    }

    func cancel() {
        generation = UUID()
        operation?.cancel(); operation = nil; switchTask?.cancel(); switchTask = nil
        timer?.cancel(); timer = nil; turnTimer?.cancel(); turnTimer = nil
        capture.stop(); audioTask?.cancel(); audioTask = nil
        realtime?.cancel(); realtime = nil
        let old = recognizer; recognizer = nil
        Task { await old?.cancel() }
        if Self.activeSession === self { Self.activeSession = nil }
        state = .idle; preview = ""; finalParts = []; partial = ""; itemOrder = []; itemText = [:]
        carried = ""; position = 0; pending = []; engine = nil; isSwitching = false
        basePrompt = ""; onReady = nil; permitted = nil; message = nil
    }

    /// Connects within a short deadline. False sends the command to Apple; a
    /// cancelled command throws nothing here and is stopped by its generation.
    private func connectOpenAI(key: String, id: UUID) async -> Bool {
        engine = .openAI
        let service = realtimeFactory { [weak self] event in self?.receive(event, id: id) }
        realtime = service
        let deadline = Task { [connectTimeout] in
            do { try await Task.sleep(for: connectTimeout) } catch { return }
            service.cancel()
        }
        defer { deadline.cancel() }
        do {
            try await service.connect(apiKey: key)
            guard generation == id else { service.cancel(); return false }
            return true
        } catch {
            service.cancel()
            if generation == id { realtime = nil }
            return false
        }
    }

    private func startApple(id: UUID) async throws {
        engine = .apple
        let recognizer = factory { [weak self] event in self?.receive(event, id: id) }
        self.recognizer = recognizer
        try await recognizer.start(locale: LocalTranscriptionService.portugueseBrazil)
        guard generation == id, !Task.isCancelled else { await recognizer.cancel(); throw CancellationError() }
    }

    private func feed(_ chunk: EncounterAudioChunk, id: UUID) throws {
        guard !isSwitching else {
            pending.append(chunk)
            guard pending.count <= Self.maximumPendingChunks else { throw AssistantVoiceIssue.failed }
            return
        }
        let timed = try EncounterAudioChunk(pcm16: chunk.pcm16, samplePosition: position,
            monotonicTime: chunk.monotonicTime, format: chunk.format, source: .microphone, level: chunk.level)
        if let realtime {
            do {
                try realtime.enqueue(try EncounterRealtimePCMConverter.convert(timed))
                position += Int64(timed.frameCount)
            } catch {
                switchToApple(id: id)
                pending.append(chunk)
            }
        } else if let recognizer {
            guard recognizer.enqueue(timed) else { throw AssistantVoiceIssue.failed }
            position += Int64(timed.frameCount)
        } else { throw AssistantVoiceIssue.failed }
    }

    /// OpenAI failed after connecting: keep its words, keep the microphone
    /// running and continue with Apple. If Apple cannot start, the words so
    /// far go to the field for review and nothing is sent.
    private func switchToApple(id: UUID) {
        guard realtime != nil, !isSwitching, state == .listening || state == .preparing else { return }
        isSwitching = true
        turnTimer?.cancel(); turnTimer = nil
        carried = spoken(includingPartial: false)
        realtime?.cancel(); realtime = nil
        itemOrder = []; itemText = [:]
        engine = .apple
        switchTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.startApple(id: id)
                guard self.generation == id else { return }
                self.isSwitching = false
                self.position = 0
                let queued = self.pending; self.pending = []
                for chunk in queued { try self.feed(chunk, id: id) }
                if !self.spoken(includingPartial: true).isEmpty { self.restartTurn(id: id) }
            } catch {
                guard self.generation == id else { return }
                self.endWithCarriedText(id: id)
            }
        }
    }

    private func endWithCarriedText(id: UUID) {
        let text = combine(carried)
        guard !carried.isEmpty, text.count <= 4_000, permitted?() == true else {
            fail(AssistantVoiceIssue.failed, id: id); return
        }
        let ready = onReady
        cancel()
        message = "A transcrição foi interrompida. Revise o pedido e clique em Enviar."
        ready?(text, false)
    }

    private func receive(_ event: OpenAIRealtimeEvent, id: UUID) {
        guard generation == id, isActive, realtime != nil, !isSwitching else { return }
        var words = ""
        switch event {
        case .connectionReady, .closed: return
        case let .partial(item, index, text):
            let key = "\(item):\(index)"
            if itemText[key] == nil { itemOrder.append(key) }
            itemText[key, default: ""] += text
            words = text
        case let .final(item, index, text):
            let key = "\(item):\(index)"
            if itemText[key] == nil { itemOrder.append(key) }
            itemText[key] = text
            words = text
        case .failed:
            // While finishing, the streamed words are already enough.
            if state != .finishing { switchToApple(id: id) }
            return
        }
        updated(words: words, id: id)
    }

    private func receive(_ event: AppleLiveTranscriptionEvent, id: UUID) {
        guard generation == id, isActive, realtime == nil else { return }
        let words: String
        switch event {
        case let .final(text, _, _): finalParts.append(text); words = text
        case let .partial(text): partial = text; words = text
        case let .failed(issue): fail(issue, id: id); return
        }
        if case .final = event { partial = "" }
        updated(words: words, id: id)
    }

    private func updated(words: String, id: UUID) {
        preview = combine(spoken(includingPartial: true))
        if preview.count > 4_000 { fail(AssistantVoiceIssue.tooLong, id: id); return }
        if !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { restartTurn(id: id) }
    }

    private func spoken(includingPartial: Bool) -> String {
        let current = realtime != nil
            ? itemOrder.compactMap { itemText[$0] }
            : finalParts + (includingPartial ? [partial] : [])
        return ([carried] + current).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Ends the turn after a pause that follows recognized words. The manual
    /// "Concluir e enviar" and "Cancelar" remain available and win over it.
    private func restartTurn(id: UUID) {
        guard let endOfTurn, state == .listening, !isSwitching else { return }
        turnTimer?.cancel()
        turnTimer = Task { [weak self] in
            do { try await Task.sleep(for: endOfTurn) } catch { return }
            guard let self, self.generation == id, self.state == .listening, !self.isSwitching else { return }
            self.finish(interpret: true)
        }
    }
    private func combine(_ text: String) -> String {
        [basePrompt, text].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    private func fail(_ error: any Error, id: UUID) {
        guard generation == id else { return }
        cancel(); message = error.localizedDescription
    }
}

/// One-time voice setup shared by Settings and the Home microphone. It asks
/// macOS for the microphone, installs the Portuguese recognizer if needed (the
/// fallback when OpenAI cannot listen) and only then turns on "Voz no
/// assistente". The task lives here, not in a view, so a system permission
/// prompt that closes a popover does not cancel it.
@MainActor @Observable final class AssistantVoicePreparation {
    static let consent = "Enquanto você fala, o áudio do comando é enviado à OpenAI (gpt-live-transcribe) para virar texto, sem arquivo de gravação. Sem chave guardada, com a opção \"Ouvir pela OpenAI\" desligada ou se a OpenAI falhar, o reconhecimento é feito neste Mac pela Apple. Quando você para de falar, o texto reconhecido é enviado à OpenAI para interpretar o pedido; você também pode concluir antes. Silêncio sem fala não envia pedido."
    private(set) var isPreparing = false
    private(set) var message: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// `listensWithOpenAI` is the consent given by the button under the
    /// consent text on Home; Settings has its own switch for it.
    func prepare(listensWithOpenAI: Bool = false, defaults: UserDefaults = .standard) {
        guard task == nil else { return }
        isPreparing = true
        message = "Preparando reconhecimento em português…"
        task = Task { @MainActor in
            defer { task = nil; isPreparing = false }
            let recognizer = AppleLiveTranscription { _ in }
            do {
                guard !AssistantVoiceSession.clinicalCaptureActive else { throw AssistantVoiceIssue.occupied }
                let granted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                    ? true : await AVCaptureDevice.requestAccess(for: .audio)
                try Task.checkCancellation()
                guard granted else { throw AssistantVoiceIssue.permission }
                try await recognizer.start(locale: LocalTranscriptionService.portugueseBrazil)
                await recognizer.cancel()
                try Task.checkCancellation()
                defaults.set(true, forKey: AITextSettings.assistantVoiceEnabledKey)
                if listensWithOpenAI { defaults.set(true, forKey: AITextSettings.assistantVoiceOpenAIEnabledKey) }
                message = "Voz preparada. Toque no microfone do Início ou em Falar, no assistente."
            } catch {
                await recognizer.cancel()
                message = error is CancellationError ? "Preparação cancelada." : error.localizedDescription
            }
        }
    }
    func cancel() { task?.cancel() }
}

struct AssistantVoiceSettingsView: View {
    @AppStorage(AITextSettings.assistantVoiceEnabledKey) private var enabled = false
    @AppStorage(AITextSettings.assistantVoiceOpenAIEnabledKey) private var listensWithOpenAI = false
    @State private var preparation = AssistantVoicePreparation()
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Voz no assistente", isOn: $enabled)
            Toggle("Ouvir pela OpenAI · gpt-live-transcribe (envia o áudio do comando)", isOn: $listensWithOpenAI)
                .disabled(!enabled)
            Text(AssistantVoicePreparation.consent)
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Preparar voz e autorizar microfone") { preparation.prepare() }.disabled(preparation.isPreparing)
                if preparation.isPreparing { ProgressView().controlSize(.small); Button("Cancelar") { preparation.cancel() } }
            }
            if let message = preparation.message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .onDisappear { preparation.cancel() }
        .onChange(of: enabled) { _, allowed in if !allowed { preparation.cancel() } }
    }
}
