// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// Banco de casos sintéticos para medir a codificação e a extração da IA. Os testes offline medem o
/// método atual; o teste ao vivo só roda com `OPENPEP_LIVE_BENCH=1` e uma chave no ambiente.
struct AIBenchmarkTests {
    struct CodingCase: Decodable {
        let label: String
        let kind: PatientWikiFactKind
        let accepted: [String]
        let origin: String
        /// Termos em inglês que simulam a ponte do modelo de texto.
        let english: [String]
    }

    struct AttributeCase: Decodable {
        let kind: PatientWikiFactKind
        let label: String
        let quote: String
        let expected: [String: String]
    }

    /// Resultado de um método de codificação sobre o banco de casos.
    struct CodingScore: Equatable, CustomStringConvertible {
        var correct = 0, correctAbstention = 0, wrong = 0, missed = 0
        var total: Int { correct + correctAbstention + wrong + missed }
        var description: String {
            "corretos \(correct), abstenções corretas \(correctAbstention), errados \(wrong), sem código \(missed), total \(total)"
        }

        mutating func add(predicted: String?, accepted: [String]) {
            switch (predicted, accepted.isEmpty) {
            case (nil, true): correctAbstention += 1
            case (nil, false): missed += 1
            case let (code?, _): accepted.contains(code) ? (correct += 1) : (wrong += 1)
            }
        }
    }

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: "fixtures/ai-bench-v1")

    static func codingCases() throws -> [CodingCase] {
        struct File: Decodable { let schema: String; let cases: [CodingCase] }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: root.appending(path: "snomed-coding.json")))
        guard file.schema == "openpep/ai-bench-snomed-coding@1" else { throw OpenAITextIssue.invalidResponse }
        return file.cases
    }

    static func attributeCases() throws -> [AttributeCase] {
        struct File: Decodable { let schema: String; let cases: [AttributeCase] }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: root.appending(path: "fact-attributes.json")))
        guard file.schema == "openpep/ai-bench-fact-attributes@1" else { throw OpenAITextIssue.invalidResponse }
        return file.cases
    }

    @Test("every accepted SNOMED code exists in the bundled IPS terminology with a fitting hierarchy")
    func codingFixtureIsValid() throws {
        let terms = try #require(PatientIPSTerminology.bundled)
        let cases = try Self.codingCases()
        #expect(cases.count == 41)
        #expect(Set(cases.map(\.label)).count == cases.count)
        for item in cases {
            #expect(item.kind == .problem || item.kind == .procedure, "\(item.label)")
            for code in item.accepted {
                let name = try #require(terms.names[code], "\(item.label): \(code)")
                let fits = item.kind == .problem
                    ? ["(disorder)", "(finding)", "(situation)"].contains { name.hasSuffix($0) }
                    : ["(procedure)", "(regime/therapy)"].contains { name.hasSuffix($0) }
                #expect(fits, "\(item.label): \(name)")
            }
        }
    }

    @Test("attribute fixture uses only the values allowed by the extraction schema")
    func attributeFixtureIsValid() throws {
        let allowed: [String: Set<String>] = [
            "clinicalStatus": ["active", "resolved", "unknown"],
            "certainty": ["confirmed", "suspected", "refuted", "unknown"],
            "medicationUse": ["reported", "prescribed", "unknown"],
            "eventStatus": ["completed", "planned", "unknown"],
        ]
        let cases = try Self.attributeCases()
        #expect(cases.count == 16)
        for item in cases {
            #expect(!item.expected.isEmpty, "\(item.label)")
            for (field, value) in item.expected {
                #expect(allowed[field]?.contains(value) == true, "\(item.label): \(field)=\(value)")
            }
        }
    }

    /// Linha de base do método atual: correspondência exata com termos em inglês e apelidos locais.
    @Test("baseline: the current exact matcher codes few Portuguese labels")
    func currentMatcherBaseline() throws {
        let terms = try #require(PatientIPSTerminology.bundled)
        var score = CodingScore()
        for item in try Self.codingCases() {
            score.add(predicted: terms.match(label: item.label, kind: item.kind)?.code, accepted: item.accepted)
        }
        #expect(score == CodingScore(correct: 7, correctAbstention: 2, wrong: 0, missed: 32), "\(score)")
    }

    /// Linha de base nos fatos da demonstração: quantos problemas e procedimentos saem com código.
    @Test("baseline: demo facts coded by the current matcher")
    func demoFactsBaseline() throws {
        let terms = try #require(PatientIPSTerminology.bundled)
        var codable = 0, coded = 0, other = 0
        for response in SyntheticPatientWikiResponses.responses {
            let object = try #require(try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
            for fact in try #require(object["facts"] as? [[String: Any]]) {
                let kind = try #require(PatientWikiFactKind(rawValue: fact["kind"] as? String ?? ""))
                let label = try #require(fact["label"] as? String)
                guard kind == .problem || kind == .procedure else { other += 1; continue }
                codable += 1
                if terms.match(label: label, kind: kind) != nil { coded += 1 }
            }
        }
        #expect(codable == 52 && coded == 4 && other == 145, "problemas e procedimentos \(codable), codificados \(coded), outros \(other)")
    }

    /// Tempo de uma geração da wiki atual para um cenário da demonstração. Não roda nos gates;
    /// `make mac-bench` lê a chave do `.env` local.
    @Test("live: current wiki generation latency", .enabled(if: ProcessInfo.processInfo.environment["OPENPEP_LIVE_BENCH"] == "1"))
    func liveWikiGeneration() async throws {
        let environment = ProcessInfo.processInfo.environment
        let key = try #require(environment["OPENAI_API_KEY"], "OPENAI_API_KEY ausente")
        let model = environment["OPENPEP_BENCH_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? AITextSettings.defaultModel
        let scenario = try #require(SyntheticPatientScenarios.patients.first)
        let input = scenario.encounters.enumerated().map { index, encounter in
            "[F\(index + 1)] Consulta finalizada · há \(encounter.daysAgo) dias · Finalizada\n\(encounter.body)"
        }.joined(separator: "\n\n") + "\n\nCorreções humanas (orientações separadas; não criam diagnóstico confirmado):\n"
        let started = ContinuousClock.now
        let result = try await OpenAITextService().respond(input: input, instructions: PatientWikiGeneration.instructions,
                                                           model: model, apiKey: key, responseFormat: .patientWiki)
        let elapsed = ContinuousClock.now - started
        print("[bench] wiki \(scenario.name): \(elapsed) · modelo \(result.model) · entrada \(input.count) caracteres")
        #expect(!result.text.isEmpty)
    }
}
