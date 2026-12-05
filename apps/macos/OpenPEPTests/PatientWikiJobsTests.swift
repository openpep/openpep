// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import OpenPEP

@Suite("Patient wiki jobs", .serialized)
@MainActor
struct PatientWikiJobsTests {
    @Test("each record flow starts a background update only with the switch on")
    func writePointsRespectTheSwitch() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        let requester = ScriptedWikiRequester()
        let jobs = fixture.jobs(requester)
        defer { jobs.setVault(nil, authorization: nil) }

        // Off: no flow sends anything, and nothing waits in a queue.
        fixture.defaults.set(false, forKey: AITextSettings.backgroundWikiKey)
        let encounter = try fixture.finalizeNote(1)
        try fixture.addAddendum(to: encounter, 1)
        try fixture.addComplementaryNote(1)
        try fixture.importDocument(1)
        try await Task.sleep(for: .milliseconds(400))
        #expect(await requester.calls() == 0)
        #expect(!jobs.isBusy(fixture.patient.url))

        // On: every flow starts exactly one run, which publishes the wiki.
        fixture.defaults.set(true, forKey: AITextSettings.backgroundWikiKey)
        let flows: [(String, () throws -> Void)] = [
            ("nota final", { _ = try fixture.finalizeNote(2) }),
            ("adendo", { try fixture.addAddendum(to: encounter, 2) }),
            ("nota complementar", { try fixture.addComplementaryNote(2) }),
            ("documento importado", { try fixture.importDocument(2) }),
        ]
        for (index, flow) in flows.enumerated() {
            try flow.1()
            try await wikiWaitUntil { await requester.calls() == index + 1 && !jobs.isBusy(fixture.patient.url) }
            #expect(await requester.calls() == index + 1, "\(flow.0)")
            let summary = try PatientWikiStore().load(for: fixture.patient).summary
            #expect(summary?.sourceFingerprint == (try fixture.context().fingerprint), "\(flow.0)")
        }
        let log = try String(contentsOf: fixture.patient.url.appending(path: "wiki/log.md"), encoding: .utf8)
        // The first run has no wiki to extend; the addendum amends a cited note and the complementary note
        // can retract text, so both rebuild; the document only adds a source, so it is ingested.
        #expect(log.components(separatedBy: "\n## ").count - 1 == 4)
        #expect(log.components(separatedBy: "- Tipo: ingest\n").count - 1 == 1)
        #expect(log.contains("- Tipo: rebuild\n") && log.contains("- Tipo: rebuild · motivo: adendo a nota citada\n")
                && log.contains("- Tipo: rebuild · motivo: correções alteradas\n"))
    }

    @Test("triggers during a run become one more run, and a change during it is retried, not reported")
    func coalescesAndRetriesAConflict() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        fixture.defaults.set(true, forKey: AITextSettings.backgroundWikiKey)
        let requester = ScriptedWikiRequester(delay: .milliseconds(300))
        let jobs = fixture.jobs(requester)
        defer { jobs.setVault(nil, authorization: nil) }

        // Three quick triggers: one run.
        for _ in 0..<3 { PatientClinicalChange.post(for: fixture.patient, sourceWrite: true) }
        try await wikiWaitUntil { await requester.calls() == 1 }
        // Two records saved while it runs: the run is refused at publication and one more run follows.
        try fixture.addComplementaryNote(1)
        try fixture.addComplementaryNote(2)
        try await wikiWaitUntil { await requester.calls() >= 2 && !jobs.isBusy(fixture.patient.url) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await requester.calls() == 2)
        let status = jobs.status(for: fixture.patient.url)
        #expect(!status.failed && status.message == "A narrativa foi atualizada, mas a IA não retornou itens para os cards do IPS. Confira as fontes antes de concluir a revisão.")
        #expect(try PatientWikiStore().load(for: fixture.patient).summary?.sourceFingerprint == fixture.context().fingerprint)
    }

    @Test("a job keeps running after its screen closes and publishes")
    func jobOutlivesTheScreen() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        let requester = ScriptedWikiRequester(delay: .milliseconds(400))
        let jobs = fixture.jobs(requester)
        defer { jobs.setVault(nil, authorization: nil) }
        let hosting = NSHostingView(rootView: AnyView(PatientWikiView(patient: fixture.patient, context: fixture.history,
            canWrite: true, automaticallyUpdates: false)
            .environment(\.patientWikiJobs, jobs).defaultAppStorage(fixture.defaults)))
        hosting.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        jobs.enqueue(fixture.history, patientURL: fixture.patient.url, mode: .update)
        try await wikiWaitUntil { await requester.calls() == 1 }
        window.contentView = nil
        window.orderOut(nil)
        try await wikiWaitUntil { !jobs.isBusy(fixture.patient.url) }
        #expect(try PatientWikiStore().load(for: fixture.patient).summary?.overview == "Resumo sintético de teste.")
    }

    @Test("turning text processing off or closing the vault cancels the job and keeps the wiki")
    func disablingOrClosingCancels() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        let requester = ScriptedWikiRequester(delay: .seconds(3))
        let jobs = fixture.jobs(requester)
        defer { jobs.setVault(nil, authorization: nil) }

        jobs.enqueue(fixture.history, patientURL: fixture.patient.url, mode: .update)
        try await wikiWaitUntil { await requester.calls() == 1 }
        fixture.defaults.set(false, forKey: AITextSettings.enabledKey)
        try await wikiWaitUntil { !jobs.isBusy(fixture.patient.url) }
        #expect(jobs.status(for: fixture.patient.url).message?.contains("desativada") == true)
        #expect(try PatientWikiStore().load(for: fixture.patient).summary == nil)

        fixture.defaults.set(true, forKey: AITextSettings.enabledKey)
        jobs.enqueue(fixture.history, patientURL: fixture.patient.url, mode: .update)
        try await wikiWaitUntil { await requester.calls() == 2 }
        jobs.setVault(nil, authorization: nil)
        try await wikiWaitUntil { !jobs.isBusy(fixture.patient.url) }
        #expect(try PatientWikiStore().load(for: fixture.patient).summary == nil)
        // With no vault, a saved record starts nothing.
        fixture.defaults.set(true, forKey: AITextSettings.backgroundWikiKey)
        try fixture.addComplementaryNote(1)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await requester.calls() == 2)
    }

    @Test("a failed automatic run on an open screen is not retried by its own end")
    func failureDoesNotLoopOnTheScreen() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        fixture.defaults.set(true, forKey: AITextSettings.autoWikiKey)
        let requester = ScriptedWikiRequester(fails: true)
        let jobs = fixture.jobs(requester)
        defer { jobs.setVault(nil, authorization: nil) }
        try fixture.finalizeNote(1)
        let view = PatientWikiView(patient: fixture.patient, context: fixture.history, canWrite: true,
                                   automaticallyUpdates: true, textRequester: requester.closure)
        let hosting = NSHostingView(rootView: AnyView(view.environment(\.patientWikiJobs, jobs)
            .defaultAppStorage(fixture.defaults)))
        hosting.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil }
        try await wikiWaitUntil { await requester.calls() == 1 && !jobs.isBusy(fixture.patient.url) }
        try await Task.sleep(for: .milliseconds(1_500))
        #expect(await requester.calls() == 1)
        #expect(jobs.status(for: fixture.patient.url).failed)
    }

    @Test("an error stays for the screen until the next run")
    func errorsAreKept() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        let requester = ScriptedWikiRequester(fails: true)
        let jobs = fixture.jobs(requester)
        defer { jobs.setVault(nil, authorization: nil) }
        jobs.enqueue(fixture.history, patientURL: fixture.patient.url, mode: .update)
        try await wikiWaitUntil { await requester.calls() == 1 && !jobs.isBusy(fixture.patient.url) }
        let status = jobs.status(for: fixture.patient.url)
        #expect(status.failed && status.phase == .idle)
        #expect(status.message == "Falha sintética do provedor.")
    }

    @Test("a published wiki, a rejection and reopening the vault rebuild the concept pages")
    func publicationRebuildsConcepts() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        let response = ##"{"overview":{"text":"Resumo sintético de teste.","sources":["F1"]},"pages":[{"path":"index.md","title":"Índice","markdown":"# Índice\n\n- [Resumo](summary.md)","sources":[]},{"path":"summary.md","title":"Resumo","markdown":"# Resumo\n\nTexto sintético. [F1]","sources":["F1"]}],"facts":[{"kind":"problem","label":"Pressão arterial","text":"Pressão documentada.","source":"F1","quote":"Pressão 120/80 mmHg.","date":"","clinicalStatus":"unknown","certainty":"unknown","medicationUse":"unknown","dosage":"","measurement":"","value":"","unit":"","method":"","observationStatus":"unknown"}]}"##
        let requester = ScriptedWikiRequester(responses: [response])
        let jobs = fixture.jobs(requester)
        defer { jobs.setVault(nil, authorization: nil) }
        let concept = fixture.vault.url.appending(path: "wiki/conceitos/problemas/pressao-arterial.md")
        try fixture.finalizeNote(1)
        // Opening the vault built nothing: no patient has a wiki yet.
        try await Task.sleep(for: .milliseconds(300))
        #expect(jobs.conceptRevision == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.vault.url.appending(path: "wiki").path))

        jobs.enqueue(fixture.history, patientURL: fixture.patient.url, mode: .update)
        try await wikiWaitUntil { !jobs.isBusy(fixture.patient.url) && jobs.conceptRevision == 1 }
        let header = try conceptHeader(try PatientWikiStore().tree(at: concept.deletingLastPathComponent()
            .deletingLastPathComponent()), "problemas/pressao-arterial.md")
        #expect(header.backlinks.map(\.patientID) == [fixture.patient.patientID])

        // Rejecting the fact is a review write: the concept page goes away.
        let patient = try #require(try VaultReader().open(fixture.vault.url).patients.first)
        let summary = try #require(try PatientWikiStore().load(for: patient).summary)
        let fact = try #require(summary.proposals.first)
        try PatientWikiStore().saveReview(PatientWikiReview(fact: fact, decision: .rejected, reviewer: "Revisora Sintética",
            reviewedAt: "2026-09-02T10:00:00Z"), for: patient, expectedData: nil, validateSources: {})
        try await wikiWaitUntil { jobs.conceptRevision == 2 }
        #expect(!FileManager.default.fileExists(atPath: concept.path))
        #expect(jobs.conceptIssue == nil)

        // Pages missing when the vault opens again are rebuilt, without any model call.
        let wiki = fixture.vault.url.appending(path: "wiki")
        try FileManager.default.removeItem(at: wiki)
        jobs.setVault(nil, authorization: nil)
        jobs.setVault(fixture.vault.url, authorization: fixture.vault.url)
        try await wikiWaitUntil { jobs.conceptRevision == 3 }
        #expect(FileManager.default.fileExists(atPath: wiki.appending(path: "conceitos/index.md").path))
        #expect(await requester.calls() == 1)
    }

    @Test("a background run waits while the professional edits the IPS")
    func holdDefersABackgroundRun() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        fixture.defaults.set(true, forKey: AITextSettings.backgroundWikiKey)
        let requester = ScriptedWikiRequester()
        let jobs = fixture.jobs(requester)
        defer { jobs.setVault(nil, authorization: nil) }
        jobs.hold(fixture.patient.url, true)
        PatientClinicalChange.post(for: fixture.patient, sourceWrite: true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(await requester.calls() == 0 && jobs.status(for: fixture.patient.url).phase == .queued)
        jobs.hold(fixture.patient.url, false)
        try await wikiWaitUntil { await requester.calls() == 1 && !jobs.isBusy(fixture.patient.url) }
    }
}

@MainActor
func wikiWaitUntil(timeout: Duration = .seconds(10), _ condition: @MainActor () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("Condição não atingida em \(timeout)")
}

/// A provider stand-in that answers with a minimal valid wiki citing F1.
actor ScriptedWikiRequester {
    static let response = ##"{"overview":{"text":"Resumo sintético de teste.","sources":["F1"]},"pages":[{"path":"index.md","title":"Índice","markdown":"# Índice\n\n- [Resumo](summary.md)","sources":[]},{"path":"summary.md","title":"Resumo","markdown":"# Resumo\n\nTexto sintético. [F1]","sources":["F1"]}],"facts":[]}"##

    private let delay: Duration
    private let fails: Bool
    private var responses: [String]
    /// Runs during the call with that number (1-based), before the answer.
    private let hooks: [Int: @MainActor @Sendable () throws -> Void]
    private var count = 0
    private(set) var inputs: [String] = []
    private(set) var instructions: [String] = []
    private(set) var formats: [OpenAITextResponseFormat?] = []

    init(delay: Duration = .zero, fails: Bool = false, responses: [String] = [],
         hooks: [Int: @MainActor @Sendable () throws -> Void] = [:]) {
        self.delay = delay
        self.fails = fails
        self.responses = responses
        self.hooks = hooks
    }

    func request(input: String, instructions: String, format: OpenAITextResponseFormat?) async throws -> OpenAITextResult {
        count += 1
        inputs.append(input)
        self.instructions.append(instructions)
        formats.append(format)
        if delay > .zero { try await Task.sleep(for: delay) }
        if let hook = hooks[count] { try await hook() }
        if fails { throw ScriptedWikiIssue.failed }
        let text = responses.isEmpty ? Self.response : responses.removeFirst()
        return OpenAITextResult(text: text, model: "synthetic-model", responseID: "resp_synthetic",
                                usage: OpenAITextUsage(inputTokens: input.count, outputTokens: text.count))
    }

    func calls() -> Int { count }

    func appendResponse(_ response: String) { responses.append(response) }

    nonisolated var closure: PatientWikiUpdater.TextRequester {
        { input, instructions, format in try await self.request(input: input, instructions: instructions, format: format) }
    }
}

enum ScriptedWikiIssue: Error, LocalizedError {
    case failed
    var errorDescription: String? { "Falha sintética do provedor." }
}

/// A vault with one registered patient; every record flow writes through the app's own writers.
@MainActor
final class JobsFixture {
    let root: URL
    let vault: VaultSummary
    let defaults: UserDefaults
    let defaultsName: String
    private(set) var patient: PatientSummary
    let history: PatientHistoryContext

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "openpep-wiki-jobs-\(UUID().uuidString)",
                                                                directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        vault = try VaultCreator().create(in: root, identity: VaultCreationIdentity(
            vaultID: "vlt_0198f5c0-0000-7000-8000-000000000701", deviceID: "dev_0198f5c1-0000-7000-8000-000000000701"),
            createdAt: ISO8601DateFormatter().date(from: "2026-09-01T12:00:00Z")!)
        patient = try PatientCreator().createRegistered(in: vault.url,
            identity: PatientCreationIdentity(patientID: "pt_0198f5c2-0000-7000-8000-000000000701"),
            input: PatientRecordInput(fullName: "Pessoa Fila Sintética", preferredName: nil, birthDate: "1985-02-03",
                                      contacts: [], identifiers: [], alerts: []),
            createdAt: ISO8601DateFormatter().date(from: "2026-09-01T12:01:00Z")!)
        defaultsName = "openpep-wiki-jobs-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)!
        defaults.set(true, forKey: AITextSettings.enabledKey)
        history = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                        vaultURL: vault.url, authorizationURL: vault.url)
    }

    func jobs(_ requester: ScriptedWikiRequester) -> PatientWikiJobs {
        let jobs = PatientWikiJobs(defaults: defaults, delay: .milliseconds(80), requester: requester.closure, coder: nil)
        jobs.setVault(vault.url, authorization: vault.url)
        return jobs
    }

    func remove() {
        defaults.removePersistentDomain(forName: defaultsName)
        try? FileManager.default.removeItem(at: root)
    }

    func context() throws -> PatientWikiContext {
        try PatientWikiContext.load(context: history, corrections: "")
    }

    private func reload() throws -> PatientSummary {
        patient = try #require(try VaultReader().open(vault.url).patients.first { $0.patientID == patient.patientID })
        return patient
    }

    private func suffix(_ n: Int) -> String { String(format: "%012d", n) }

    @discardableResult
    func finalizeNote(_ n: Int, body: String? = nil) throws -> String {
        let date = ISO8601DateFormatter().date(from: "2026-09-0\(min(n, 9))T13:00:00Z")!
        let encounterID = "enc_0198f5c3-0000-7000-8000-\(suffix(n))"
        _ = try ClinicalDraftCreator().create(in: try reload(), identity: ClinicalDraftCreationIdentity(
            encounterID: encounterID, noteID: "note_0198f5d3-0000-7000-8000-\(suffix(n))",
            syntheticActorID: "usr_0198f5d4-0000-7000-8000-\(suffix(n))"), startedAt: date)
        let draft = try #require(try reload().encounters.first { $0.metadata.encounterID == encounterID })
        _ = try ClinicalDraftSaver().save(encounter: draft, patientID: patient.patientID,
            body: body ?? "Consulta sintética número \(n).\nPressão 120/80 mmHg.\n", updatedAt: date.addingTimeInterval(60))
        let saved = try #require(try reload().encounters.first { $0.metadata.encounterID == encounterID })
        _ = try ClinicalFinalizer().finalize(patient: patient, encounter: saved,
            identity: FinalizationIdentity(eventID: "evt_0198f5e4-0000-7000-8000-\(suffix(n))"),
            finalizedAt: date.addingTimeInterval(120))
        _ = try reload()
        return encounterID
    }

    func addAddendum(to encounterID: String, _ n: Int) throws {
        let encounter = try #require(try reload().encounters.first { $0.metadata.encounterID == encounterID })
        _ = try ClinicalAddendumWriter().add(patient: patient, encounter: encounter,
            identity: AddendumIdentity(addendumID: "add_0198f5d5-0000-7000-8000-\(suffix(n))",
                                       eventID: "evt_0198f5d6-0000-7000-8000-\(suffix(n))"),
            reason: "Correção sintética", body: "Adendo sintético \(n).",
            createdAt: ISO8601DateFormatter().date(from: "2026-09-10T12:0\(n):00Z")!)
        _ = try reload()
    }

    func addComplementaryNote(_ n: Int) throws {
        _ = try ClinicalComplementaryNoteWriter().add(patient: try reload(), identity: ComplementaryNoteIdentity(
            complementaryID: "cpl_0198f5e0-0000-7000-8000-\(suffix(n))",
            eventID: "evt_0198f5e2-0000-7000-8000-\(suffix(n))", authorID: "usr_0198f5e1-0000-7000-8000-\(suffix(n))"),
            kind: .informacao, refersTo: nil, supersedes: nil, body: "Informação sintética \(n).",
            createdAt: ISO8601DateFormatter().date(from: "2026-09-11T12:0\(n):00Z")!)
        _ = try reload()
    }

    func importDocument(_ n: Int) throws {
        let file = root.appending(path: "documento-\(n).txt")
        try "Documento sintético \(n). Glicemia 92 mg/dL.".write(to: file, atomically: true, encoding: .utf8)
        _ = try GeneralDocumentImporter().importDocument(from: file, into: try reload(), encounterID: nil,
            deviceID: vault.manifest.deviceID, identity: .init(assetID: "asset_0198f5d2-0000-7000-8000-\(suffix(n))"),
            importedAt: ISO8601DateFormatter().date(from: "2026-09-12T12:0\(n):00Z")!)
        _ = try reload()
    }
}
