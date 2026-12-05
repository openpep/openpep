// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// A question across the demo vault and a follow-up that only makes sense with the conversation,
/// answered by the real model reading with the vault tools. Prints rounds, time, tokens and reads.
/// Never runs in the gates; `make mac-bench BENCH_TESTS=-only-testing:OpenPEPTests/AssistantToolQuestionBenchTests`
/// reads the key from `.env`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENPEP_LIVE_BENCH"] == "1"))
@MainActor
struct AssistantToolQuestionBenchTests {
    @Test func questionAcrossPatientsAndFollowUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        let key = try #require(environment["OPENAI_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }, "OPENAI_API_KEY ausente")
        let model = environment["OPENPEP_BENCH_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? AITextSettings.defaultModel
        let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-assistant-bench-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let vault = try SyntheticReleaseSeeder().seed(in: parent, at: Date())
        let transport = AssistantBenchTransport()
        let request: AssistantToolQuestionService.ToolRequest = { input, instructions, history, tools, limits, progress in
            try await OpenAITextService(transport: transport).respondWithTools(input: input, instructions: instructions,
                model: model, apiKey: key, tools: tools, history: history, limits: limits, onToolCall: progress)
        }

        var history: [AssistantHistoryTurn] = []
        var answers: [AssistantToolAnswer] = []
        print("[bench] assistente com ferramentas no prontuário de demonstração, modelo \(model)")
        print("[bench] | pergunta | rodadas | tempo | tokens de entrada | tokens de saída | leituras | pacientes lidos | fontes lidas |")
        for question in ["Quais pacientes usam losartana?", "E qual foi a última pressão arterial registrada dela?"] {
            let started = ContinuousClock.now
            let answer = try await AssistantToolQuestionService().answer(question: question, vault: vault,
                authorizationURL: vault.url, focusPatientID: nil, screenPatientID: nil, history: history,
                toolRequest: request)
            let elapsed = ContinuousClock.now - started
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let run = answer.run
            print("[bench] | \(question) | \(run.rounds) | \(String(format: "%.1f", seconds)) s | "
                  + (run.usage.map { "\($0.inputTokens) | \($0.outputTokens)" } ?? "não informado | não informado")
                  + " | \(run.calls.count) | \(run.reads.patients.count) | \(run.reads.readSourceCount) |")
            print("[bench] resposta: \(answer.result.text)")
            print("[bench] fontes citadas: \(answer.sources.map { "[F\($0.number)] \($0.patientName)" }.joined(separator: ", "))")
            answers.append(answer)
            history.append(AssistantHistoryTurn(request: question, screenPatientID: nil,
                                                answer: AssistantAnswerPresentation.plainText(answer.text)))
        }
        #expect(answers[0].result.text.contains("Dora"))
        #expect(answers[1].result.text.contains("130/78") && answers[1].run.historyTurns == 1)
    }
}

/// URLSession without cookies or cache; prints the status and the provider's error message on failure.
private struct AssistantBenchTransport: OpenAITextTransport {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 300
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let message = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any])?["message"]
            print("[bench] HTTP \(http.statusCode): \(message as? String ?? "sem mensagem")")
        }
        return (data, response)
    }
}
