// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("ASSISTANT-004 consultation in progress sent with a question")
struct AssistantLiveConsultationTests {
    @Test func emptyConsultationSendsNothing() {
        #expect(AssistantLiveConsultation(patientID: "pt_x", notes: " ", summary: "\n", transcript: "", through: Date()) == nil)
    }

    @Test func oldestTranscriptLeavesFirst() throws {
        let transcript = "INICIO " + String(repeating: "fala ", count: 200) + "FIM"
        let live = try #require(AssistantLiveConsultation(patientID: "pt_x", notes: "Nota do médico.",
            summary: "Resumo sintético.", transcript: transcript, through: Date()))
        let whole = try #require(live.input(maximumCharacters: 10_000))
        #expect(whole.hasSuffix(transcript) && whole.contains("Nota do médico.") && whole.contains("Resumo sintético."))
        let cut = try #require(live.input(maximumCharacters: 400))
        #expect(cut.count <= 400 && cut.hasSuffix("FIM") && !cut.contains("INICIO"))
        #expect(cut.contains("Nota do médico.") && cut.contains("início da transcrição omitido"))
        #expect(live.input(maximumCharacters: 20) == nil)
    }

    @Test func consultationIsSentUnlessTurnedOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "openpep.tests.live-consultation.\(UUID().uuidString)"))
        #expect(AITextSettings.assistantLiveConsultationEnabled(defaults))
        defaults.set(false, forKey: AITextSettings.assistantLiveConsultationKey)
        #expect(!AITextSettings.assistantLiveConsultationEnabled(defaults))
    }
}
