// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// The assistant's questions about the records, read with the vault tools on the synthetic release
/// vault through a scripted transport, and the conversation the session resends.
@MainActor
struct AssistantToolQuestionTests {
    private func request(_ transport: ScriptedTransport) -> AssistantToolQuestionService.ToolRequest {
        { input, instructions, history, tools, limits, progress in
            try await OpenAITextService(transport: transport).respondWithTools(input: input, instructions: instructions,
                model: "synthetic-model", apiKey: "sk-synthetic", tools: tools, history: history, limits: limits,
                onToolCall: progress)
        }
    }

    @Test("a question read across patients cites sources of both, each named with its own patient")
    func crossPatientAnswer() async throws {
        let fixture = try VaultReadToolsTests.Fixture()
        let vault = fixture.vault
        let probe = VaultReadTools(vault: vault, authorizationURL: vault.url)
        let helena = try #require(probe.patients.first { $0.patient.displayName == "Helena Duarte" })
        let caio = try #require(probe.patients.first { $0.patient.displayName == "Caio Nascimento" })
        let helenaCount = try await probe.state.loaded(helena.patient).record.entries.count
        let transport = ScriptedTransport([
            .ok(OpenAIToolLoopTests.calls([("c1", "listar_fontes", #"{"paciente":"\#(helena.label)"}"#),
                                           ("c2", "listar_fontes", #"{"paciente":"\#(caio.label)"}"#)], usage: (500, 20))),
            .ok(OpenAIToolLoopTests.message("- Helena Duarte: registro sintético [F1].\n- Caio Nascimento: registro sintético [F\(helenaCount + 1)].",
                                            usage: (900, 40))),
        ])
        let history = [
            AssistantHistoryTurn(request: "Quem tem cefaleia?", screenPatientID: helena.patient.patientID, answer: "Helena Duarte."),
            AssistantHistoryTurn(request: "E a última consulta?", screenPatientID: fixture.archived.patientID, answer: "Em setembro."),
            AssistantHistoryTurn(request: "Obrigado", screenPatientID: nil, answer: "De nada."),
        ]
        var reads: [Int] = []
        let answer = try await AssistantToolQuestionService().answer(question: "Quais deles voltaram este mês?", vault: vault,
            authorizationURL: vault.url, focusPatientID: nil, screenPatientID: helena.patient.patientID, history: history,
            toolRequest: request(transport), onReading: { reads.append($0) })

        #expect(answer.sources.map(\.number) == [1, helenaCount + 1])
        #expect(answer.sources.map(\.patientName) == ["Helena Duarte", "Caio Nascimento"])
        #expect(answer.sources.map(\.patientID) == [helena.patient.patientID, caio.patient.patientID])
        #expect(answer.promptVersion == "openpep/assistant-tools-pt-BR@1" && answer.focusPatientID == nil)
        #expect(!answer.readsOnlyFocusPatient && reads == [1, 2])
        #expect(answer.run.rounds == 2 && answer.run.historyTurns == 3)
        #expect(answer.run.reads.patients.map(\.patientID) == [helena.patient.patientID, caio.patient.patientID])
        #expect(answer.run.usage == OpenAITextUsage(inputTokens: 1_400, outputTokens: 60))
        #expect(answer.run.summary.hasPrefix("Leitura em etapas: 2 leituras em 2 rodadas · 2 pacientes lidos"))

        let bodies = try await transport.bodies()
        #expect(bodies.count == 2)
        for body in bodies {
            #expect(body["store"] as? Bool == false)
            #expect(body["instructions"] as? String == AIPromptCatalog.assistantTools.instructions)
            let input = try #require(body["input"] as? [[String: Any]])
            #expect(input.prefix(7).map { $0["role"] as? String } == ["user", "assistant", "user", "assistant", "user", "assistant", "user"])
            let texts = input.prefix(7).compactMap { $0["content"] as? String }
            #expect(texts.count == 7)
            #expect(texts[0] == "[Turno anterior · paciente na tela: \(helena.label) · Helena Duarte]\nQuem tem cefaleia?")
            #expect(texts[2] == "[Turno anterior · paciente na tela fora dos pacientes ativos]\nE a última consulta?")
            #expect(texts[4] == "[Turno anterior · nenhum paciente na tela]\nObrigado" && texts[5] == "De nada.")
            #expect(texts[6] == "Pergunta do médico: Quais deles voltaram este mês?\nPaciente na tela: \(helena.label) · Helena Duarte.\n"
                + "Pacientes ativos no prontuário: \(probe.patients.count). Nada do prontuário vem nesta entrada: leia com as ferramentas.")
            for text in texts { #expect(!text.contains(fixture.archived.displayName) && !text.contains("pt_0")) }
        }
    }

    @Test("an answer citing a label the tools never showed is refused")
    func unknownCitation() async throws {
        let fixture = try VaultReadToolsTests.Fixture()
        let vault = fixture.vault
        for text in ["Registro sintético [F1].", "Registro sintético [F99999999999999999999]."] {
            let transport = ScriptedTransport([
                .ok(OpenAIToolLoopTests.calls([("c1", "listar_pacientes", #"{"filtro":""}"#)])),
                .ok(OpenAIToolLoopTests.message(text)),
            ])
            await #expect(throws: OpenAITextIssue.invalidResponse) {
                _ = try await AssistantToolQuestionService().answer(question: "Quem tem cefaleia?", vault: vault,
                    authorizationURL: vault.url, focusPatientID: nil, screenPatientID: nil, history: [],
                    toolRequest: request(transport))
            }
        }
        // A focus patient that is no longer active is refused before anything is sent.
        let transport = ScriptedTransport([])
        await #expect(throws: PatientAIIssue.self) {
            _ = try await AssistantToolQuestionService().answer(question: "Resuma.", vault: vault, authorizationURL: vault.url,
                focusPatientID: fixture.archived.patientID, screenPatientID: nil, history: [], toolRequest: request(transport))
        }
        #expect(await transport.count == 0)
    }

    @Test("the run record keeps no searched term and no text the tools returned")
    func runRecordWithoutClinicalText() async throws {
        let fixture = try VaultReadToolsTests.Fixture()
        let vault = fixture.vault
        let transport = ScriptedTransport([
            .ok(OpenAIToolLoopTests.calls([("c1", "buscar_no_prontuario", #"{"termo":"sentinelaxyz","paciente":""}"#),
                                           ("c2", "buscar_no_prontuario", #"{"termo":"consulta","paciente":""}"#)])),
            .ok(OpenAIToolLoopTests.message("Resposta sem citação.")),
        ])
        let answer = try await AssistantToolQuestionService().answer(question: "Quem teve consulta?", vault: vault,
            authorizationURL: vault.url, focusPatientID: nil, screenPatientID: nil, history: [], toolRequest: request(transport))
        let record = String(describing: answer.run)
        #expect(!record.contains("sentinelaxyz") && answer.run.calls.count == 2)
        let bodies = try await transport.bodies()
        let outputs = try #require(bodies.last?["input"] as? [[String: Any]]).compactMap { $0["output"] as? String }
        #expect(outputs.count == 2)
        let lines = outputs.flatMap { $0.split(separator: "\n") }.filter { $0.count > 30 }
        #expect(!lines.isEmpty)
        for line in lines { #expect(!record.contains(line)) }
    }

    @Test("the session resends earlier requests and answers, never what the tools read, and forgets them when cleared")
    func conversationIsResent() async throws {
        let fixture = try VaultReadToolsTests.Fixture()
        let vault = fixture.vault
        let probe = VaultReadTools(vault: vault, authorizationURL: vault.url)
        let helena = try #require(probe.patients.first { $0.patient.displayName == "Helena Duarte" })
        let transport = ScriptedTransport([
            .ok(OpenAIToolLoopTests.calls([("c1", "listar_fontes", #"{"paciente":"\#(helena.label)"}"#)])),
            .ok(OpenAIToolLoopTests.message("Cefaleia registrada [F1].")),
            .ok(OpenAIToolLoopTests.message("Nada mais registrado.")),
        ])
        let session = AssistantSession()
        let context = AssistantRequestContext(patientID: helena.patient.patientID, patientName: helena.patient.displayName)
        var asked: [(String?, Int)] = []
        func send(_ text: String) async throws {
            session.prompt = text
            session.submit(interpret: { _ in .askPatient("") },
                resolve: { _ in try .contextual(patientID: helena.patient.patientID, in: vault.patients) },
                navigate: { _, _ in Issue.record("A question never navigates") },
                answer: { _, _, _ in Issue.record("With tools, the single request is not used"); throw CancellationError() },
                askWithTools: { question, patient, history, progress in
                    asked.append((patient?.patientID, history.count))
                    return try await AssistantToolQuestionService().answer(question: question, vault: vault,
                        authorizationURL: vault.url, focusPatientID: patient?.patientID,
                        screenPatientID: helena.patient.patientID, history: history,
                        toolRequest: self.request(transport), onReading: progress)
                }, context: context)
            try await until { !session.isBusy }
        }
        try await send("Ela tem cefaleia?")
        let first = try #require(session.toolAnswer)
        #expect(first.sources.map(\.patientName) == ["Helena Duarte"] && first.readsOnlyFocusPatient)
        #expect(session.answerPatientID == helena.patient.patientID && session.noteLine == "Cefaleia registrada.")
        try await send("E desde quando?")
        #expect(asked.map(\.0) == [helena.patient.patientID, helena.patient.patientID] && asked.map(\.1) == [0, 1])

        let bodies = try await transport.bodies()
        #expect(bodies.count == 3 && bodies.allSatisfy { $0["store"] as? Bool == false })
        let followUp = try #require(bodies[2]["input"] as? [[String: Any]])
        #expect(followUp.count == 3 && followUp.allSatisfy { $0["type"] == nil })
        #expect(followUp[0]["content"] as? String == "[Turno anterior · paciente na tela: \(helena.label) · Helena Duarte]\nEla tem cefaleia?")
        #expect(followUp[1]["role"] as? String == "assistant" && followUp[1]["content"] as? String == "Cefaleia registrada.")
        #expect((followUp[2]["content"] as? String)?.hasPrefix("Pergunta do médico: E desde quando?\n") == true)
        #expect((followUp[2]["content"] as? String)?.contains("A pergunta é sobre o paciente na tela.") == true)

        // A new conversation, or another vault, sends nothing of this one.
        #expect(session.history.count == 1)
        session.prompt = "Rascunho do próximo pedido"
        session.clearConversation()
        #expect(session.history.isEmpty && session.turns.isEmpty && session.currentTurn == nil && session.toolAnswer == nil)
        #expect(session.prompt == "Rascunho do próximo pedido")
    }

    @Test("history keeps the last ten answered turns, without markers, within the character cap")
    func historyWindow() async throws {
        let session = AssistantSession()
        let ana = syntheticToolPatient()
        var received: [[AssistantHistoryTurn]] = []
        func ask(_ text: String, answer: String, intent: AssistantIntent = .searchRecords("termo")) async throws {
            session.prompt = text
            session.submit(interpret: { _ in intent }, resolve: { _ in .init(patients: [ana], approximate: false) },
                navigate: { _, _ in }, askWithTools: { _, _, history, _ in
                    received.append(history)
                    return syntheticToolAnswer(answer)
                }, context: .init(patientID: ana.patientID, patientName: ana.displayName))
            try await until { !session.isBusy }
        }
        for index in 1...11 { try await ask("Pergunta \(index)", answer: "Resposta \(index) [F\(index)].") }
        // Navigation and failures are not resent.
        session.prompt = "Abra Ana"
        session.submit(interpret: { _ in .openPatient("Ana") }, resolve: { _ in .init(patients: [ana], approximate: false) },
                       navigate: { _, _ in }, askWithTools: { _, _, _, _ in
                           Issue.record("Navigation never reads with tools"); throw CancellationError()
                       }, context: .init(patientID: nil, patientName: nil))
        try await until { !session.isBusy }
        session.prompt = "Falha"
        session.submit(interpret: { _ in throw OpenAITextIssue.networkUnavailable }, resolve: { _ in .init(patients: [], approximate: false) },
                       navigate: { _, _ in })
        try await until { !session.isBusy }
        // Nor the agenda, which stays on this Mac.
        session.prompt = "Quem não volta há 6 meses?"
        session.submit(interpret: { _ in .searchVisits(.withoutVisit(6, .meses)) }, resolve: { _ in .init(patients: [], approximate: false) },
                       navigate: { _, _ in }, searchVisits: { query in
                           AssistantVisitsAnswer.make(query, patients: [ana], unavailablePatients: 0, now: Date())
                       }, context: .init(patientID: nil, patientName: nil))
        try await until { !session.isBusy }
        #expect(session.visitsAnswer != nil)
        try await ask("Pergunta 12", answer: "Resposta 12.")

        let last = try #require(received.last)
        #expect(last.map(\.request) == (2...11).map { "Pergunta \($0)" })
        #expect(last.map(\.answer) == (2...11).map { "Resposta \($0)." })
        #expect(last.allSatisfy { $0.screenPatientID == ana.patientID })
        #expect(received.first?.isEmpty == true)

        // Long answers are cut, and the oldest leave until everything fits.
        let long = String(repeating: "Texto sintético longo. ", count: 300)
        for index in 1...10 { try await ask("Longa \(index)", answer: long) }
        try await ask("Pergunta final", answer: "Resposta final.")
        let window = try #require(received.last)
        #expect(window.count < 10 && window.last?.request == "Longa 10")
        #expect(window.allSatisfy { $0.answer.count <= AssistantSession.historyAnswerCharacters + 4 && $0.answer.hasSuffix(" […]") })
        #expect(window.reduce(0) { $0 + $1.request.count + $1.answer.count } <= AssistantSession.historyCharacters)
        session.reset()
        #expect(session.history.isEmpty)
    }

    @Test("with tools, other requests keep their own paths and a question without patient reads the vault")
    func routing() async throws {
        let session = AssistantSession()
        let ana = syntheticToolPatient()
        var calls: [String] = []
        func send(_ intent: AssistantIntent, context: AssistantRequestContext?) async throws {
            session.prompt = "Pedido sintético"
            session.submit(interpret: { _ in intent }, resolve: { _ in
                    calls.append("resolve"); return .init(patients: [ana], approximate: false)
                }, navigate: { _, _ in calls.append("navigate") },
                answer: { _, _, _ in calls.append("answer"); return syntheticAssistantAnswer() },
                searchRecords: { _, _ in calls.append("records"); throw CancellationError() },
                searchWeb: { _, _ in calls.append("web"); throw CancellationError() },
                searchVisits: { _ in calls.append("visits"); throw CancellationError() },
                askWithTools: { _, patient, _, _ in
                    calls.append("tools:" + (patient?.patientID ?? "nenhum")); return syntheticToolAnswer("Resposta.")
                }, context: context)
            try await until { !session.isBusy }
        }
        let screen = AssistantRequestContext(patientID: ana.patientID, patientName: ana.displayName)
        try await send(.openPatient("Ana"), context: screen)
        try await send(.searchWeb, context: screen)
        try await send(.searchVisits(try AssistantVisitQuery.parse("atendidos 30 dias")), context: screen)
        #expect(calls == ["resolve", "navigate", "web", "visits"])
        calls = []
        try await send(.askPatient(""), context: screen)
        try await send(.searchRecords("termo"), context: screen)
        try await send(.askPatient(""), context: nil)
        #expect(calls == ["resolve", "tools:\(ana.patientID)", "tools:nenhum", "tools:nenhum"])
        // An answer about many patients has no patient and offers no line for the notes.
        #expect(session.answerPatientID == nil && session.noteLine == nil && session.toolAnswer != nil)
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }
}

private func syntheticToolPatient() -> PatientSummary {
    let id = "pt_0198f5c2-0000-7000-8000-000000000071"
    let record = PatientRecord(schema: "openpep/patient@1", patientID: id, status: .active, fullName: "Ana Fictícia",
        preferredName: nil, birthDate: "2000-01-01", contacts: [], identifiers: [], alerts: [],
        createdAt: "2026-09-09T00:00:00Z", updatedAt: "2026-09-09T00:00:00Z", archivedAt: nil, extensions: [:])
    return PatientSummary(patientID: id, url: URL(fileURLWithPath: "/synthetic/" + id), record: record, rawAssets: [], encounters: [])
}

private func syntheticToolAnswer(_ text: String) -> AssistantToolAnswer {
    AssistantToolAnswer(result: .init(text: text, model: "synthetic", responseID: "synthetic"), promptVersion: "synthetic",
        focusPatientID: nil, sources: [], run: AssistantToolRun(promptID: "synthetic", model: "synthetic", rounds: 1, calls: [],
            reads: VaultReadToolsLog(patients: [], conceptPages: []), historyTurns: 0, usage: nil))
}
