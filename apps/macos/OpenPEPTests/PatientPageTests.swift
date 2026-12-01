// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import Testing
@testable import OpenPEP

@MainActor struct PatientPageTests {
    private func phone(_ value: String) -> PatientContact {
        PatientContact(type: .phone, value: value, authorizedForCare: true)
    }

    @Test("WhatsApp opens wa.me only for numbers with a country code, with nothing pre-filled")
    func whatsAppChatURL() {
        #expect(WhatsAppShare.chatURL(for: phone("+1 202-555-0102"))?.absoluteString == "https://wa.me/12025550102")
        #expect(WhatsAppShare.chatURL(for: phone("(11) 90000-0102")) == nil)
        #expect(WhatsAppShare.chatURL(for: phone("+0 11 90000-0102")) == nil)
        #expect(WhatsAppShare.chatURL(for: PatientContact(type: .email, value: "paciente@example.invalid",
                                                          authorizedForCare: true)) == nil)
    }

    @Test("the photo placeholder shows the first and last initials")
    func initials() {
        #expect(PatientPageView<EmptyView>.initials(of: "Rafael Pires") == "RP")
        #expect(PatientPageView<EmptyView>.initials(of: "lívia de souza monteiro") == "LM")
        #expect(PatientPageView<EmptyView>.initials(of: "Ana") == "A")
        #expect(PatientPageView<EmptyView>.initials(of: "  ") == "")
    }
}
