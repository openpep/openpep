// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@Suite("Patient wiki ingest", .serialized)
@MainActor
struct PatientWikiIngestTests {
    private static let thirdNote = "Consulta sintética número 3.\nCefaleia tensional há dois dias.\nUsou dipirona.\nPressão 140/90 mmHg.\n"

    @Test("an ingest sends only the new source, keeps untouched pages byte for byte and appends facts")
    func ingestMergesPages() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        let coded = CodingRecorder()
        let (requester, labels, note1) = try await rebuildWiki(fixture, coder: coded)
        let store = PatientWikiStore()
        let before = try store.load(for: fixture.patient)
        let oldSummary = try #require(before.summary)
        let fact = try #require(oldSummary.proposals.first)
        try store.saveReviews([PatientWikiReview(fact: fact, decision: .accepted, reviewer: "Revisor Sintético",
                                                 reviewedAt: "2026-09-05T12:00:00Z")],
                              for: fixture.patient, expectedData: nil, validateSources: {})
        let wiki = fixture.patient.url.appending(path: "wiki")
        let keptBytes = try Data(contentsOf: wiki.appending(path: "problemas/pressao-arterial.md"))
        let reviewBytes = try Data(contentsOf: wiki.appending(path: "review.json"))
        #expect(await coded.batches() == [["Pressão arterial elevada"]])

        try fixture.finalizeNote(3, body: Self.thirdNote)
        let new = "F\(labels.count + 1)"
        await requester.appendResponse(Self.ingestResponse(old: note1, new: new))
        let outcome = try await PatientWikiUpdater(requester: requester.closure, coder: coded.closure)
            .run(fixture.history, mode: .automatic)
        #expect(outcome.kind == .ingest)

        // Only the new source went out, with the ingest prompt and format.
        let input = try #require(await requester.inputs.last)
        #expect(input.contains("Cefaleia tensional há dois dias.") && input.contains("[\(new)]"))
        #expect(!input.contains("Consulta sintética número 1.") && !input.contains("Consulta sintética número 2."))
        #expect(input.contains("--- página: problemas/pressao-arterial.md") && input.contains("Fatos já extraídos"))
        #expect(await requester.instructions.last == AIPromptCatalog.patientWikiIngest.instructions)
        #expect(await requester.formats.last == .patientWikiIngest)

        let after = try store.load(for: fixture.patient)
        let summary = try #require(after.summary)
        #expect(try Data(contentsOf: wiki.appending(path: "problemas/pressao-arterial.md")) == keptBytes)
        #expect(try Data(contentsOf: wiki.appending(path: "review.json")) == reviewBytes)
        #expect(after.pages?.map(\.path).sorted() == ["index.md", "medicamentos/dipirona.md", "problemas/cefaleia.md",
                                                       "problemas/pressao-arterial.md", "summary.md"])
        #expect(after.pages?.first { $0.path == "problemas/cefaleia.md" }?.markdown.contains("tensional") == true)
        // Earlier labels keep their sources; the new one is appended and resolves to its file hash.
        #expect(Array(summary.sources.prefix(labels.count)) == oldSummary.sources)
        let context = try fixture.context()
        let added = try #require(context.entries.first { $0.text.contains("número 3") })
        #expect(summary.sources.last?.id == added.id && summary.sources.count == labels.count + 1)
        let citation = try #require(after.pages?.first { $0.path == "medicamentos/dipirona.md" }?.citations.first)
        #expect(citation.label == new && citation.id == added.id)
        #expect(citation.sha256 == store.sourceFileDigest(for: fixture.patient, path: added.source))
        #expect(summary.markdown.hasPrefix("# Resumo breve\n\nCefaleia tensional recente e pressão em acompanhamento.")
                && summary.markdown.contains("## Atual"))
        // The wiki is current for the screen: same fingerprint, the full prompt's version.
        #expect(summary.sourceFingerprint == context.fingerprint)
        #expect(summary.promptVersion == PatientWikiGeneration.prompt.id)
        #expect(!PatientWikiView.needsGeneration(summarySourceFingerprint: summary.sourceFingerprint,
            summaryPromptVersion: summary.promptVersion, sourceFingerprint: context.fingerprint,
            currentPromptVersion: PatientWikiGeneration.prompt.id))
        // The earlier proposal stays first; the facts of the new source follow; one citing an old label is left out.
        #expect(summary.proposals.first == fact)
        #expect(summary.proposals.dropFirst().map(\.draft.label).sorted() == ["Cefaleia tensional", "Pressão arterial elevada"])
        #expect(summary.proposals.dropFirst().allSatisfy { $0.source.id == added.id })
        #expect(summary.omittedFactCount == 1)
        // A label already coded is reused; only the new label went to the coder.
        #expect(await coded.batches() == [["Pressão arterial elevada"], ["Cefaleia tensional"]])
        #expect(summary.proposals.dropFirst().allSatisfy { $0.terminology?.mapping == CodingRecorder.mapping })
        #expect(PatientWikiLint.run(try #require(after.pages),
            state: .current(for: context.patient, pages: try #require(after.pages),
                            generationSourceIDs: Set(summary.sources.map(\.id)))).isEmpty)

        let log = try String(contentsOf: wiki.appending(path: "log.md"), encoding: .utf8)
        let entry = try #require(log.components(separatedBy: "\n## ").last)
        for expected in ["- Tipo: ingest\n", "- Prompt: \(AIPromptCatalog.patientWikiIngest.id)",
                         "- Fontes enviadas (1):\n  - \(new) · \(added.id)", "- Fontes já citadas, não reenviadas: \(labels.count)",
                         "- Páginas escritas (4):", "- Páginas mantidas sem alteração (1):\n  - problemas/pressao-arterial.md",
                         "- Tokens da wiki: entrada \(input.count) · saída",
                         "- Tokens da codificação SNOMED: ponte entrada 10 · saída 5; decisão entrada 7"] {
            #expect(entry.contains(expected), "\(expected)")
        }
        #expect(!log.contains("Cefaleia tensional há dois dias") && !log.contains("Usou dipirona"))
        #expect(PatientWikiIngest.consecutiveIngests(in: Data(log.utf8)) == 1)
    }

    @Test("each condition that the ingest cannot honor falls back to a rebuild")
    func fallbacks() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        func decide(_ mode: PatientWikiUpdateMode = .automatic, log: Data? = nil,
                    snapshot: PatientWikiSnapshot? = nil) throws -> PatientWikiIngest.Decision {
            let state = try PatientWikiUpdater.read(fixture.history)
            return PatientWikiIngest.decide(snapshot: snapshot ?? state.snapshot, context: state.context,
                log: log ?? state.log, mode: mode,
                fileState: state.snapshot.pages.map { .current(for: state.context.patient, pages: $0, generationSourceIDs: []) })
        }
        _ = try fixture.finalizeNote(1)
        #expect(reason(try decide()) == "rebuild:-")
        _ = try await rebuildWiki(fixture, coder: nil, finalize: false)
        #expect(reason(try decide()) == "upToDate")
        #expect(reason(try decide(.update)) == "rebuild:pedida")
        #expect(reason(try decide(.rebuild)) == "rebuild:pedida")

        let fourth = try fixture.finalizeNote(4)
        #expect(reason(try decide()) == "ingest")
        let state = try PatientWikiUpdater.read(fixture.history)
        let summary = try #require(state.snapshot.summary)
        let log = try #require(state.log)
        let ten = log + Data(String(repeating: "\n## 2026-09-20T00:00:00Z\n\n- Tipo: ingest\n- Digest das correções: x\n", count: 10).utf8)
        #expect(reason(try decide(log: ten)) == "rebuild:10 ingestões seguidas")
        let nine = log + Data(String(repeating: "\n## 2026-09-20T00:00:00Z\n\n- Tipo: ingest\n", count: 8).utf8)
            + Data("\n## 2026-09-21T00:00:00Z\n\n- Tipo: ingest\n- Digest das correções: \(PatientAIContext.digest(Data(state.context.corrections.utf8)))\n".utf8)
        #expect(reason(try decide(log: nine)) == "ingest")
        let older = PatientWikiSummary(markdown: summary.markdown, sourceFingerprint: summary.sourceFingerprint,
            model: summary.model, generatedAt: summary.generatedAt, sources: summary.sources, overview: summary.overview,
            exclusions: summary.exclusions, proposals: summary.proposals, promptVersion: "openpep/patient-wiki-pt-BR@4",
            omittedFactCount: summary.omittedFactCount, evidenceFingerprint: summary.evidenceFingerprint,
            citations: summary.citations, pageEntries: summary.pageEntries, persistedData: summary.persistedData)
        #expect(reason(try decide(snapshot: PatientWikiSnapshot(summary: older, corrections: nil, summaryIssue: nil,
            correctionsIssue: nil, pages: state.snapshot.pages))) == "rebuild:prompt alterado")
        #expect(reason(try decide(snapshot: PatientWikiSnapshot(summary: summary, corrections: nil, summaryIssue: nil,
            correctionsIssue: nil))) == "rebuild:sem wiki em páginas")
        #expect(reason(try decide(log: Data())) == "rebuild:registro sem as correções usadas")

        try fixture.addAddendum(to: fourth, 1)
        #expect(reason(try decide()) == "rebuild:adendo a nota citada")
        try fixture.addComplementaryNote(1)
        #expect(reason(try decide()) == "rebuild:correções alteradas")
        try fixture.editRegistration()
        #expect(reason(try decide()) == "rebuild:fontes alteradas ou ausentes")
    }

    @Test("a source written during an ingest refuses the publication and keeps the wiki")
    func ingestCompareAndSwap() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        let (_, labels, note1) = try await rebuildWiki(fixture, coder: nil)
        let before = try #require(try PatientWikiStore().load(for: fixture.patient).summary)
        try fixture.finalizeNote(3, body: Self.thirdNote)
        let racing = ScriptedWikiRequester(responses: [Self.ingestResponse(old: note1, new: "F\(labels.count + 1)")],
                                           hooks: [1: { try fixture.addComplementaryNote(5) }])
        await #expect(throws: PatientWikiUpdateFailure.self) {
            _ = try await PatientWikiUpdater(requester: racing.closure, coder: nil).run(fixture.history, mode: .automatic)
        }
        #expect(await racing.calls() == 1)
        #expect(try PatientWikiStore().load(for: fixture.patient).summary == before)
    }

    @Test("a concurrent wiki write during an ingest is refused by the store and kept")
    func ingestStoreConflict() async throws {
        let fixture = try JobsFixture()
        defer { fixture.remove() }
        let (_, labels, note1) = try await rebuildWiki(fixture, coder: nil)
        try fixture.finalizeNote(3, body: Self.thirdNote)
        let patient = fixture.patient
        let racing = ScriptedWikiRequester(responses: [Self.ingestResponse(old: note1, new: "F\(labels.count + 1)")],
            hooks: [1: {
                let existing = try #require(try PatientWikiStore().load(for: patient).summary)
                _ = try PatientWikiStore().saveSummary(for: patient, input: PatientWikiSummaryInput(
                    markdown: "# Resumo breve\n\nVersão concorrente. [F1]\n", sourceFingerprint: existing.sourceFingerprint,
                    model: "synthetic-concurrent", generatedAt: "2026-09-13T12:10:00Z", sources: existing.sources,
                    overview: "Versão concorrente.", exclusions: existing.exclusions, proposals: existing.proposals,
                    promptVersion: existing.promptVersion, omittedFactCount: existing.omittedFactCount),
                    expectedData: existing.persistedData, expectedCorrectionsData: nil)
            }])
        do {
            _ = try await PatientWikiUpdater(requester: racing.closure, coder: nil).run(fixture.history, mode: .automatic)
            Issue.record("A publicação concorrente foi sobrescrita")
        } catch let failure as PatientWikiUpdateFailure {
            #expect(failure.conflict && failure.message.contains("A wiki mudou"))
        }
        #expect(try PatientWikiStore().load(for: fixture.patient).summary?.model == "synthetic-concurrent")
    }

    // MARK: Fixtures

    private func reason(_ decision: PatientWikiIngest.Decision) -> String {
        switch decision {
        case .upToDate: "upToDate"
        case let .rebuild(reason): "rebuild:" + (reason ?? "-")
        case .ingest: "ingest"
        }
    }

    /// Two final notes and a first full generation with four pages and one fact. Returns the
    /// requester (for later answers), the labels in source order and the label of the first note.
    private func rebuildWiki(_ fixture: JobsFixture, coder: CodingRecorder?, finalize: Bool = true) async throws
        -> (requester: ScriptedWikiRequester, labels: [String], note1: String) {
        if finalize {
            _ = try fixture.finalizeNote(1)
            _ = try fixture.finalizeNote(2)
        }
        let context = try fixture.context()
        let labels = context.entries.indices.map { "F\($0 + 1)" }
        let first = try #require(context.entries.firstIndex { $0.text.contains("número 1") }).advanced(by: 1)
        let second = context.entries.firstIndex { $0.text.contains("número 2") }.map { "F\($0 + 1)" } ?? "F\(first)"
        let response = try Self.json([
            "overview": ["text": "Pressão arterial em acompanhamento.", "sources": ["F\(first)"]],
            "pages": [
                Self.page("index.md", "Índice", "# Índice\n\n- [Resumo](summary.md) — narrativa.\n- [Pressão arterial](problemas/pressao-arterial.md) — medidas.\n- [Cefaleia](problemas/cefaleia.md) — sintomas.", []),
                Self.page("summary.md", "Resumo", "# Resumo\n\n## Atual\n\n- Pressão em acompanhamento. [F\(first)]\n- Ver [cefaleia](problemas/cefaleia.md).", ["F\(first)"]),
                Self.page("problemas/pressao-arterial.md", "Pressão arterial", "# Pressão arterial\n\n- Pressão 120/80 mmHg em consulta. [F\(first)]\n\n[Índice](../index.md)", ["F\(first)"]),
                Self.page("problemas/cefaleia.md", "Cefaleia", "# Cefaleia\n\n- Sem queixa registrada até agora. [\(second)]\n\n[Índice](../index.md)", [second]),
            ],
            "facts": [Self.fact("Pressão arterial elevada", source: "F\(first)", quote: "Pressão 120/80 mmHg.")],
        ])
        let requester = ScriptedWikiRequester(responses: [response])
        let outcome = try await PatientWikiUpdater(requester: requester.closure, coder: coder?.closure)
            .run(fixture.history, mode: .automatic)
        #expect(outcome.kind == .rebuild)
        return (requester, labels, "F\(first)")
    }

    private static func ingestResponse(old: String, new: String) -> String {
        (try? json([
            "overview": ["text": "Cefaleia tensional recente e pressão em acompanhamento.", "sources": [old, new]],
            "pages": [
                page("index.md", "Índice", "# Índice\n\n- [Resumo](summary.md) — narrativa.\n- [Pressão arterial](problemas/pressao-arterial.md) — medidas.\n- [Cefaleia](problemas/cefaleia.md) — sintomas.\n- [Dipirona](medicamentos/dipirona.md) — uso relatado.", []),
                page("problemas/cefaleia.md", "Cefaleia", "# Cefaleia\n\n- Cefaleia tensional há dois dias. [\(new)]\n- Ver [dipirona](../medicamentos/dipirona.md).\n\n[Índice](../index.md)", [new]),
                page("medicamentos/dipirona.md", "Dipirona", "# Dipirona\n\n- Usou dipirona. [\(new)]\n\n[Índice](../index.md)", [new]),
            ],
            "facts": [
                fact("Pressão arterial elevada", source: new, quote: "Pressão 140/90 mmHg."),
                fact("Cefaleia tensional", source: new, quote: "Cefaleia tensional há dois dias."),
                fact("Pressão arterial elevada", source: old, quote: "Pressão 120/80 mmHg."),
            ],
        ])) ?? ""
    }

    private static func page(_ path: String, _ title: String, _ markdown: String, _ sources: [String]) -> [String: Any] {
        ["path": path, "title": title, "markdown": markdown, "sources": sources]
    }

    private static func fact(_ label: String, source: String, quote: String) -> [String: Any] {
        ["kind": "problem", "label": label, "text": label + " documentada.", "source": source, "quote": quote,
         "date": "", "clinicalStatus": "active", "certainty": "confirmed", "medicationUse": "unknown", "dosage": "",
         "measurement": "", "value": "", "unit": "", "method": "", "observationStatus": "unknown",
         "ips": ["course": "unknown", "frequency": "", "route": "", "eventStatus": "unknown", "nextDate": "",
                 "socialDomain": ""]]
    }

    private static func json(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }
}

/// Records which labels went to the decision coder and answers every one with a valid decision coding.
actor CodingRecorder {
    static let mapping = "decision/openAI/synthetic@1"
    private var seen: [[String]] = []

    func code(_ items: [SNOMEDDecisionCoder.Item]) throws -> SNOMEDDecisionCoder.Outcome {
        seen.append(items.map(\.label))
        let terms = try #require(PatientIPSTerminology.bundled)
        let candidate = try #require(terms.candidates(for: ["hypertension"], kind: .problem, limit: 1).first)
        var codings: [String: PatientIPSCoding] = [:]
        for item in items {
            codings[item.label] = PatientIPSCoding(system: PatientIPSTerminology.system,
                version: PatientIPSTerminology.version, code: candidate.code, display: candidate.name,
                mapping: Self.mapping, probability: 0.9)
        }
        return .init(codings: codings, usage: .init(bridge: OpenAITextUsage(inputTokens: 10, outputTokens: 5),
                                                    decisionInputTokens: 7))
    }

    func batches() -> [[String]] { seen }

    nonisolated var closure: PatientWikiUpdater.Coder {
        { items in try await self.code(items) }
    }
}

extension JobsFixture {
    func editRegistration() throws {
        let record = try #require(patient.record)
        _ = try PatientEditor().update(patient: patient, input: PatientRecordInput(
            fullName: (record.fullName ?? "Pessoa") + " atualizada", preferredName: record.preferredName,
            birthDate: record.birthDate, contacts: record.contacts, identifiers: record.identifiers, alerts: record.alerts),
            updatedAt: ISO8601DateFormatter().date(from: "2026-09-15T12:00:00Z")!)
    }
}
