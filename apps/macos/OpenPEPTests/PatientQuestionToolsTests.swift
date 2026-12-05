// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import CryptoKit
import Foundation
import Testing
@testable import OpenPEP

@MainActor
struct PatientQuestionToolsTests {
    /// A record that fits keeps the single request: one call, same input and instructions as before
    /// the reading tools existed. The digest was taken from the code before this change.
    @Test func smallContextKeepsTheSingleRequestByteForByte() async throws {
        try await withSyntheticPatient(documents: [("Exame-sintetico.txt", "Coleta 01/09/2026. Creatinina 1,0 mg/dL; ureia 35 mg/dL.")]) { context, _ in
            var calls = 0
            var sent = ""
            let answer = try await PatientQuestionService().answer(question: "Qual a última creatinina?", context: context,
                request: { input, instructions in
                    calls += 1
                    sent = input + "\n---\n" + instructions
                    return .init(text: "Creatinina 1,0 mg/dL em 01/09/2026 [F1].", model: "synthetic", responseID: "synthetic")
                }, readsLargeRecords: true, toolRequest: { _, _, _, _, _ in
                    Issue.record("A record that fits must not use the tools")
                    throw CancellationError()
                })
            #expect(calls == 1)
            #expect(Self.digest(sent) == "0f9db522e71c76f41a429a4368faf74087446f208cb7dd49401340b457035a11")
            #expect(answer.promptVersion == AIPromptCatalog.patientHistoryOpenAI.id && answer.toolRun == nil)
            #expect(answer.usedSources.map(\.number) == Array(1...answer.entries.count))
        }
    }

    private static let filler = String(repeating: "Evolução sintética sem intercorrências, conduta mantida. ", count: 1_300)
    private static let largeRecord: [(name: String, text: String)] = [
        ("Nota-curta-sintetica.txt", "Nota curta sintética."),
        ("Evolucao-sintetica-1.txt", "Primeira evolução sintética. " + filler),
        ("Exame-sintetico.txt", "Coleta 01/09/2026. Creatinina 1,0 mg/dL; ureia 35 mg/dL. " + filler),
        ("Evolucao-sintetica-3.txt", "Terceira evolução sintética. " + filler),
    ]

    /// Three sources of about 75 thousand characters and a short one: past the single request
    /// (two long ones would fit), read with tools. Newest first: the exam is [F2].
    @Test func largeRecordIsReadWithToolsAndCitesItsSources() async throws {
        try await withSyntheticPatient(documents: Self.largeRecord) { context, patient in
            let transport = ScriptedTransport([
                .ok(OpenAIToolLoopTests.calls([("c1", "listar_paginas_wiki", "{}"), ("c2", "listar_fontes", "{}")], usage: (900, 40))),
                .ok(OpenAIToolLoopTests.calls([("c3", "buscar_no_prontuario", #"{"termo":"creatinina"}"#),
                                               ("c4", "ler_fonte", #"{"id":"F2","inicio":0,"limite":200}"#)], usage: (2_000, 50))),
                .ok(OpenAIToolLoopTests.message("Creatinina 1,0 mg/dL em 01/09/2026 [F2].", usage: (3_000, 60))),
            ])
            var sentInput = "", sentInstructions = ""
            var reads: [Int] = []
            let answer = try await PatientQuestionService().answer(question: "Qual a última creatinina?", context: context,
                request: { _, _ in
                    Issue.record("A record past the limit must not go whole")
                    throw CancellationError()
                }, readsLargeRecords: true, toolRequest: { input, instructions, tools, limits, progress in
                    sentInput = input
                    sentInstructions = instructions
                    #expect(limits.maximumTotalOutputCharacters == PatientAIContext.maximumCharacters)
                    return try await OpenAITextService(transport: transport).respondWithTools(input: input,
                        instructions: instructions, model: "synthetic-model", apiKey: "sk-synthetic", tools: tools,
                        limits: limits, onToolCall: progress)
                }, onReading: { reads.append($0) })

            #expect(answer.result.text == "Creatinina 1,0 mg/dL em 01/09/2026 [F2].")
            #expect(answer.citedSourceNumbers == [2] && answer.entries[1].title == "Exame-sintetico.txt")
            #expect(answer.promptVersion == "openpep/patient-question-tools-pt-BR@1" && answer.wikiReadingSnapshot == nil)
            #expect(sentInstructions == AIPromptCatalog.patientQuestionTools.instructions)
            #expect(sentInput.hasPrefix("Pergunta do médico: Qual a última creatinina?\nO prontuário não cabe em uma única leitura: 4 fontes"))
            #expect(sentInput.contains("Correções humanas (preservar):") && !sentInput.contains("Evolução sintética sem"))
            #expect(reads == [1, 2, 3, 4])
            let run = try #require(answer.toolRun)
            #expect(run.rounds == 3 && run.calls.count == 4 && run.refusedCalls == 0)
            #expect(run.callCounts == ["listar_paginas_wiki": 1, "listar_fontes": 1, "buscar_no_prontuario": 1, "ler_fonte": 1])
            #expect(run.readSourceIDs == [answer.entries[1].id] && run.foundSourceIDs == [answer.entries[1].id])
            #expect(run.usage == OpenAITextUsage(inputTokens: 5_900, outputTokens: 150))
            // "Fontes usadas" lists only what the model read or found, with the question's numbers.
            #expect(answer.entries.count == 4)
            #expect(answer.usedSources.map(\.number) == [2] && answer.usedSources.map(\.entry.id) == [answer.entries[1].id])
            #expect(run.summary.hasPrefix("Leitura em etapas: 4 leituras em 3 rodadas · 1 fonte lida"))
            // The run record carries ids and counts only: no search term, no clinical text.
            #expect(!String(describing: run).contains("creatinina") && !String(describing: run).contains("Creatinina"))

            let bodies = try await transport.bodies()
            let second = try #require(bodies[1]["input"] as? [[String: Any]])
            let listed = second.compactMap { $0["output"] as? String }
            #expect(listed[0].contains("Wiki de IA deste paciente: ainda não existe"))
            #expect(listed[1].contains("[F2] Exame-sintetico.txt · ") && !listed[1].contains(patient.displayName))
            let third = try #require(bodies[2]["input"] as? [[String: Any]])
            let read = third.compactMap { $0["output"] as? String }
            #expect(read[2].contains("[F2] Exame-sintetico.txt") && read[2].contains("Creatinina 1,0 mg/dL"))
            #expect(read[3].hasPrefix("[F2] Exame-sintetico.txt · ") && read[3].contains("caracteres 0–200 de"))
        }
    }

    @Test func largeRecordRulesStayInPlace() async throws {
        try await withSyntheticPatient(documents: Self.largeRecord) { context, _ in
            let service = PatientQuestionService()
            // Without the switch (the assistant), the record that does not fit still fails as before.
            await #expect(throws: PatientAIIssue.tooLong) {
                _ = try await service.answer(question: "Creatinina?", context: context) { _, _ in
                    Issue.record("No request expected"); throw CancellationError()
                }
            }
            // A long question is refused before any reading.
            await #expect(throws: PatientAIIssue.tooLong) {
                _ = try await service.answer(question: String(repeating: "a", count: 4_001), context: context,
                    readsLargeRecords: true, toolRequest: { _, _, _, _, _ in
                        Issue.record("No reading expected"); throw CancellationError()
                    })
            }
            // An invented source fails the answer, as in the single request.
            await #expect(throws: OpenAITextIssue.invalidResponse) {
                _ = try await service.answer(question: "Creatinina?", context: context, readsLargeRecords: true,
                    toolRequest: { _, _, _, _, _ in
                        OpenAIToolLoopResult(result: .init(text: "Resultado [F9].", model: "m", responseID: "r"), rounds: 1, calls: [])
                    })
            }
            // With part of the sources selected, the tools leave the wiki out.
            let entries = try PatientAIContext.load(context: context, corrections: "", enforcesLimit: false).entries
            var names: [String] = []
            _ = try await service.answer(question: "Creatinina?", context: context,
                selected: Set(entries.prefix(3).map(\.id)), readsLargeRecords: true, toolRequest: { input, _, tools, _, _ in
                    names = tools.map(\.name)
                    #expect(input.contains("A wiki não está disponível porque só parte das fontes foi selecionada."))
                    return OpenAIToolLoopResult(result: .init(text: "Resultado [F1].", model: "m", responseID: "r"), rounds: 1, calls: [])
                })
            #expect(names == ["listar_fontes", "ler_fonte", "buscar_no_prontuario"])
        }
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A registered patient with the given text documents, imported at fixed times and ids.
    func withSyntheticPatient(documents: [(name: String, text: String)],
                              _ body: (PatientHistoryContext, PatientSummary) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "patient-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let created = Date(timeIntervalSince1970: 1_788_000_000)
        let vault = try VaultCreator().create(in: directory, identity: .init(
            vaultID: "vlt_0198f5c0-0000-7000-8000-000000000881",
            deviceID: "dev_0198f5c1-0000-7000-8000-000000000881"), createdAt: created)
        let patient = try PatientCreator().createRegistered(in: vault.url,
            identity: .init(patientID: "pt_0198f5c2-0000-7000-8000-000000000881"),
            input: .init(fullName: "Ana Fictícia", preferredName: nil, birthDate: nil, contacts: [], identifiers: [], alerts: []))
        for (index, document) in documents.enumerated() {
            let sourceURL = directory.appending(path: document.name)
            try document.text.write(to: sourceURL, atomically: true, encoding: .utf8)
            _ = try GeneralDocumentImporter().importDocument(from: sourceURL, into: patient, encounterID: nil,
                deviceID: vault.manifest.deviceID,
                identity: .init(assetID: String(format: "asset_0198f5d2-0000-7000-8000-%012d", 881_000 + index)),
                importedAt: created.addingTimeInterval(Double(index + 1) * 86_400))
        }
        let context = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
            vaultURL: vault.url, authorizationURL: vault.url, insertionEncounter: nil)
        try await body(context, try #require(try VaultReader().open(vault.url).patients.first))
    }
}
