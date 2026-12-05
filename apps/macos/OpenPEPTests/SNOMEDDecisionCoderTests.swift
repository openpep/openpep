// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("AI-DECISION-002 SNOMED coding by decision model")
struct SNOMEDDecisionCoderTests {
    /// Busca local de candidatos com a ponte simulada do banco de casos: o conceito aceito precisa
    /// estar entre os candidatos oferecidos ao modelo de decisão.
    @Test("candidate recall over the benchmark with the simulated English bridge")
    func candidateRecall() throws {
        let terms = try #require(PatientIPSTerminology.bundled)
        var found = 0, codable = 0, missing: [String] = []
        for item in try AIBenchmarkTests.codingCases() where !item.accepted.isEmpty {
            codable += 1
            let candidates = terms.candidates(for: item.english + [item.label], kind: item.kind,
                                              limit: SNOMEDDecisionCoder.maximumCandidates)
            if candidates.contains(where: { item.accepted.contains($0.code) }) { found += 1 } else { missing.append(item.label) }
            #expect(candidates.allSatisfy { PatientIPSTerminology.fits($0.name, kind: item.kind) })
        }
        print("[bench] recall local de candidatos: \(found)/\(codable); fora: \(missing)")
        #expect(codable == 39)
        #expect(found == codable, "recall \(found)/\(codable); fora: \(missing)")
    }

    @Test("a perfect decision over the candidates beats the exact matcher baseline")
    func codingWithPerfectDecision() async throws {
        let terms = try #require(PatientIPSTerminology.bundled)
        let cases = try AIBenchmarkTests.codingCases()
        let english = Dictionary(uniqueKeysWithValues: cases.map { ($0.label, $0.english) })
        let accepted = Dictionary(uniqueKeysWithValues: cases.map { ($0.label, $0.accepted) })
        let items = cases.map { SNOMEDDecisionCoder.Item(label: $0.label, kind: $0.kind) }
        let codings = try await SNOMEDDecisionCoder(terminology: terms).code(items,
            bridge: { _ in english },
            decide: { _, questions in
                // Um decisor perfeito: escolhe o conceito aceito quando ele está entre as opções.
                var answers: [String: DecisionAnswer] = [:]
                for case let .choice(name, instructions, options) in questions {
                    let label = cases.first { instructions.contains("\"\($0.label)\"") }?.label ?? ""
                    let pick = options.first { accepted[label]?.contains($0.value) == true }?.value ?? SNOMEDDecisionCoder.none
                    answers[name] = .choice(value: pick, confidence: 0.9, probabilities: [pick: 0.9])
                }
                return DecisionResult(provider: .openAI, model: "gpt-6-luna", answers: answers, inputTokens: nil)
            })
        var score = AIBenchmarkTests.CodingScore()
        for item in cases { score.add(predicted: codings[item.label]?.code, accepted: item.accepted) }
        print("[bench] decisor perfeito sobre os candidatos: \(score)")
        #expect(score.correct == 39 && score.wrong == 0 && score.correctAbstention == 2, "\(score)")
        let coding = try #require(codings["Hipertensão"])
        #expect(coding.mapping == "decision/openAI/gpt-6-luna@1" && coding.probability == 0.9)
        try PatientIPSTerminology.validate(coding, label: "Hipertensão", kind: .problem)
    }

    @Test("low probability, none and refusal leave the label uncoded")
    func thresholdAndAbstention() async throws {
        let terms = try #require(PatientIPSTerminology.bundled)
        let items = [SNOMEDDecisionCoder.Item(label: "Hipertensão", kind: .problem),
                     SNOMEDDecisionCoder.Item(label: "Asma", kind: .problem),
                     SNOMEDDecisionCoder.Item(label: "Dor lombar", kind: .problem),
                     SNOMEDDecisionCoder.Item(label: "Peso", kind: .measurement)]
        let bridge: SNOMEDDecisionCoder.Bridge = { _ in
            ["Hipertensão": ["Hypertension"], "Asma": ["Asthma"], "Dor lombar": ["Low back pain"]]
        }
        let codings = try await SNOMEDDecisionCoder(terminology: terms).code(items, bridge: bridge,
            decide: { _, questions in
                #expect(questions.count == 3)
                var answers: [String: DecisionAnswer] = [:]
                for (index, question) in questions.enumerated() {
                    guard case let .choice(name, _, options) = question else { continue }
                    switch index {
                    case 0: answers[name] = .choice(value: options[0].value, confidence: 0.4, probabilities: [options[0].value: 0.4])
                    case 1: answers[name] = .choice(value: SNOMEDDecisionCoder.none, confidence: 0.9, probabilities: [:])
                    default: answers[name] = .refusal
                    }
                }
                return DecisionResult(provider: .jev, model: "jev-1.14.0", answers: answers, inputTokens: nil)
            })
        #expect(codings.isEmpty)
    }

    @Test("a decision coding is valid only for a bundled concept in the right hierarchy")
    func validation() throws {
        let coding = PatientIPSCoding(system: PatientIPSTerminology.system, version: PatientIPSTerminology.version,
            code: "38341003", display: "Hypertensive disorder, systemic arterial (disorder)",
            mapping: "decision/openAI/gpt-6-luna@1", probability: 0.8)
        try PatientIPSTerminology.validate(coding, label: "Pressão alta", kind: .problem)
        var wrongKind = coding
        #expect(throws: (any Error).self) { try PatientIPSTerminology.validate(wrongKind, label: "X", kind: .procedure) }
        wrongKind = PatientIPSCoding(system: coding.system, version: coding.version, code: "38341003",
            display: "Outro nome", mapping: coding.mapping, probability: 0.8)
        #expect(throws: (any Error).self) { try PatientIPSTerminology.validate(wrongKind, label: "X", kind: .problem) }
        let invented = PatientIPSCoding(system: coding.system, version: coding.version, code: "123",
            display: "Invented (disorder)", mapping: coding.mapping, probability: 0.8)
        #expect(throws: (any Error).self) { try PatientIPSTerminology.validate(invented, label: "X", kind: .problem) }
        let noProbability = PatientIPSCoding(system: coding.system, version: coding.version, code: coding.code,
            display: coding.display, mapping: coding.mapping)
        #expect(throws: (any Error).self) { try PatientIPSTerminology.validate(noProbability, label: "X", kind: .problem) }
    }

    @Test("the bridge sends only numbered labels and keeps at most three terms per label")
    func bridgeContract() throws {
        let items = [SNOMEDDecisionCoder.Item(label: "Hipertensão", kind: .problem),
                     SNOMEDDecisionCoder.Item(label: "Fisioterapia", kind: .procedure)]
        #expect(SNOMEDDecisionCoder.bridgeInput(items) == "1. [problema] Hipertensão\n2. [procedimento] Fisioterapia")
        let decoded = try SNOMEDDecisionCoder.decodeBridge(
            #"{"items":[{"index":"1","terms":["Hypertension","Hypertensive disorder","High blood pressure","Extra"]},{"index":"2","terms":["Physiotherapy"]}]}"#,
            items: items)
        #expect(decoded == ["Hipertensão": ["Hypertension", "Hypertensive disorder", "High blood pressure"],
                            "Fisioterapia": ["Physiotherapy"]])
        #expect(throws: (any Error).self) {
            try SNOMEDDecisionCoder.decodeBridge(#"{"items":[{"index":"3","terms":["X"]}]}"#, items: items)
        }
    }

    @Test("binding keeps exact matches, fills uncoded labels, drops invalid codings and keeps the fact ID")
    func bindingUsesDecisionCodings() throws {
        let patientID = "pt_0198f700-0000-7000-8000-000000000192"
        let record = PatientRecord(schema: "openpep/patient@1", patientID: patientID,
            status: .active, fullName: "Pessoa Sintética da Codificação", preferredName: nil,
            birthDate: nil, contacts: [], identifiers: [], alerts: [],
            createdAt: "2026-09-01T12:00:00Z", updatedAt: "2026-09-01T12:00:00Z",
            archivedAt: nil, extensions: [:])
        let patient = PatientSummary(patientID: patientID, url: URL(fileURLWithPath: "/synthetic/" + patientID),
            record: record, rawAssets: [], encounters: [])
        let entry = PatientHistoryEntry(id: "enc_0198f700-0000-7000-8000-000000000192",
            title: "Consulta sintética", timestamp: "2026-09-01T12:00:00Z", status: "Finalizada",
            text: "Pressão alta em acompanhamento. Asma desde a infância.",
            source: "content/notes/final/synthetic.md", assetID: nil, issue: nil)
        let context = try PatientWikiContext.make(patient: patient, entries: [entry], corrections: "")
        var pressure = PatientWikiFactDraft(kind: .problem, label: "Pressão alta", text: "Relato sintético.",
                                            source: "F1", quote: "Pressão alta em acompanhamento.")
        pressure.ips = PatientIPSDetails()
        var asthma = PatientWikiFactDraft(kind: .problem, label: "Asma", text: "Relato sintético.",
                                          source: "F1", quote: "Asma desde a infância.")
        asthma.ips = PatientIPSDetails()
        func coding(_ code: String, _ display: String, _ probability: Double, model: String = "gpt-6-luna") -> PatientIPSCoding {
            PatientIPSCoding(system: PatientIPSTerminology.system, version: PatientIPSTerminology.version,
                             code: code, display: display, mapping: "decision/openAI/\(model)@1", probability: probability)
        }
        let hypertension = coding("38341003", "Hypertensive disorder, systemic arterial (disorder)", 0.9)
        let facts = try PatientWikiFact.bind([pressure, asthma], to: context, codings: [
            "Pressão alta": hypertension,
            "Asma": coding("38341003", "Hypertensive disorder, systemic arterial (disorder)", 0.99),
        ])
        #expect(facts[0].terminology == hypertension)
        // The local alias for "Asma" wins over any decision coding.
        #expect(facts[1].terminology?.code == "195967001" && facts[1].terminology?.mapping == "openpep-pt-labels@1")
        let invalid = try PatientWikiFact.bind([pressure], to: context,
            codings: ["Pressão alta": coding("38341003", "Outro nome", 0.9)])
        #expect(invalid[0].terminology == nil)
        let other = try PatientWikiFact.bind([pressure], to: context,
            codings: ["Pressão alta": coding("38341003", hypertension.display, 0.73, model: "jev-1.14.0")])
        #expect(Set([facts[0].id, invalid[0].id, other[0].id]).count == 1)
        #expect(PatientIPSFactGroup.sameEvidence(facts[0], other[0]))
        let partial = try PatientWikiFact.bindPartially([pressure], to: context, codings: ["Pressão alta": hypertension])
        #expect(partial.facts.first?.terminology == hypertension)
    }

    @Test("an edit keeps a decision coding only while the label and kind stay the same")
    func editRetainsDecisionCoding() throws {
        let coding = PatientIPSCoding(system: PatientIPSTerminology.system, version: PatientIPSTerminology.version,
            code: "38341003", display: "Hypertensive disorder, systemic arterial (disorder)",
            mapping: "decision/openAI/gpt-6-luna@1", probability: 0.8)
        let draft = PatientWikiFactDraft(kind: .problem, label: "Pressão alta", text: "", source: "F1", quote: "")
        #expect(PatientIPSTerminology.retained(coding, from: draft, for: draft) == coding)
        var renamed = draft
        renamed.label = "Hipertensão arterial"
        // Renaming drops the decision coding; the local alias then applies.
        #expect(PatientIPSTerminology.retained(coding, from: draft, for: renamed)?.mapping == "openpep-pt-labels@1")
        renamed.label = "Outro rótulo"
        #expect(PatientIPSTerminology.retained(coding, from: draft, for: renamed) == nil)
    }

    @Test("decision coding stays off until chosen, needs OpenAI text and is turned off by local mode")
    @MainActor func settingsGate() throws {
        let defaults = try #require(UserDefaults(suiteName: "openpep.tests.decision.\(UUID().uuidString)"))
        #expect(AITextSettings.decisionProvider(defaults) == nil)
        defaults.set(true, forKey: AITextSettings.decisionCodingKey)
        #expect(AITextSettings.decisionProvider(defaults) == nil)
        defaults.set(true, forKey: AITextSettings.enabledKey)
        #expect(AITextSettings.decisionProvider(defaults) == .openAI)
        defaults.set(true, forKey: AITextSettings.decisionJevKey)
        #expect(AITextSettings.decisionProvider(defaults) == .jev)
        #expect(!FirstRunSetup.cloudKeys.contains(AITextSettings.decisionCodingKey))
        FirstRunSetup.useLocal(defaults: defaults)
        #expect(AITextSettings.decisionProvider(defaults) == nil && !defaults.bool(forKey: AITextSettings.decisionJevKey))
        #expect(throws: (any Error).self) { try JevKeyInput.normalized("curta") }
        #expect(throws: (any Error).self) { try JevKeyInput.normalized("chave com espaços e acentuação") }
        #expect(try JevKeyInput.normalized("  ts_synthetic-0123456789abcdef \n") == "ts_synthetic-0123456789abcdef")
    }

    /// Codificação real do banco de casos. Só com `OPENPEP_LIVE_BENCH=1` e chaves no ambiente.
    @Test("live: decision coding over the benchmark", .enabled(if: ProcessInfo.processInfo.environment["OPENPEP_LIVE_BENCH"] == "1"))
    func liveCoding() async throws {
        let environment = ProcessInfo.processInfo.environment
        let terms = try #require(PatientIPSTerminology.bundled)
        let cases = try AIBenchmarkTests.codingCases()
        let openAIKey = try #require(environment["OPENAI_API_KEY"].flatMap { $0.isEmpty ? nil : $0 },
                                     "a ponte em inglês usa a OpenAI")
        let model = environment["OPENPEP_BENCH_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? AITextSettings.defaultModel
        let items = cases.map { SNOMEDDecisionCoder.Item(label: $0.label, kind: $0.kind) }
        // Ponte real, uma vez para todos os provedores.
        var started = ContinuousClock.now
        let bridged = try await OpenAITextService().respond(input: SNOMEDDecisionCoder.bridgeInput(items),
            instructions: AIPromptCatalog.snomedSearchTerms.instructions, model: model, apiKey: openAIKey,
            responseFormat: .snomedSearchTerms)
        let english = try SNOMEDDecisionCoder.decodeBridge(bridged.text, items: items)
        print("[bench] ponte em inglês: \(ContinuousClock.now - started) · modelo \(bridged.model)")
        var found = 0
        for item in cases where !item.accepted.isEmpty {
            let candidates = terms.candidates(for: (english[item.label] ?? []) + [item.label], kind: item.kind,
                                              limit: SNOMEDDecisionCoder.maximumCandidates)
            if candidates.contains(where: { item.accepted.contains($0.code) }) { found += 1 }
        }
        print("[bench] recall com a ponte real: \(found)/39")
        var providers: [(DecisionProvider, String)] = [(.openAI, openAIKey)]
        if let key = environment["TYPESAFE_API_KEY"], !key.isEmpty { providers.append((.jev, key)) }
        for (provider, key) in providers {
            started = ContinuousClock.now
            if provider == .jev { _ = try JevKeyInput.normalized(key) }
            let codings = try await SNOMEDDecisionCoder(terminology: terms).code(items,
                bridge: { _ in english },
                decide: { state, questions in
                    try await DecisionService().decide(state: state, questions: questions, provider: provider, apiKey: key)
                })
            // The app revalidates every coding; a real model name must pass the same check.
            for item in cases { if let coding = codings[item.label] { try PatientIPSTerminology.validate(coding, label: item.label, kind: item.kind) } }
            var score = AIBenchmarkTests.CodingScore()
            for item in cases { score.add(predicted: codings[item.label]?.code, accepted: item.accepted) }
            for item in cases {
                guard let coding = codings[item.label], !item.accepted.contains(coding.code) else { continue }
                print("[bench]   errado em \(provider.rawValue): \(item.label) → \(coding.display) p=\(coding.probability ?? 0)")
            }
            print("[bench] SNOMED \(provider.rawValue): \(score) · \(ContinuousClock.now - started)")
        }
    }
}
