// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// Full rebuild versus one incremental ingest, with the real model, on a demo patient that receives
/// one new synthetic note: first the ingest onto the frozen wiki, then a rebuild of that same state.
/// Prints time and tokens of each. Never runs in the gates; `make mac-bench` reads the key from `.env`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENPEP_LIVE_BENCH"] == "1"))
@MainActor
struct PatientWikiIngestBenchTests {
    @Test func rebuildVersusIngest() async throws {
        let environment = ProcessInfo.processInfo.environment
        let key = try #require(environment["OPENAI_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }, "OPENAI_API_KEY ausente")
        let model = environment["OPENPEP_BENCH_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? AITextSettings.defaultModel
        let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-ingest-bench-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let vault = try SyntheticReleaseSeeder().seed(in: parent, at: Date())
        let scenario = try #require(SyntheticPatientScenarios.patients.first)
        var patient = try #require(vault.patients.first { $0.displayName == scenario.name })
        let history = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                            vaultURL: vault.url, authorizationURL: vault.url)

        // One new synthetic note, through the app's own writers.
        let now = Date()
        let identity = try ClinicalDraftCreationIdentity.generate(at: now)
        _ = try ClinicalDraftCreator().create(in: patient, identity: identity, startedAt: now)
        func reload() throws -> PatientSummary {
            try #require(try VaultReader().open(vault.url).patients.first { $0.patientID == patient.patientID })
        }
        patient = try reload()
        let draft = try #require(patient.encounters.first { $0.metadata.encounterID == identity.encounterID })
        _ = try ClinicalDraftSaver().save(encounter: draft, patientID: patient.patientID, body: """
            Retorno sintético de acompanhamento.
            Refere um episódio leve de cefaleia na última semana, sem sinais de alarme.
            Avaliação oftalmológica realizada, sem alterações.
            Mantém pausas no trabalho e hidratação. Retorno em 3 meses.
            """, updatedAt: now.addingTimeInterval(1))
        patient = try reload()
        let saved = try #require(patient.encounters.first { $0.metadata.encounterID == identity.encounterID })
        _ = try ClinicalFinalizer().finalize(patient: patient, encounter: saved,
            identity: try FinalizationIdentity.generate(at: now), finalizedAt: now.addingTimeInterval(2))

        let requester: PatientWikiUpdater.TextRequester = { input, instructions, format in
            try await OpenAITextService().respond(input: input, instructions: instructions, model: model, apiKey: key,
                                                  responseFormat: format)
        }
        let updater = PatientWikiUpdater(requester: requester, coder: nil)
        var rows: [String] = []
        for (label, mode) in [("ingest", PatientWikiUpdateMode.automatic), ("rebuild", .rebuild)] {
            let started = ContinuousClock.now
            let outcome = try await updater.run(history, mode: mode)
            let elapsed = ContinuousClock.now - started
            #expect(outcome.kind?.rawValue == label, "\(label): \(String(describing: outcome.kind))")
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let tokens = outcome.wikiUsage.map { "\($0.inputTokens) | \($0.outputTokens)" } ?? "não informado | não informado"
            rows.append("[bench] | \(label) | \(String(format: "%.1f", seconds)) s | \(tokens) | "
                        + "\(outcome.sentSourceCount) fontes | \(outcome.inputCharacters) caracteres |")
        }
        print("[bench] wiki de \(scenario.name), modelo \(model), uma nota nova")
        print("[bench] | tipo | tempo | tokens de entrada | tokens de saída | fontes enviadas | entrada |")
        rows.forEach { print($0) }
        let log = try String(contentsOf: patient.url.appending(path: "wiki/log.md"), encoding: .utf8)
        #expect(log.contains("- Tipo: ingest\n") && log.contains("- Tipo: rebuild · motivo: pedida\n"))
    }
}
