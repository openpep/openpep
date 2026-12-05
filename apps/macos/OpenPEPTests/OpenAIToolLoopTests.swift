// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("AI-ROUTE-003 read-only tool loop on the Responses API")
@MainActor
struct OpenAIToolLoopTests {
    private static let schema = OpenAITextService.ObjectSchema(
        properties: ["id": .string(enumValues: nil), "inicio": .nullableInteger], required: ["id", "inicio"])

    private func tool(name: String = "ler", calls: ToolCallLog? = nil,
                      output: @escaping @Sendable (OpenAIToolArguments) async throws -> String = { "texto de " + ($0.string("id") ?? "?") })
        -> OpenAITextTool {
        OpenAITextTool(name: name, description: "Lê uma fonte sintética.", parameters: Self.schema) { arguments in
            await calls?.append(arguments)
            return try await output(arguments)
        }
    }

    private func run(_ transport: ScriptedTransport, tools: [OpenAITextTool], model: String = "synthetic-model",
                     limits: OpenAIToolLoopLimits = .standard,
                     progress: OpenAITextService.ToolProgress? = nil) async throws -> OpenAIToolLoopResult {
        try await OpenAITextService(transport: transport).respondWithTools(input: "Pergunta sintética",
            instructions: "Instrução sintética", model: model, apiKey: "sk-synthetic", tools: tools,
            limits: limits, onToolCall: progress)
    }

    @Test func multipleRoundsResendOutputsWithStoreOffAndSumTokens() async throws {
        let transport = ScriptedTransport([
            .ok(Self.calls([("call_a", "ler", #"{"id":"F1","inicio":null}"#), ("call_b", "ler", #"{"id":"F2","inicio":40}"#)],
                           usage: (100, 10))),
            .ok(Self.calls([("call_c", "ler", #"{"id":"F3","inicio":0}"#)], usage: (200, 20))),
            .ok(Self.message("Resposta final [F1].", usage: (300, 30))),
        ])
        let log = ToolCallLog()
        let seen = ProgressLog()
        let result = try await run(transport, tools: [tool(calls: log)], progress: { await seen.append($0) })

        #expect(result.result.text == "Resposta final [F1].")
        #expect(result.rounds == 3)
        #expect(result.result.usage == OpenAITextUsage(inputTokens: 600, outputTokens: 60))
        #expect(result.calls.map(\.outcome) == [.completed, .completed, .completed])
        #expect(await seen.values == [1, 2, 3])
        let arguments = await log.values
        #expect(arguments.map { $0.string("id") } == ["F1", "F2", "F3"])
        #expect(arguments.map { $0.integer("inicio") } == [nil, 40, 0])

        let bodies = try await transport.bodies()
        #expect(bodies.count == 3)
        for body in bodies {
            #expect(body["store"] as? Bool == false && body["model"] as? String == "synthetic-model")
            #expect(body["tool_choice"] as? String == "auto" && body["include"] == nil)
            let tools = try #require(body["tools"] as? [[String: Any]])
            #expect(tools.count == 1 && tools[0]["type"] as? String == "function" && tools[0]["strict"] as? Bool == true)
            let parameters = try #require(tools[0]["parameters"] as? [String: Any])
            #expect(parameters["additionalProperties"] as? Bool == false)
            #expect(Set(parameters["required"] as? [String] ?? []) == ["id", "inicio"])
        }
        let first = try #require(bodies[0]["input"] as? [[String: Any]])
        #expect(first.count == 1 && first[0]["role"] as? String == "user" && first[0]["content"] as? String == "Pergunta sintética")
        let second = try #require(bodies[1]["input"] as? [[String: Any]])
        #expect(second.map { $0["type"] as? String } == [nil, "function_call", "function_call", "function_call_output", "function_call_output"])
        #expect(second[1]["call_id"] as? String == "call_a" && second[1]["arguments"] as? String == #"{"id":"F1","inicio":null}"#)
        #expect(second[3]["call_id"] as? String == "call_a" && second[3]["output"] as? String == "texto de F1")
        #expect(second[4]["call_id"] as? String == "call_b" && second[4]["output"] as? String == "texto de F2")
        let third = try #require(bodies[2]["input"] as? [[String: Any]])
        #expect(third.count == 7 && third[6]["call_id"] as? String == "call_c" && third[6]["output"] as? String == "texto de F3")
    }

    /// Earlier turns go before the question in every round, as plain user and assistant messages.
    @Test func historyIsResentFirstInEveryRoundWithStoreOff() async throws {
        let transport = ScriptedTransport([
            .ok(Self.calls([("call_a", "ler", #"{"id":"F1","inicio":null}"#)])),
            .ok(Self.message("Resposta final.")),
        ])
        let history = [OpenAIConversationTurn(user: "Pergunta anterior sintética", assistant: "Resposta anterior sintética"),
                       OpenAIConversationTurn(user: "Segunda pergunta sintética", assistant: "Segunda resposta sintética")]
        _ = try await OpenAITextService(transport: transport).respondWithTools(input: "Pergunta sintética",
            instructions: "Instrução sintética", model: "synthetic-model", apiKey: "sk-synthetic", tools: [tool()],
            history: history)
        let bodies = try await transport.bodies()
        #expect(bodies.count == 2)
        for body in bodies {
            #expect(body["store"] as? Bool == false)
            let input = try #require(body["input"] as? [[String: Any]])
            #expect(input.prefix(5).map { $0["role"] as? String } == ["user", "assistant", "user", "assistant", "user"])
            #expect(input.prefix(5).map { $0["content"] as? String } == ["Pergunta anterior sintética",
                "Resposta anterior sintética", "Segunda pergunta sintética", "Segunda resposta sintética", "Pergunta sintética"])
        }
        // History counts toward the input limit.
        let long = [OpenAIConversationTurn(user: String(repeating: "a", count: 499_990), assistant: "b")]
        await #expect(throws: OpenAITextIssue.inputTooLong) {
            _ = try await OpenAITextService(transport: ScriptedTransport([])).respondWithTools(input: "Pergunta sintética",
                instructions: "Instrução sintética", model: "synthetic-model", apiKey: "sk-synthetic", tools: [tool()],
                history: long)
        }
    }

    @Test func theLastRoundTurnsToolsOffAndAToolCallThereFails() async throws {
        let answered = ScriptedTransport([
            .ok(Self.calls([("call_a", "ler", #"{"id":"F1","inicio":null}"#)])),
            .ok(Self.calls([("call_b", "ler", #"{"id":"F2","inicio":null}"#)])),
            .ok(Self.message("Respondo com o que li.")),
        ])
        let result = try await run(answered, tools: [tool()], limits: .init(maximumRounds: 3))
        #expect(result.rounds == 3 && result.result.text == "Respondo com o que li.")
        #expect(try await answered.bodies().map { $0["tool_choice"] as? String } == ["auto", "auto", "none"])

        let stubborn = ScriptedTransport([
            .ok(Self.calls([("call_a", "ler", #"{"id":"F1","inicio":null}"#)])),
            .ok(Self.calls([("call_b", "ler", #"{"id":"F2","inicio":null}"#)])),
        ])
        await #expect(throws: OpenAITextIssue.incompleteResponse) {
            _ = try await run(stubborn, tools: [tool()], limits: .init(maximumRounds: 2))
        }
    }

    @Test func outputsAreCutPerCallAndInTotal() async throws {
        let transport = ScriptedTransport([
            .ok(Self.calls([("call_a", "ler", #"{"id":"F1","inicio":null}"#), ("call_b", "ler", #"{"id":"F2","inicio":null}"#),
                            ("call_c", "ler", #"{"id":"F3","inicio":null}"#)])),
            .ok(Self.message("Final.")),
        ])
        let long = String(repeating: "x", count: 5_000)
        let result = try await run(transport, tools: [tool(output: { _ in long })],
            limits: .init(maximumTotalOutputCharacters: 1_500, maximumOutputCharactersPerCall: 1_000))
        #expect(result.calls.map(\.outcome) == [.truncated, .truncated, .overLimit])
        let bodies = try await transport.bodies()
        let input = try #require(bodies[1]["input"] as? [[String: Any]])
        let outputs = input.compactMap { $0["output"] as? String }
        #expect(outputs.count == 3)
        #expect(outputs[0].count <= 1_000 && outputs[0].contains("[Saída cortada pelo aplicativo: mostrados 880 de 5000 caracteres.]"))
        #expect(outputs[1].count <= 1_500 - outputs[0].count && outputs[1].contains("de 5000 caracteres.]"))
        #expect(outputs[2].hasPrefix("Erro: limite total de leitura atingido"))
        // With the budget spent, the next round cannot call tools.
        #expect(bodies[1]["tool_choice"] as? String == "none")
    }

    @Test func callsPastTheRoundLimitAreAnsweredWithAnError() async throws {
        let transport = ScriptedTransport([
            .ok(Self.calls((1...3).map { ("call_\($0)", "ler", #"{"id":"F\#($0)","inicio":null}"#) })),
            .ok(Self.message("Final.")),
        ])
        let log = ToolCallLog()
        let result = try await run(transport, tools: [tool(calls: log)], limits: .init(maximumCallsPerRound: 2))
        #expect(result.calls.map(\.outcome) == [.completed, .completed, .overLimit])
        #expect(await log.values.count == 2)
        let input = try #require(try await transport.bodies()[1]["input"] as? [[String: Any]])
        #expect(input.filter { $0["type"] as? String == "function_call_output" }.compactMap { $0["call_id"] as? String }
                == ["call_1", "call_2", "call_3"])
    }

    @Test func unknownToolsAndInvalidArgumentsAreAnsweredAndCounted() async throws {
        let transport = ScriptedTransport([
            .ok(Self.calls([
                ("c1", "apagar_fonte", #"{"id":"F1","inicio":null}"#),
                ("c2", "ler", #"{"id":1,"inicio":null}"#),
                ("c3", "ler", #"{"id":"F1","inicio":null,"extra":"x"}"#),
                ("c4", "ler", #"{"id":"F1"}"#),
                ("c5", "ler", "não é json"),
                ("c6", "ler", #"{"id":"F1","inicio":1.5}"#),
                ("c7", "ler", #"{"id":"F1","inicio":true}"#),
            ])),
            .ok(Self.message("Final.")),
        ])
        let log = ToolCallLog()
        let result = try await run(transport, tools: [tool(calls: log)])
        #expect(result.calls.map(\.outcome) == [.unknownTool] + Array(repeating: .invalidArguments, count: 6))
        #expect(result.calls[0].name == "desconhecida" && result.calls[1].name == "ler")
        #expect(await log.values.isEmpty)
        let input = try #require(try await transport.bodies()[1]["input"] as? [[String: Any]])
        let outputs = input.compactMap { $0["output"] as? String }
        #expect(outputs.count == 7 && outputs.allSatisfy { $0.hasPrefix("Erro: ") })
        #expect(outputs[0] == "Erro: ferramenta desconhecida." && outputs[1] == "Erro: argumentos inválidos para ler.")
    }

    @Test func handlerFailuresBecomeOutputsWithoutDetails() async throws {
        let transport = ScriptedTransport([
            .ok(Self.calls([("c1", "ler", #"{"id":"F9","inicio":null}"#), ("c2", "ler", #"{"id":"F1","inicio":null}"#)])),
            .ok(Self.message("Final.")),
        ])
        struct Hidden: Error {}
        let result = try await run(transport, tools: [tool(output: { arguments in
            if arguments.string("id") == "F9" { throw OpenAIToolFailure(message: "fonte F9 não existe.") }
            throw Hidden()
        })])
        #expect(result.calls.map(\.outcome) == [.failed, .failed])
        let input = try #require(try await transport.bodies()[1]["input"] as? [[String: Any]])
        #expect(input.compactMap { $0["output"] as? String } == ["Erro: fonte F9 não existe.", "Erro: a leitura falhou."])
    }

    @Test func httpErrorsMidLoopStopTheLoop() async throws {
        for (status, issue) in [(429, OpenAITextIssue.usageLimitReached), (500, .requestRejected), (401, .credentialsRejected)] {
            let transport = ScriptedTransport([
                .ok(Self.calls([("c1", "ler", #"{"id":"F1","inicio":null}"#)])),
                .init(status: status, data: Data(#"{"error":{"message":"remoto"}}"#.utf8)),
            ])
            await #expect(throws: issue) { _ = try await run(transport, tools: [tool()]) }
            #expect(await transport.count == 2)
        }
        let broken = ScriptedTransport([.ok(Self.calls([("c1", "ler", #"{"id":"F1","inicio":null}"#)])), .ok(Data("{".utf8))])
        await #expect(throws: OpenAITextIssue.invalidResponse) { _ = try await run(broken, tools: [tool()]) }
    }

    @Test func cancellationStopsBetweenAndInsideRounds() async throws {
        let slow = ScriptedTransport([
            .ok(Self.calls([("c1", "ler", #"{"id":"F1","inicio":null}"#)])),
            .init(status: 200, data: Self.message("Final."), delay: 10_000_000_000),
        ])
        let service = OpenAITextService(transport: slow)
        let tools = [tool()]
        let task = Task {
            try await service.respondWithTools(input: "Pergunta", instructions: "Instrução", model: "m",
                                               apiKey: "sk-synthetic", tools: tools)
        }
        while await slow.count < 2 { await Task.yield() }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }

        let waiting = ScriptedTransport([.ok(Self.calls([("c1", "ler", #"{"id":"F1","inicio":null}"#)])), .ok(Self.message("Final."))])
        let started = ProgressLog()
        let blocking = tool(output: { _ in
            await started.append(1)
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return "nunca"
        })
        let inside = Task {
            try await OpenAITextService(transport: waiting).respondWithTools(input: "Pergunta", instructions: "Instrução",
                model: "m", apiKey: "sk-synthetic", tools: [blocking])
        }
        while await started.values.isEmpty { await Task.yield() }
        inside.cancel()
        await #expect(throws: CancellationError.self) { _ = try await inside.value }
        #expect(await waiting.count == 1)
    }

    @Test func reasoningReturnsEncryptedOrIsDroppedWithTheIds() async throws {
        let reasoning = #"{"type":"reasoning","id":"rs_1","summary":[],"encrypted_content":"cifrado"}"#
        let call = #"{"type":"function_call","id":"fc_1","call_id":"c1","name":"ler","arguments":"{\"id\":\"F1\",\"inicio\":null}","status":"completed"}"#
        let kept = ScriptedTransport([.ok(Self.envelope(items: [reasoning, call])), .ok(Self.message("Final."))])
        _ = try await run(kept, tools: [tool()], model: "gpt-6.2-sol-healthcare")
        let keptBodies = try await kept.bodies()
        #expect(keptBodies[0]["include"] as? [String] == ["reasoning.encrypted_content"])
        #expect((keptBodies[0]["reasoning"] as? [String: Any])?["effort"] as? String == "low")
        let keptInput = try #require(keptBodies[1]["input"] as? [[String: Any]])
        #expect(keptInput[1]["type"] as? String == "reasoning" && keptInput[1]["encrypted_content"] as? String == "cifrado")
        #expect(keptInput[2]["id"] as? String == "fc_1")

        let plain = #"{"type":"reasoning","id":"rs_1","summary":[]}"#
        let dropped = ScriptedTransport([.ok(Self.envelope(items: [plain, call])), .ok(Self.message("Final."))])
        _ = try await run(dropped, tools: [tool()])
        let droppedInput = try #require(try await dropped.bodies()[1]["input"] as? [[String: Any]])
        #expect(droppedInput.map { $0["type"] as? String } == [nil, "function_call", "function_call_output"])
        #expect(droppedInput[1]["id"] == nil && droppedInput[1]["call_id"] as? String == "c1")
    }

    @Test func tokensAreUnknownWhenARoundDoesNotReportThem() async throws {
        let transport = ScriptedTransport([
            .ok(Self.calls([("c1", "ler", #"{"id":"F1","inicio":null}"#)], usage: nil)),
            .ok(Self.message("Final.", usage: (10, 1))),
        ])
        #expect(try await run(transport, tools: [tool()]).result.usage == nil)
    }

    @Test func toolListsAreCheckedBeforeSending() async throws {
        let transport = ScriptedTransport([])
        for tools in [[], [tool(), tool()], [tool(name: "Ler Fonte")]] {
            await #expect(throws: OpenAITextIssue.invalidInstructions) { _ = try await run(transport, tools: tools) }
        }
        #expect(await transport.count == 0)
    }

    // MARK: - Synthetic Responses envelopes

    static func envelope(items: [String], usage: (Int, Int)? = (1, 1)) -> Data {
        let usageJSON = usage.map { #","usage":{"input_tokens":\#($0.0),"output_tokens":\#($0.1)}"# } ?? ""
        return Data(#"{"id":"resp_synthetic","model":"synthetic-model","status":"completed","output":[\#(items.joined(separator: ","))]\#(usageJSON)}"#.utf8)
    }

    static func calls(_ calls: [(String, String, String)], usage: (Int, Int)? = (1, 1)) -> Data {
        envelope(items: calls.map { id, name, arguments in
            let object: [String: Any] = ["type": "function_call", "call_id": id, "name": name, "arguments": arguments]
            return String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
        }, usage: usage)
    }

    static func message(_ text: String, usage: (Int, Int)? = (1, 1)) -> Data {
        let object: [String: Any] = ["type": "message", "role": "assistant",
                                     "content": [["type": "output_text", "text": text, "annotations": []]]]
        return envelope(items: [String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)], usage: usage)
    }
}

actor ToolCallLog {
    private(set) var values: [OpenAIToolArguments] = []
    func append(_ value: OpenAIToolArguments) { values.append(value) }
}

actor ProgressLog {
    private(set) var values: [Int] = []
    func append(_ value: Int) { values.append(value) }
}

/// Answers each request with the next scripted response and keeps every request.
actor ScriptedTransport: OpenAITextTransport {
    struct Reply: Sendable {
        let status: Int
        let data: Data
        var delay: UInt64 = 0
        static func ok(_ data: Data) -> Self { .init(status: 200, data: data) }
    }

    private var replies: [Reply]
    private var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    var count: Int { requests.count }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        guard !replies.isEmpty else { throw URLError(.badServerResponse) }
        let reply = replies.removeFirst()
        if reply.delay > 0 { try await Task.sleep(nanoseconds: reply.delay) }
        return (reply.data, HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                            headerFields: ["Content-Type": "application/json"])!)
    }

    func bodyData() -> [Data] { requests.map { $0.httpBody ?? Data() } }

    /// Each request body as JSON; an unreadable body becomes an empty object and fails the checks.
    nonisolated func bodies() async throws -> [[String: Any]] {
        await bodyData().map { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] ?? [:] }
    }
}
