// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI
import Testing
@testable import OpenPEP

@MainActor private final class OverviewRequests {
    var count = 0
}

@Suite("Patient page summary and open items")
@MainActor struct PatientOverviewTests {
    private let valid = """
    {"summary":{"text":"Arquiteta de 34 anos com cefaleia recorrente ligada a prazos e sono curto. Avaliação oftalmológica indicada.","sources":["F1","F2"]},
     "pending":[{"text":"Resultado da avaliação oftalmológica, indicada em 24/11/2026","sources":["F2"]}]}
    """

    @Test("a well-formed answer is accepted with its sources")
    func decodesValidAnswer() throws {
        let generation = try PatientOverviewGeneration.decode(valid, sourceCount: 2)
        #expect(generation.pending.count == 1)
        #expect(generation.summary.sources == ["F1", "F2"])
    }

    @Test("answers that break the contract are rejected and the previous summary is kept")
    func rejectsInvalidAnswers() {
        let long = Array(repeating: "palavra", count: 81).joined(separator: " ")
        let nine = Array(repeating: #"{"text":"Pendência","sources":["F1"]}"#, count: 9).joined(separator: ",")
        for answer in [
            #"{"summary":{"text":"\#(long)","sources":["F1"]},"pending":[]}"#,
            #"{"summary":{"text":"Resumo com marcador [F1].","sources":["F1"]},"pending":[]}"#,
            #"{"summary":{"text":"Resumo.","sources":["F3"]},"pending":[]}"#,
            #"{"summary":{"text":"Resumo.","sources":[]},"pending":[]}"#,
            #"{"summary":{"text":"Resumo.","sources":["F1"]},"pending":[\#(nine)]}"#,
            #"{"summary":{"text":"Resumo.","sources":["F1","F1"]},"pending":[]}"#,
            "não é JSON",
        ] {
            #expect(throws: OpenAITextIssue.invalidResponse) {
                try PatientOverviewGeneration.decode(answer, sourceCount: 2)
            }
        }
    }

    @Test("the summary is rewritten only when its sources or prompt change")
    func regenerationRule() throws {
        let generation = try PatientOverviewGeneration.decode(valid, sourceCount: 2)
        let fingerprint = String(repeating: "a", count: 64)
        let saved = overview(generation, fingerprint: fingerprint, patientID: "pt_x")
        #expect(PatientOverview.needsGeneration(nil, sourceFingerprint: fingerprint))
        #expect(!PatientOverview.needsGeneration(saved, sourceFingerprint: fingerprint))
        #expect(PatientOverview.needsGeneration(saved, sourceFingerprint: String(repeating: "b", count: 64)))
        #expect(!PatientOverview.needsGeneration(nil, sourceFingerprint: nil))
        #expect(saved.firstSentence == "Arquiteta de 34 anos com cefaleia recorrente ligada a prazos e sono curto.")
    }

    @Test("the saved summary survives reopening, refuses a stale write and tolerates a damaged file")
    func storeRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "overview-store-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try SyntheticReleaseSeeder().seed(in: root, at: Date())
        let patient = try #require(vault.patients.first)
        let store = PatientWikiStore()
        #expect(try store.loadOverview(for: patient).overview == nil)
        let saved = overview(try PatientOverviewGeneration.decode(valid, sourceCount: 2),
                             fingerprint: String(repeating: "c", count: 64), patientID: patient.patientID)
        try store.saveOverview(saved, for: patient, expectedData: nil, validateSources: {})
        let loaded = try store.loadOverview(for: patient)
        #expect(loaded.overview == saved)
        #expect(throws: (any Error).self) {
            try store.saveOverview(saved, for: patient, expectedData: nil, validateSources: {})
        }
        let url = patient.url.appending(path: "wiki/\(PatientOverview.fileName)")
        try Data("{".utf8).write(to: url)
        let damaged = try store.loadOverview(for: patient)
        #expect(damaged.overview == nil && damaged.data != nil)
    }

    @Test("opening the page writes the summary once and reuses it while the sources are unchanged")
    func generatesOnceAndReuses() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "overview-view-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try SyntheticReleaseSeeder().seed(in: root, at: Date())
        let patient = try #require(vault.patients.first)
        let suite = "overview-view-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: AITextSettings.enabledKey)
        defaults.set(true, forKey: AITextSettings.autoWikiKey)
        let requests = OverviewRequests()
        let answer = valid
        let requester: PatientWikiView.TextRequester = { _, instructions, format in
            requests.count += 1
            #expect(format == .patientOverview)
            #expect(instructions == AIPromptCatalog.patientOverview.instructions)
            return OpenAITextResult(text: answer, model: "synthetic-model", responseID: "resp_synthetic")
        }
        let context = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                            vaultURL: vault.url, authorizationURL: root)
        for _ in 0..<2 {
            let host = NSHostingView(rootView: PatientOverviewView(patient: patient, context: context,
                canWrite: true, textRequester: requester).defaultAppStorage(defaults).frame(width: 800))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            var waited = 0
            while waited < 30, try PatientWikiStore().loadOverview(for: patient).overview == nil {
                try await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            try await Task.sleep(for: .milliseconds(500))
            window.contentView = nil
        }
        #expect(requests.count == 1)
        let saved = try #require(try PatientWikiStore().loadOverview(for: patient).overview)
        #expect(saved.model == "synthetic-model" && saved.pending.count == 1)
        #expect(saved.promptVersion == AIPromptCatalog.patientOverview.id)
    }

    private func overview(_ generation: PatientOverviewGeneration, fingerprint: String,
                          patientID: String) -> PatientOverview {
        PatientOverview(schema: PatientOverview.currentSchema, patientID: patientID, sourceFingerprint: fingerprint,
            promptVersion: AIPromptCatalog.patientOverview.id, model: "synthetic-model",
            generatedAt: "2026-12-01T12:00:00Z",
            sources: [PatientWikiSource(id: "a", path: "a", sha256: String(repeating: "0", count: 64)),
                      PatientWikiSource(id: "b", path: "b", sha256: String(repeating: "1", count: 64))],
            summary: generation.summary, pending: generation.pending)
    }
}
