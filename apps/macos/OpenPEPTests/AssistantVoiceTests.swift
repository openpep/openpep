// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import OpenPEP

// Run in the assistant host: clinical capture suites intentionally preempt the
// process-wide microphone owner, so they must not run alongside these scenarios.
@Suite("ASSISTANT-002 ephemeral command voice", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["OPENPEP_ASSISTANT_UI_TESTS"] == "1"))
@MainActor struct AssistantVoiceTests {
    @Test func explicitFinishSubmitsRecognizedWords() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let voice = make(mic, recognizer)
        var ready: [(String, Bool)] = []
        voice.start(basePrompt: "Busque", permitted: { true }) { ready.append(($0, $1)) }
        try await until { voice.state == .listening }
        recognizer.emit?(.partial(text: "Ana"))
        #expect(voice.preview == "Busque Ana" && ready.isEmpty)
        recognizer.emit?(.final(text: "Ana", startSeconds: 0, endSeconds: 1))
        recognizer.finalOnFinish = "Fictícia"
        mic.continuation?.yield(try chunk())
        voice.finish(interpret: true)
        try await until { !voice.isActive }
        #expect(ready.count == 1 && ready.first?.0 == "Busque Ana Fictícia" && ready.first?.1 == true)
        #expect(mic.stops > 0 && recognizer.chunks.count == 1)
        #expect(recognizer.chunks.first?.samplePosition == 0)
    }

    @Test func limitOnlyPreparesText() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let voice = make(mic, recognizer, duration: .milliseconds(40))
        var ready: [(String, Bool)] = []
        voice.start(basePrompt: "", permitted: { true }) { ready.append(($0, $1)) }
        try await until { voice.state == .listening }
        recognizer.finalOnFinish = "Abra Ana Fictícia"
        try await until { !voice.isActive }
        #expect(ready.count == 1 && ready.first?.1 == false)
        #expect(voice.message?.contains("Limite") == true)
    }

    @Test func cancelDuringPreparationNeverStartsMicrophone() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        recognizer.holdStart = true
        let voice = make(mic, recognizer)
        var sent = false
        voice.start(basePrompt: "Texto anterior", permitted: { true }) { _, _ in sent = true }
        try await until { recognizer.startContinuation != nil }
        voice.cancel()
        recognizer.startContinuation?.resume(); recognizer.startContinuation = nil
        try await until { recognizer.startReturned }
        #expect(!voice.isActive && voice.preview.isEmpty && mic.starts == 0 && !sent)
        recognizer.emit?(.final(text: "retorno tardio", startSeconds: 0, endSeconds: 1))
        #expect(voice.preview.isEmpty && !sent)
    }

    @Test func rejectsPermissionAndOccupationAndRechecksAfterPreparation() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let voice = make(mic, recognizer)
        mic.isAuthorized = false
        voice.start(basePrompt: "", permitted: { true }) { _, _ in Issue.record("must not submit") }
        #expect(voice.message == AssistantVoiceIssue.permission.localizedDescription && mic.starts == 0)
        mic.isAuthorized = true
        voice.start(basePrompt: "", permitted: { false }) { _, _ in Issue.record("must not submit") }
        #expect(voice.message == AssistantVoiceIssue.occupied.localizedDescription && mic.starts == 0)
        recognizer.holdStart = true
        var allowed = true
        voice.start(basePrompt: "", permitted: { allowed }) { _, _ in Issue.record("must not submit") }
        try await until { recognizer.startContinuation != nil }
        allowed = false
        recognizer.startContinuation?.resume(); recognizer.startContinuation = nil
        try await until { !voice.isActive }
        #expect(mic.starts == 0 && voice.message == AssistantVoiceIssue.occupied.localizedDescription)
    }

    @Test func recognitionAndQueueFailureStopCaptureWithoutSubmitting() async throws {
        for queueFailure in [false, true] {
            let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
            let voice = make(mic, recognizer)
            voice.start(basePrompt: "", permitted: { true }) { _, _ in Issue.record("must not submit") }
            try await until { voice.state == .listening }
            if queueFailure {
                recognizer.acceptsChunks = false
                mic.continuation?.yield(try chunk())
            } else { recognizer.emit?(.failed(.engineFailure)) }
            try await until { !voice.isActive }
            #expect(mic.stops > 0 && voice.message != nil)
        }
    }

    @Test func otherWindowCannotStartUntilCancellationReleasesCapture() async throws {
        let firstMic = SyntheticAssistantMicrophone(), otherMic = SyntheticAssistantMicrophone()
        let first = make(firstMic, SyntheticAssistantRecognizer()), other = make(otherMic, SyntheticAssistantRecognizer())
        first.start(basePrompt: "", permitted: { true }) { _, _ in }
        try await until { first.state == .listening }
        other.start(basePrompt: "", permitted: { true }) { _, _ in }
        #expect(otherMic.starts == 0 && other.message != nil)
        first.cancel()
        other.start(basePrompt: "", permitted: { true }) { _, _ in }
        try await until { other.state == .listening }
        other.cancel()
        #expect(otherMic.starts == 1 && firstMic.stops > 0)
    }

    @Test func clinicalCaptureReleasesAssistantBeforeRequestingMicrophone() async throws {
        let mic = SyntheticAssistantMicrophone()
        let voice = make(mic, SyntheticAssistantRecognizer())
        voice.start(basePrompt: "", permitted: { true }) { _, _ in Issue.record("must not submit") }
        try await until { voice.state == .listening }
        let clinical = PriorityClinicalMicrophone {
            #expect(!voice.isActive && mic.continuation == nil)
            #expect(AssistantVoiceSession.clinicalCaptureActive)
        }
        let session = EncounterTranscriptionSession(microphone: EncounterMicrophoneRecordingModel(capture: clinical))
        defer { session.shutdown(); voice.cancel() }
        let url = FileManager.default.temporaryDirectory.appending(path: "assistant-priority-\(UUID().uuidString).m4a")
        #expect(session.prepare(binding: .init(vaultURL: url.deletingLastPathComponent(),
            vaultID: "vlt_synthetic", patientID: "pt_synthetic", encounterID: "enc_synthetic",
            patientName: "Paciente Sintético"), onPersist: { _, _, _ in }))
        await session.startRecording(at: url, consent: true)
        #expect(clinical.requested)
        #expect(voice.message == AssistantVoiceIssue.occupied.localizedDescription)
    }

    @Test func pauseAfterSpeechEndsTheTurnAndSubmits() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let voice = make(mic, recognizer, endOfTurn: .milliseconds(60))
        var ready: [(String, Bool)] = []
        voice.start(basePrompt: "Busque", permitted: { true }) { ready.append(($0, $1)) }
        try await until { voice.state == .listening }
        recognizer.emit?(.final(text: "Ana Fictícia", startSeconds: 0, endSeconds: 1))
        try await until { !voice.isActive }
        #expect(ready.count == 1 && ready.first?.0 == "Busque Ana Fictícia" && ready.first?.1 == true)
        #expect(mic.stops > 0)
    }

    @Test func newWordsPostponeTheEndOfTurn() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let voice = make(mic, recognizer, endOfTurn: .milliseconds(400))
        var ready: [(String, Bool)] = []
        voice.start(basePrompt: "", permitted: { true }) { ready.append(($0, $1)) }
        try await until { voice.state == .listening }
        for words in ["Abra", "Abra o histórico", "Abra o histórico da"] {
            recognizer.emit?(.partial(text: words))
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(voice.state == .listening && ready.isEmpty)
        recognizer.emit?(.final(text: "Abra o histórico da Ana", startSeconds: 0, endSeconds: 2))
        try await until { !voice.isActive }
        #expect(ready.count == 1 && ready.first?.0 == "Abra o histórico da Ana")
    }

    @Test func silenceWithoutSpeechNeverSubmits() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let voice = make(mic, recognizer, endOfTurn: .milliseconds(30))
        voice.start(basePrompt: "Texto digitado", permitted: { true }) { _, _ in Issue.record("must not submit") }
        try await until { voice.state == .listening }
        recognizer.emit?(.partial(text: " "))
        mic.continuation?.yield(try chunk())
        try await Task.sleep(for: .milliseconds(200))
        #expect(voice.state == .listening)
        voice.cancel()
    }

    @Test func manualFinishAndCancelWinOverTheTimer() async throws {
        for cancels in [false, true] {
            let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
            let voice = make(mic, recognizer, endOfTurn: .milliseconds(150))
            var ready: [(String, Bool)] = []
            voice.start(basePrompt: "", permitted: { true }) { ready.append(($0, $1)) }
            try await until { voice.state == .listening }
            recognizer.emit?(.final(text: "Ana", startSeconds: 0, endSeconds: 1))
            if cancels { voice.cancel() } else { voice.finish(interpret: true) }
            try await until { !voice.isActive }
            try await Task.sleep(for: .milliseconds(300))
            #expect(ready.count == (cancels ? 0 : 1))
        }
    }

    @Test func homeMicrophoneOpensPanelListeningWithTypedText() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.orderFront(nil)
        let controller = AssistantPanelController(voice: make(mic, recognizer, endOfTurn: .milliseconds(60)))
        controller.owner = window
        defer { controller.close(restoreFocus: false); window.orderOut(nil) }
        var submitted: [String] = []
        controller.show(initialPrompt: "Busque", startVoice: true,
                        submit: { submitted.append(controller.session.prompt) })
        try await until { controller.voice.state == .listening }
        #expect(controller.isPresented && submitted.isEmpty && controller.voice.preview == "Busque")
        recognizer.emit?(.final(text: "Ana Fictícia", startSeconds: 0, endSeconds: 1))
        try await until { !submitted.isEmpty }
        #expect(submitted == ["Busque Ana Fictícia"])
    }

    /// Reproduces the Home microphone opening the side panel in a real split-view window.
    /// The inspector's content must settle its size instead of re-invalidating constraints.
    @Test func sidePanelOpenedListeningSettlesItsLayout() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let controller = AssistantPanelController(voice: make(mic, recognizer, endOfTurn: .seconds(5)))
        let suite = "assistant-inspector-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for key in [AITextSettings.enabledKey, AITextSettings.assistantEnabledKey, AITextSettings.assistantVoiceEnabledKey] {
            defaults.set(true, forKey: key)
        }
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 620),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = NSHostingController(rootView: InspectorHost(controller: controller)
            .defaultAppStorage(defaults))
        window.makeKeyAndOrderFront(nil)
        controller.owner = window
        defer { controller.close(restoreFocus: false); window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(200))

        controller.show(initialPrompt: "Busque", startVoice: true, submit: {})
        try await until { controller.voice.state == .listening }
        for words in ["Ana", "Ana Fictícia", "Ana Fictícia de quarenta e um anos e retorno de azia noturna"] {
            recognizer.emit?(.partial(text: words))
            try await Task.sleep(for: .milliseconds(80))
            window.layoutIfNeeded()
        }
        window.setContentSize(NSSize(width: 840, height: 560))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        #expect(controller.isPresented && controller.voice.isActive)
    }

    @Test func anAnswerGrowingInTheSidePanelSettlesItsLayout() async throws {
        let controller = AssistantPanelController()
        let suite = "assistant-streaming-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for key in [AITextSettings.enabledKey, AITextSettings.assistantEnabledKey] { defaults.set(true, forKey: key) }
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 620),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = NSHostingController(rootView: InspectorHost(controller: controller)
            .defaultAppStorage(defaults))
        window.makeKeyAndOrderFront(nil)
        controller.owner = window
        defer { controller.session.cancel(); controller.close(restoreFocus: false); window.orderOut(nil) }
        controller.show(submit: {})
        let record = PatientRecord(schema: "openpep/patient@1", patientID: "pat_sintetico_a", status: .active,
            fullName: "Ana Fictícia", preferredName: nil, birthDate: "2000-01-01", contacts: [], identifiers: [], alerts: [],
            createdAt: "2026-09-09T00:00:00Z", updatedAt: "2026-09-09T00:00:00Z", archivedAt: nil, extensions: [:])
        let ana = PatientSummary(patientID: "pat_sintetico_a", url: URL(fileURLWithPath: "/synthetic/a"),
                                 record: record, rawAssets: [], encounters: [])
        let line = "Pressão arterial 130/85 mmHg em consulta sintética, sem queixas novas [F1].\n"
        controller.session.prompt = "Resuma Ana Fictícia"
        controller.session.submit(interpret: { _ in .askPatient("Ana Fictícia") },
            resolve: { _ in .init(patients: [ana], approximate: false) }, navigate: { _, _ in },
            answer: { _, _, progress in
                for count in 1...40 {
                    await progress(String(repeating: line, count: count))
                    try await Task.sleep(for: .milliseconds(15))
                    window.layoutIfNeeded()
                }
                try await Task.sleep(for: .seconds(30)); return syntheticAssistantAnswer()
            })
        try await until { controller.session.streamingText?.count ?? 0 >= line.count * 40 }
        window.setContentSize(NSSize(width: 840, height: 560))
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        #expect(controller.isPresented && controller.session.isBusy)
    }

    private struct InspectorHost: View {
        let controller: AssistantPanelController
        var body: some View {
            // Same arrangement as ContentView: a fixed-width band beside the detail column.
            NavigationSplitView { Text("Navegação sintética") } detail: {
                Text("Nota sintética").frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .trailing, spacing: 0) {
                        if controller.isPresented {
                            HStack(spacing: 0) {
                                Divider()
                                AssistantView(session: controller.session, voice: controller.voice,
                                              contextLabel: "Ana Fictícia", focusRequest: controller.focusRequest,
                                              startVoice: {}, submit: {}, close: { controller.close() }, settings: {})
                                    .frame(width: 360)
                            }
                        }
                    }
            }
            .frame(minWidth: 820, minHeight: 560)
        }
    }

    @Test func changingPatientStopsDictationBeforeItReachesTheOtherPatient() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let controller = AssistantPanelController(voice: make(mic, recognizer, endOfTurn: .milliseconds(60)))
        defer { controller.close(restoreFocus: false) }
        controller.setContext(patientID: "pat_sintetico_a")
        var submitted: [String] = []
        controller.show(startVoice: true, submit: { submitted.append(controller.session.prompt) })
        try await until { controller.voice.state == .listening }
        controller.setContext(patientID: "pat_sintetico_b")
        #expect(!controller.voice.isActive)
        recognizer.emit?(.final(text: "Ana Fictícia", startSeconds: 0, endSeconds: 1))
        try await Task.sleep(for: .milliseconds(300))
        #expect(submitted.isEmpty)
        #expect(controller.session.prompt.isEmpty)
    }

    // MARK: OpenAI listening, with Apple as the fallback

    @Test func openAIListensAndItsFinalTextIsSent() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let socket = SyntheticVoiceSocket(), sockets = SyntheticVoiceSockets(socket)
        socket.transcriptOnCommit = "Abra o histórico da Ana Fictícia."
        let voice = makeOpenAI(mic, recognizer, sockets, endOfTurn: .milliseconds(150))
        var ready: [(String, Bool)] = []
        voice.start(basePrompt: "", permitted: { true }) { ready.append(($0, $1)) }
        try await until { voice.state == .listening }
        #expect(voice.engine == .openAI && voice.statusLine.contains("OpenAI"))
        mic.continuation?.yield(try chunk(samples: 4_800))
        try await until { socket.sentTypes.contains("input_audio_buffer.append") }
        socket.emit(delta: "Abra o histórico ")
        socket.emit(delta: "da Ana")
        try await until { voice.preview == "Abra o histórico da Ana" }
        #expect(ready.isEmpty)
        try await until { !voice.isActive }
        #expect(ready.count == 1 && ready.first?.0 == "Abra o histórico da Ana Fictícia." && ready.first?.1 == true)
        #expect(socket.sentTypes.contains("input_audio_buffer.commit") && socket.closed)
        #expect(recognizer.starts == 0 && mic.stops > 0 && sockets.connects == 1)
    }

    @Test func deltasPostponeTheEndOfTurnAndAMissingFinalKeepsTheStreamedText() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let socket = SyntheticVoiceSocket(), sockets = SyntheticVoiceSockets(socket)
        let voice = makeOpenAI(mic, recognizer, sockets, endOfTurn: .milliseconds(400))
        var ready: [(String, Bool)] = []
        voice.start(basePrompt: "Busque", permitted: { true }) { ready.append(($0, $1)) }
        try await until { voice.state == .listening }
        mic.continuation?.yield(try chunk(samples: 4_800))
        for words in ["Ana ", "Fictícia ", "de quarenta anos"] {
            socket.emit(delta: words)
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(voice.state == .listening && ready.isEmpty)
        try await until { !voice.isActive }
        #expect(ready.count == 1 && ready.first?.0 == "Busque Ana Fictícia de quarenta anos" && ready.first?.1 == true)
    }

    @Test func failureBeforeSpeechListensWithApple() async throws {
        for holdsAcknowledgement in [false, true] {
            let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
            let socket = SyntheticVoiceSocket(acknowledgement: holdsAcknowledgement ? nil
                : #"{"type":"error","error":{"code":"insufficient_quota"}}"#)
            let voice = makeOpenAI(mic, recognizer, SyntheticVoiceSockets(socket), endOfTurn: .milliseconds(60))
            var ready: [(String, Bool)] = []
            voice.start(basePrompt: "", permitted: { true }) { ready.append(($0, $1)) }
            try await until { voice.state == .listening }
            #expect(voice.engine == .apple && voice.statusLine.contains("Apple") && socket.closed)
            #expect(recognizer.starts == 1 && !socket.sentTypes.contains("input_audio_buffer.append"))
            mic.continuation?.yield(try chunk(samples: 4_800))
            try await until { recognizer.chunks.count == 1 }
            recognizer.emit?(.final(text: "Abra Ana Fictícia", startSeconds: 0, endSeconds: 1))
            try await until { !voice.isActive }
            #expect(ready.count == 1 && ready.first?.0 == "Abra Ana Fictícia")
        }
    }

    @Test func dropInTheMiddleKeepsTheWordsAndContinuesWithApple() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let socket = SyntheticVoiceSocket(), sockets = SyntheticVoiceSockets(socket)
        let voice = makeOpenAI(mic, recognizer, sockets, endOfTurn: .milliseconds(400))
        var ready: [(String, Bool)] = []
        voice.start(basePrompt: "", permitted: { true }) { ready.append(($0, $1)) }
        try await until { voice.state == .listening }
        mic.continuation?.yield(try chunk(samples: 4_800))
        socket.emit(delta: "Abra o histórico")
        try await until { voice.preview == "Abra o histórico" }
        recognizer.holdStart = true
        socket.drop()
        try await until { recognizer.startContinuation != nil }
        #expect(voice.isSwitching && voice.state == .listening && voice.preview == "Abra o histórico")
        // Audio spoken while Apple starts is kept, and the pause timer waits for Apple.
        mic.continuation?.yield(try chunk(samples: 2_400))
        try await Task.sleep(for: .milliseconds(600))
        #expect(ready.isEmpty && recognizer.chunks.isEmpty)
        recognizer.startContinuation?.resume(); recognizer.startContinuation = nil
        try await until { !voice.isSwitching && recognizer.chunks.count == 1 }
        #expect(voice.engine == .apple && recognizer.chunks.first?.samplePosition == 0)
        recognizer.emit?(.final(text: "da Ana Fictícia", startSeconds: 0, endSeconds: 1))
        #expect(voice.preview == "Abra o histórico da Ana Fictícia")
        try await until { !voice.isActive }
        #expect(ready.count == 1 && ready.first?.0 == "Abra o histórico da Ana Fictícia" && ready.first?.1 == true)
        #expect(sockets.connects == 1 && mic.starts == 1)
    }

    @Test func dropWithoutAppleLeavesTheWordsForReviewWithoutSending() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        recognizer.failsStart = true
        let socket = SyntheticVoiceSocket()
        let voice = makeOpenAI(mic, recognizer, SyntheticVoiceSockets(socket), endOfTurn: .milliseconds(60))
        var ready: [(String, Bool)] = []
        voice.start(basePrompt: "", permitted: { true }) { ready.append(($0, $1)) }
        try await until { voice.state == .listening }
        mic.continuation?.yield(try chunk(samples: 4_800))
        socket.emit(delta: "Abra o histórico")
        try await until { voice.preview == "Abra o histórico" }
        socket.drop()
        try await until { !voice.isActive }
        #expect(ready.count == 1 && ready.first?.0 == "Abra o histórico" && ready.first?.1 == false)
        #expect(voice.message?.contains("interrompida") == true && mic.stops > 0)
    }

    @Test func withoutConsentTheAudioNeverReachesOpenAI() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let sockets = SyntheticVoiceSockets(SyntheticVoiceSocket())
        let voice = AssistantVoiceSession(capture: mic, endOfTurnSilence: .milliseconds(60), openAIKey: { nil },
            realtimeFactory: { sockets.service(eventHandler: $0) }, factory: { recognizer.emit = $0; return recognizer })
        var ready: [String] = []
        voice.start(basePrompt: "", permitted: { true }) { text, _ in ready.append(text) }
        try await until { voice.state == .listening }
        #expect(voice.engine == .apple && sockets.connects == 0 && sockets.services == 0)
        recognizer.emit?(.final(text: "Ana Fictícia", startSeconds: 0, endSeconds: 1))
        try await until { !voice.isActive }
        #expect(ready == ["Ana Fictícia"])

        let suite = "assistant-voice-consent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: AITextSettings.liveTranscriptionEnabledKey)
        // Consultation audio consent does not extend to voice commands.
        #expect(AITextSettings.assistantVoiceOpenAIKey(defaults: defaults) == nil)
    }

    @Test func cancelWhileConnectingNeverStartsAppleOrTheMicrophone() async throws {
        let mic = SyntheticAssistantMicrophone(), recognizer = SyntheticAssistantRecognizer()
        let socket = SyntheticVoiceSocket(acknowledgement: nil)
        let voice = makeOpenAI(mic, recognizer, SyntheticVoiceSockets(socket), connectTimeout: .seconds(5))
        voice.start(basePrompt: "", permitted: { true }) { _, _ in Issue.record("must not submit") }
        try await until { socket.sentTypes.contains("session.update") }
        #expect(voice.statusLine.contains("OpenAI"))
        voice.cancel()
        try await Task.sleep(for: .milliseconds(200))
        #expect(socket.closed && recognizer.starts == 0 && mic.starts == 0 && !voice.isActive)
    }

    private func makeOpenAI(_ mic: SyntheticAssistantMicrophone, _ recognizer: SyntheticAssistantRecognizer,
                            _ sockets: SyntheticVoiceSockets, endOfTurn: Duration? = nil,
                            connectTimeout: Duration = .milliseconds(150)) -> AssistantVoiceSession {
        AssistantVoiceSession(capture: mic, endOfTurnSilence: endOfTurn, openAIKey: { "sk-synthetic-never-sent" },
            realtimeFactory: { sockets.service(eventHandler: $0) },
            openAIConnectTimeout: connectTimeout, openAIFinalTimeout: .milliseconds(300),
            factory: { recognizer.emit = $0; return recognizer })
    }
    private func chunk(samples: Int) throws -> EncounterAudioChunk {
        try EncounterAudioChunk(pcm16: Data(repeating: 0, count: samples * 2), samplePosition: 0, monotonicTime: 1,
                                format: .pcm16Mono24k, source: .microphone, level: 0)
    }

    private func make(_ mic: SyntheticAssistantMicrophone, _ recognizer: SyntheticAssistantRecognizer,
                      duration: Duration = .seconds(60), endOfTurn: Duration? = nil) -> AssistantVoiceSession {
        AssistantVoiceSession(capture: mic, maximumDuration: duration, endOfTurnSilence: endOfTurn, openAIKey: { nil },
                              factory: { recognizer.emit = $0; return recognizer })
    }
    private func chunk() throws -> EncounterAudioChunk {
        try EncounterAudioChunk(pcm16: Data([0, 0, 1, 0]), samplePosition: 0, monotonicTime: 1,
                                format: .pcm16Mono24k, source: .microphone, level: 0)
    }
    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }
}

@MainActor private final class SyntheticAssistantMicrophone: AssistantMicrophoneCapturing {
    var isAuthorized = true
    var starts = 0, stops = 0
    var continuation: AsyncThrowingStream<EncounterAudioChunk, any Error>.Continuation?
    func start() throws -> AsyncThrowingStream<EncounterAudioChunk, any Error> {
        starts += 1
        let pair = AsyncThrowingStream<EncounterAudioChunk, any Error>.makeStream()
        continuation = pair.continuation
        return pair.stream
    }
    func stop() { stops += 1; continuation?.finish(); continuation = nil }
}
@MainActor private final class SyntheticAssistantRecognizer: AppleLiveTranscribing {
    var emit: (@MainActor @Sendable (AppleLiveTranscriptionEvent) -> Void)?
    var chunks: [EncounterAudioChunk] = []
    var acceptsChunks = true
    var holdStart = false, startReturned = false
    var startContinuation: CheckedContinuation<Void, Never>?
    var finalOnFinish: String?
    var starts = 0, failsStart = false
    func start(locale: Locale) async throws {
        starts += 1
        if holdStart { await withCheckedContinuation { startContinuation = $0 } }
        startReturned = true
        if failsStart { throw LocalTranscriptionIssue.engineFailure }
    }
    func enqueue(_ chunk: EncounterAudioChunk) -> Bool { chunks.append(chunk); return acceptsChunks }
    func finish() async throws {
        if let finalOnFinish { emit?(.final(text: finalOnFinish, startSeconds: 1, endSeconds: 2)) }
    }
    func cancel() async {}
}

/// A synthetic OpenAI transcription socket: nothing leaves the test process.
@MainActor private final class SyntheticVoiceSocket: OpenAIRealtimeSocket {
    private var incoming: [Data]
    private var continuation: CheckedContinuation<Data, Error>?
    private(set) var sent: [Data] = []
    private(set) var closed = false
    private var deltas = 0
    private var dropped = false
    /// Final text answered to a commit; nil never answers it.
    var transcriptOnCommit: String?

    /// nil holds the session acknowledgement until the socket is closed.
    init(acknowledgement: String? = #"{"type":"session.updated","session":{"type":"transcription"}}"#) {
        incoming = acknowledgement.map { [Data($0.utf8)] } ?? []
    }
    var sentTypes: [String] {
        sent.compactMap { (try? JSONSerialization.jsonObject(with: $0) as? [String: Any])?["type"] as? String }
    }
    func send(_ data: Data) async throws {
        sent.append(data)
        if sentTypes.last == "input_audio_buffer.commit", let transcriptOnCommit {
            let text = String(data: try JSONSerialization.data(withJSONObject: [transcriptOnCommit]), encoding: .utf8)!
            emit(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_1","content_index":0,"transcript":\#(text.dropFirst().dropLast())}"#)
        }
    }
    func receive() async throws -> Data {
        if !incoming.isEmpty { return incoming.removeFirst() }
        if dropped { throw URLError(.networkConnectionLost) }
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func close() {
        closed = true
        let pending = continuation; continuation = nil
        pending?.resume(throwing: CancellationError())
    }
    func emit(delta: String) {
        deltas += 1
        let text = String(data: try! JSONSerialization.data(withJSONObject: [delta]), encoding: .utf8)!
        emit(#"{"type":"conversation.item.input_audio_transcription.delta","event_id":"evt_\#(deltas)","item_id":"item_1","content_index":0,"delta":\#(text.dropFirst().dropLast())}"#)
    }
    /// The network goes away in the middle of the command.
    func drop() {
        dropped = true
        let pending = continuation; continuation = nil
        pending?.resume(throwing: URLError(.networkConnectionLost))
    }
    private func emit(_ event: String) {
        if let pending = continuation { continuation = nil; pending.resume(returning: Data(event.utf8)) }
        else { incoming.append(Data(event.utf8)) }
    }
}

@MainActor private final class SyntheticVoiceSockets: OpenAIRealtimeSocketFactory {
    let socket: SyntheticVoiceSocket
    private(set) var connects = 0, services = 0
    init(_ socket: SyntheticVoiceSocket) { self.socket = socket }
    func connect(apiKey: String) throws -> any OpenAIRealtimeSocket { connects += 1; return socket }
    func service(eventHandler: @escaping @MainActor @Sendable (OpenAIRealtimeEvent) -> Void) -> OpenAIRealtimeTranscription {
        services += 1
        return OpenAIRealtimeTranscription(socketFactory: self, eventHandler: eventHandler)
    }
}

@MainActor private final class PriorityClinicalMicrophone: EncounterMicrophoneCapturing {
    var requested = false
    let onRequest: () -> Void
    init(onRequest: @escaping () -> Void) { self.onRequest = onRequest }
    func requestAccess() async -> Bool { requested = true; onRequest(); return false }
    func startRecording(at url: URL, maximumDuration: TimeInterval,
                        eventHandler: @escaping @Sendable (EncounterMicrophoneCaptureEvent) -> Void) throws {
        Issue.record("Synthetic permission was denied; capture must not start")
    }
    func stopRecording() {}
}
