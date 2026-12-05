// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// One question about a demo patient whose record no longer fits one request, answered by the real
/// model reading with tools. Prints rounds, time, tokens and calls. Never runs in the gates;
/// `make mac-bench BENCH_TESTS=-only-testing:OpenPEPTests/PatientQuestionToolsBenchTests` reads the key from `.env`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENPEP_LIVE_BENCH"] == "1"))
@MainActor
struct PatientQuestionToolsBenchTests {
    @Test func largeRecordQuestion() async throws {
        let environment = ProcessInfo.processInfo.environment
        let key = try #require(environment["OPENAI_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }, "OPENAI_API_KEY ausente")
        let model = environment["OPENPEP_BENCH_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? AITextSettings.defaultModel
        let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-tools-bench-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let vault = try SyntheticReleaseSeeder().seed(in: parent, at: Date())
        let scenario = try #require(SyntheticPatientScenarios.patients.first)
        let patient = try #require(vault.patients.first { $0.displayName == scenario.name })
        let history = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                            vaultURL: vault.url, authorizationURL: vault.url)

        // Three long synthetic documents; one value sits in the middle of the second.
        let filler = String(repeating: "Acompanhamento sintético sem intercorrências; conduta mantida e orientações reforçadas. ", count: 450)
        for (index, middle) in ["", "Exames de 03/10/2026: ferritina 18 ng/mL; hemoglobina 12,1 g/dL. ", ""].enumerated() {
            let url = parent.appending(path: "Relatorio-longo-sintetico-\(index + 1).txt")
            try ("Relatório longo sintético \(index + 1). " + filler + middle + filler).write(to: url, atomically: true, encoding: .utf8)
            _ = try GeneralDocumentImporter().importDocument(from: url, into: patient, encounterID: nil,
                deviceID: vault.manifest.deviceID, identity: try .generate(at: Date()),
                importedAt: Date().addingTimeInterval(Double(index + 1) * 60))
        }

        let transport = BenchTransport()
        let started = ContinuousClock.now
        let answer = try await PatientQuestionService().answer(question: "Qual foi o último valor de ferritina?",
            context: history, request: { _, _ in
                Issue.record("O prontuário deveria exceder uma única solicitação"); throw CancellationError()
            }, readsLargeRecords: true, toolRequest: { input, instructions, tools, limits, progress in
                try await OpenAITextService(transport: transport).respondWithTools(input: input, instructions: instructions,
                    model: model, apiKey: key, tools: tools, limits: limits, onToolCall: progress)
            })
        let elapsed = ContinuousClock.now - started
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let run = try #require(answer.toolRun)
        print("[bench] pergunta com ferramentas, \(scenario.name), modelo \(model)")
        print("[bench] | rodadas | tempo | tokens de entrada | tokens de saída | chamadas | fontes lidas | páginas da wiki |")
        print("[bench] | \(run.rounds) | \(String(format: "%.1f", seconds)) s | "
              + (run.usage.map { "\($0.inputTokens) | \($0.outputTokens)" } ?? "não informado | não informado")
              + " | \(run.callCounts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")) | "
              + "\(run.readSourceIDs.count) | \(run.wikiPages.count) |")
        print("[bench] resposta: \(answer.result.text)")
        #expect(answer.result.text.contains("18") && !answer.citedSourceNumbers.isEmpty)
    }
}

/// URLSession without cookies or cache; prints the status and the provider's error message on failure.
private struct BenchTransport: OpenAITextTransport {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 180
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
