// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AVFoundation
import Testing
@testable import OpenPEP

@Suite("Home microphone state")
struct HomeVoiceStateTests {
    private func state(text: Bool = true, assistant: Bool = true, voice: Bool = true,
                       authorization: AVAuthorizationStatus = .authorized,
                       occupied: Bool = false, preparing: Bool = false) -> HomeVoiceState {
        .resolve(allowsText: text, allowsAssistant: assistant, voiceEnabled: voice,
                 authorization: authorization, occupied: occupied, preparing: preparing)
    }

    @Test func assistantOffWinsOverEverything() {
        #expect(state(text: false, occupied: true, preparing: true) == .assistantOff)
        #expect(state(assistant: false, authorization: .denied) == .assistantOff)
    }

    @Test func preparationThenClinicalCaptureThenPermission() {
        #expect(state(authorization: .denied, occupied: true, preparing: true) == .preparing)
        #expect(state(authorization: .denied, occupied: true) == .occupied)
        #expect(state(authorization: .denied) == .blocked)
        #expect(state(authorization: .restricted) == .blocked)
    }

    @Test func readyOnlyWithVoiceOnAndMicrophoneAuthorized() {
        #expect(state() == .ready)
        #expect(state(voice: false) == .needsVoice)
        #expect(state(authorization: .notDetermined) == .needsVoice)
    }
}
