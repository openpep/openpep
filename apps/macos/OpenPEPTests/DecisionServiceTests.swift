// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("AI-DECISION-001 decision model clients")
struct DecisionServiceTests {
    static let questions: [DecisionQuestion] = [
        .predicate(name: "dor_toracica", instructions: "O relato cita dor torácica?"),
        .choice(name: "item_1", instructions: "Qual conceito?", options: [
            DecisionOption(value: "38341003", description: "Hypertensive disorder"),
            DecisionOption(value: "nenhum", description: "Nenhum")]),
        .score(name: "completude", instructions: "Completude da nota", levels: ["Incompleta", "Parcial", "Completa"]),
    ]

    @Test("OpenAI request follows the Decisions API wire format and answers come back by name")
    func openAIWireFormat() async throws {
        let response = #"{"model":"gpt-6-luna","answers":["# +
            #"{"type":"predicate","name":"dor_toracica","probability":0.97},"# +
            #"{"type":"choice","name":"item_1","choice":"38341003","confidence":0.91,"probabilities":[{"value":"38341003","probability":0.91},{"value":"nenhum","probability":0.09}]},"# +
            #"{"type":"score","name":"completude","score":1.7,"confidence":0.6,"probabilities":[]}],"# +
            #""usage":{"input_tokens":120,"output_tokens":0,"total_tokens":120}}"#
        let transport = DecisionRecordingTransport(statusCode: 200, data: Data(response.utf8))
        let result = try await DecisionService(transport: transport).decide(state: "Relato sintético.",
            questions: Self.questions, provider: .openAI, apiKey: "sk-synthetic")
        let request = try #require(await transport.requests().first)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/decisions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-synthetic")
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "gpt-6-luna" && json["input"] as? String == "Relato sintético.")
        let questions = try #require(json["questions"] as? [[String: Any]])
        #expect(questions.map { $0["type"] as? String } == ["predicate", "choice", "score"])
        #expect((questions[1]["choices"] as? [[String: String]])?.map { $0["value"] } == ["38341003", "nenhum"])
        #expect((questions[2]["levels"] as? [[String: String]])?.map { $0["label"] } == ["Incompleta", "Parcial", "Completa"])
        #expect(result.answers["dor_toracica"] == .predicate(probability: 0.97))
        #expect(result.answers["item_1"] == .choice(value: "38341003", confidence: 0.91,
                                                     probabilities: ["38341003": 0.91, "nenhum": 0.09]))
        #expect(result.answers["completude"] == .score(score: 1.7, confidence: 0.6))
        #expect(result.model == "gpt-6-luna" && result.inputTokens == 120 && result.provider == .openAI)
    }

    @Test("Jev request uses state, a question map and criteria")
    func jevWireFormat() async throws {
        let response = #"{"model":"jev-1.14.0","answers":{"# +
            #""dor_toracica":{"type":"noul","noul":0.2},"# +
            #""item_1":{"type":"choice","choice":"nenhum","confidence":0.8,"probabilities":{"38341003":0.2,"nenhum":0.8}},"# +
            #""completude":{"type":"score","score":2.0,"confidence":0.7,"legend":{"0":"Incompleta"},"probabilities":{"0":0.0}}},"# +
            #""usage":{"input_tokens":90,"output_tokens":0}}"#
        let transport = DecisionRecordingTransport(statusCode: 200, data: Data(response.utf8))
        let result = try await DecisionService(transport: transport).decide(state: "Relato sintético.",
            questions: Self.questions, provider: .jev, apiKey: "ts-synthetic")
        let request = try #require(await transport.requests().first)
        #expect(request.url?.absoluteString == "https://api.typesafe.ai/v1/systemone")
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "jev-1.14.0" && json["state"] as? String == "Relato sintético.")
        let questions = try #require(json["questions"] as? [String: [String: Any]])
        #expect(questions["dor_toracica"]?["type"] as? String == "noul")
        #expect((questions["item_1"]?["criteria"] as? [String: String])?.keys.sorted() == ["38341003", "nenhum"])
        #expect(questions["completude"]?["criteria"] as? [String] == ["Incompleta", "Parcial", "Completa"])
        #expect(result.answers["dor_toracica"] == .predicate(probability: 0.2))
        #expect(result.answers["item_1"] == .choice(value: "nenhum", confidence: 0.8,
                                                     probabilities: ["38341003": 0.2, "nenhum": 0.8]))
        #expect(result.provider == .jev && result.inputTokens == 90)
    }

    @Test("answers outside the asked options, out-of-range probabilities and missing answers are rejected")
    func rejectsInvalidAnswers() async throws {
        let invalid = [
            #"{"model":"gpt-6-luna","answers":[{"type":"predicate","probability":1.2},{"type":"refusal"},{"type":"refusal"}]}"#,
            #"{"model":"gpt-6-luna","answers":[{"type":"refusal"},{"type":"choice","choice":"99999","confidence":0.9},{"type":"refusal"}]}"#,
            #"{"model":"gpt-6-luna","answers":[{"type":"refusal"}]}"#,
            #"{"model":"gpt-6-luna","answers":[{"type":"refusal","name":"outra"},{"type":"refusal"},{"type":"refusal"}]}"#,
        ]
        for body in invalid {
            let transport = DecisionRecordingTransport(statusCode: 200, data: Data(body.utf8))
            await #expect(throws: DecisionIssue.invalidResponse) {
                try await DecisionService(transport: transport).decide(state: "Relato.", questions: Self.questions,
                                                                      provider: .openAI, apiKey: "sk-synthetic")
            }
        }
        let refusals = #"{"model":"gpt-6-luna","answers":[{"type":"refusal"},{"type":"refusal"},{"type":"refusal"}]}"#
        let result = try await DecisionService(transport: DecisionRecordingTransport(statusCode: 200, data: Data(refusals.utf8)))
            .decide(state: "Relato.", questions: Self.questions, provider: .openAI, apiKey: "sk-synthetic")
        #expect(result.answers.values.allSatisfy { $0 == .refusal })
    }

    @Test("status codes map to issues and invalid questions never reach the network")
    func statusAndValidation() async throws {
        for (status, issue) in [(401, DecisionIssue.credentialsRejected), (429, .usageLimitReached),
                                (422, .requestRejected), (529, .networkUnavailable)] {
            let transport = DecisionRecordingTransport(statusCode: status, data: Data("{}".utf8))
            await #expect(throws: issue) {
                try await DecisionService(transport: transport).decide(state: "Relato.", questions: Self.questions,
                                                                      provider: .jev, apiKey: "ts-synthetic")
            }
        }
        let transport = DecisionRecordingTransport(statusCode: 200, data: Data())
        let invalidSets: [[DecisionQuestion]] = [
            [],
            [.choice(name: "a", instructions: "?", options: [DecisionOption(value: "x", description: "")])],
            [.predicate(name: "nome com espaço", instructions: "?")],
            [.predicate(name: "a", instructions: "?"), .predicate(name: "a", instructions: "?")],
            [.score(name: "a", instructions: "?", levels: ["só um"])],
        ]
        for questions in invalidSets {
            await #expect(throws: DecisionIssue.invalidQuestions) {
                try await DecisionService(transport: transport).decide(state: "Relato.", questions: questions,
                                                                      provider: .openAI, apiKey: "sk-synthetic")
            }
        }
        #expect(await transport.requests().isEmpty)
    }
}

actor DecisionRecordingTransport: OpenAITextTransport {
    private let statusCode: Int
    private let responseData: Data
    private var captured: [URLRequest] = []

    init(statusCode: Int, data: Data) {
        self.statusCode = statusCode
        responseData = data
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        captured.append(request)
        return (responseData, HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: "HTTP/1.1",
                                              headerFields: ["Content-Type": "application/json"])!)
    }

    func requests() -> [URLRequest] { captured }
}
