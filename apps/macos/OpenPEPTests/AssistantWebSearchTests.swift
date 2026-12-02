// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("ASSISTANT-003 general questions answered with a web search")
@MainActor
struct AssistantWebSearchTests {
    @Test func decoderAcceptsOnlyAnEmptyQuery() throws {
        #expect(try AssistantIntent.decode(#"{"action":"searchWeb","query":""}"#) == .searchWeb)
        #expect(throws: OpenAITextIssue.invalidResponse) {
            try AssistantIntent.decode(#"{"action":"searchWeb","query":"Ana Fictícia"}"#)
        }
    }

    @Test func webQuestionSendsOnlyTheTypedTextAndHasNoPatient() async throws {
        let session = AssistantSession()
        session.prompt = "Qual a diretriz atual para hipertensão?"
        session.submit(interpret: { _ in .searchWeb }, resolve: { _ in
            Issue.record("A web question resolves no patient"); return .resolve("", in: [])
        }, navigate: { _, _ in }, context: .init(patientID: "pt_screen", patientName: "Rafael Fictício"))
        while session.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.message == AssistantIssue.webSearchOff.localizedDescription && session.webAnswer == nil)

        var sent: [String] = []
        session.prompt = "Qual a diretriz atual para hipertensão?"
        session.submit(interpret: { _ in .searchWeb }, resolve: { _ in .resolve("", in: []) },
            navigate: { _, _ in }, searchWeb: { question, _ in
                sent.append(question)
                return AssistantWebAnswer(.init(text: "Meta abaixo de 130/80 mmHg ([sbc.org](https://sbc.org/diretriz)).",
                    model: "synthetic", responseID: "synthetic",
                    citations: [.init(url: URL(string: "https://sbc.org/diretriz")!, title: "Diretriz sintética")]),
                    promptVersion: "synthetic")
            }, context: .init(patientID: "pt_screen", patientName: "Rafael Fictício"))
        while session.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(sent == ["Qual a diretriz atual para hipertensão?"])
        #expect(session.webAnswer?.citations.count == 1)
        #expect(session.answerPatientID == nil && session.noteLine == nil && !session.isSearchingWeb)
        session.prompt = "Outra"
        session.submit(interpret: { _ in .unsupported }, resolve: { _ in .resolve("", in: []) }, navigate: { _, _ in })
        while session.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.webAnswer == nil && session.turns.last?.web?.citations.first?.host == "sbc.org")
    }

    @Test func onlyCitedPagesStayLinks() throws {
        let answer = AssistantWebAnswer(.init(text: "Dose usual ([bula](https://anvisa.gov.br/bula)); ver [outro](https://example.invalid/x).",
            model: "synthetic", responseID: "synthetic",
            citations: [.init(url: URL(string: "https://anvisa.gov.br/bula")!, title: "Bula")]), promptVersion: "synthetic")
        let paragraph = try #require(answer.paragraphs.first)
        let links = paragraph.runs.compactMap { run in run.link.map { (String(paragraph[run.range].characters), $0.absoluteString) } }
        #expect(links.map(\.0) == ["bula"] && links.map(\.1) == ["https://anvisa.gov.br/bula"])
        #expect(String(paragraph.characters) == "Dose usual (bula); ver outro.")
    }

    @Test func webSearchIsOnUnlessTurnedOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "openpep.tests.web-search.\(UUID().uuidString)"))
        #expect(AITextSettings.assistantWebSearchEnabled(defaults))
        defaults.set(false, forKey: AITextSettings.assistantWebSearchKey)
        #expect(!AITextSettings.assistantWebSearchEnabled(defaults))
    }
}
