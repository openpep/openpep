// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// The readers of summary.md (reading snapshot, patient questions, export, opening summary)
/// keep working on the multi-page layout; the single-summary layout is covered by their own suites.
@MainActor
struct PatientWikiPagesReadersTests {
    private let response = #"""
        {"overview": {"text": "Cefaleia sintética em acompanhamento.", "sources": ["F2"]},
         "pages": [
          {"path": "index.md", "title": "Índice", "sources": [],
           "markdown": "# Índice\n\n- [Resumo](summary.md): narrativa.\n- [Cefaleia](problemas/cefaleia.md): episódios."},
          {"path": "summary.md", "title": "Resumo", "sources": ["F2"],
           "markdown": "# Resumo\n\n## Evolução\n\nEpisódios registrados na consulta [F2]. Ver [Página de cefaleia](problemas/cefaleia.md)."},
          {"path": "problemas/cefaleia.md", "title": "Cefaleia", "sources": ["F2"],
           "markdown": "# Cefaleia\n\nTexto sintético [F2].\n\n[Resumo](../summary.md)"}
         ],
         "facts": []}
        """#

    @Test("snapshot, questions, export and the opening summary read summary.md of a multi-page wiki")
    func readersOnPagesLayout() async throws {
        try await withDemoPatient { history, patient in
            let captured = try PatientWikiContext.load(context: history, corrections: "")
            let existing = try PatientWikiStore().load(for: patient)
            let reviews = try Data(contentsOf: patient.url.appending(path: "wiki/review.json"))
            let generation = try PatientWikiGeneration.decode(response, sourceCount: captured.entries.count)
            let publication = generation.publication(context: captured, sent: try captured.sentCitations(), proposals: [],
                omittedFactCount: 0, model: "synthetic-model", generatedAt: "2026-12-05T12:00:00Z")
            _ = try PatientWikiStore().publishWiki(for: patient, publication: publication,
                expectedSummaryData: existing.summary?.persistedData, expectedCorrectionsData: existing.corrections?.persistedData)

            let loaded = try PatientWikiStore().load(for: patient)
            let pages = try #require(loaded.pages)
            #expect(pages.map(\.path) == ["summary.md", "index.md", "problemas/cefaleia.md"])
            let summary = try #require(loaded.summary)
            #expect(PatientWikiLint.run(pages, state: .current(for: captured.patient, pages: pages,
                generationSourceIDs: Set(summary.sources.map(\.id)))).isEmpty)

            let reading = try PatientWikiReadingSnapshot.load(context: history)
            #expect(reading.freshness == .current)
            let paragraph = try #require(reading.wikiParagraphs.first { $0.text.contains("Episódios registrados") })
            #expect(paragraph.text.contains("Ver Página de cefaleia.") && !paragraph.text.contains("]("))
            #expect(reading.wikiParagraphs.allSatisfy { !$0.text.contains("](") })

            let answer = try await PatientQuestionService().answer(question: "O que há na wiki?", context: history) { input, _ in
                #expect(input.contains("Síntese da wiki de IA") && input.contains("Ver Página de cefaleia."))
                #expect(!input.contains("(problemas/cefaleia.md)"))
                return .init(text: "Registro sintético [F1].", model: "synthetic", responseID: "synthetic")
            }
            #expect(answer.wikiReadingSnapshot?.freshness == .current)

            let files = try PatientWikiExport.okf(summary: summary, context: captured)
            let exported = String(decoding: try #require(files["summary.md"]), as: UTF8.self)
            #expect(exported.contains("Ver Página de cefaleia.") && !exported.contains("(problemas/cefaleia.md)"))
            #expect(files.keys.allSatisfy { !$0.hasPrefix("problemas/") })

            // The opening summary and the reviews live beside the pages and survive the generation.
            #expect(throws: Never.self) { _ = try PatientWikiStore().loadOverview(for: patient) }
            #expect(try Data(contentsOf: patient.url.appending(path: "wiki/review.json")) == reviews)
        }
    }

    private func withDemoPatient(_ body: (PatientHistoryContext, PatientSummary) async throws -> Void) async throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-wiki-readers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let vault = try SyntheticReleaseSeeder().seed(in: parent, at: Date())
        let patient = try #require(vault.patients.first { $0.displayName == SyntheticPatientScenarios.patients[0].name })
        let history = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                            vaultURL: vault.url, authorizationURL: vault.url)
        try await body(history, patient)
    }
}
