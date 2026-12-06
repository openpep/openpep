// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

@MainActor
struct PatientReadToolsTests {
    private let response = #"""
        {"overview": {"text": "Cefaleia sintética em acompanhamento.", "sources": ["F2"]},
         "pages": [
          {"path": "index.md", "title": "Índice", "sources": [],
           "markdown": "# Índice\n\n- [Resumo](summary.md): narrativa.\n- [Cefaleia](problemas/cefaleia.md): episódios."},
          {"path": "summary.md", "title": "Resumo", "sources": ["F2"],
           "markdown": "# Resumo\n\nEpisódios registrados na consulta [F2]. Ver [Cefaleia](problemas/cefaleia.md)."},
          {"path": "problemas/cefaleia.md", "title": "Cefaleia", "sources": ["F1", "F2"],
           "markdown": "# Cefaleia\n\nPrimeiro registro [F1]. Texto sintético [F2].\n\n[Resumo](../summary.md)"}
         ],
         "facts": []}
        """#

    @Test("tools read one patient's sources and wiki, renumbered to the question, and write nothing")
    func toolsOverOnePatient() async throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-read-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let vault = try SyntheticReleaseSeeder().seed(in: parent, at: Date())
        var patient = try #require(vault.patients.first { $0.displayName == SyntheticPatientScenarios.patients[0].name })
        let other = try #require(vault.patients.first { $0.patientID != patient.patientID })
        let history = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                            vaultURL: vault.url, authorizationURL: vault.url)

        // A multi-page wiki, then a newer document: every source moves one number down.
        let captured = try PatientWikiContext.load(context: history, corrections: "")
        let generation = try PatientWikiGeneration.decode(response, sourceCount: captured.entries.count)
        let publication = generation.publication(context: captured, sent: try captured.sentCitations(), proposals: [],
            omittedFactCount: 0, model: "synthetic-model", generatedAt: "2026-12-05T12:00:00Z")
        let existing = try PatientWikiStore().load(for: patient)
        _ = try PatientWikiStore().publishWiki(for: patient, publication: publication,
            expectedSummaryData: existing.summary?.persistedData, expectedCorrectionsData: existing.corrections?.persistedData)
        let longText = "Exame sintético de controle. Creatinina 1,0 mg/dL em 01/09/2026. "
            + String(repeating: "Linha sintética de acompanhamento. ", count: 700)
        let sourceURL = parent.appending(path: "Exame-controle-sintetico.txt")
        try longText.write(to: sourceURL, atomically: true, encoding: .utf8)
        _ = try GeneralDocumentImporter().importDocument(from: sourceURL, into: patient, encounterID: nil,
            deviceID: vault.manifest.deviceID, identity: .init(assetID: "asset_0198f5d2-0000-7000-8000-000000000991"),
            importedAt: Date().addingTimeInterval(3_600))
        patient = try #require(try VaultReader().open(vault.url).patients.first { $0.patientID == patient.patientID })

        let record = try PatientAIContext.load(context: history, corrections: "", enforcesLimit: false)
        let wiki = try PatientWikiStore().load(for: patient)
        let tools = PatientReadTools.make(patient: patient, entries: record.entries, wiki: wiki)
        #expect(tools.tools.map(\.name) == ["listar_paginas_wiki", "ler_pagina_wiki", "listar_fontes", "ler_fonte",
                                            "buscar_no_prontuario"])
        #expect(record.entries[0].assetID == "asset_0198f5d2-0000-7000-8000-000000000991")
        let before = try Self.tree(vault.url)

        // Listing: status, every page and the index.
        let listing = tools.listWikiPages()
        #expect(listing.contains("desatualizada: 1 fontes novas e 0 alteradas"))
        #expect(listing.contains("- problemas/cefaleia.md · Cefaleia · sem alertas de fonte"))
        #expect(listing.contains("Conteúdo de index.md") && listing.contains("[Cefaleia](problemas/cefaleia.md)"))

        // A page's [F1] and [F2] are the question's [F2] and [F3].
        let firstID = captured.entries[0].id, secondID = captured.entries[1].id
        let first = try #require(record.entries.firstIndex { $0.id == firstID }) + 1
        let second = try #require(record.entries.firstIndex { $0.id == secondID }) + 1
        #expect(first == 2 && second == 3)
        let page = try await tools.readWikiPage("problemas/cefaleia.md")
        #expect(page.contains("Primeiro registro [F2]. Texto sintético [F3]."))
        #expect(page.hasPrefix("Página problemas/cefaleia.md · Cefaleia"))

        // Traversal, absolute paths, the vault's concept pages and unknown pages are refused.
        for path in ["../index.md", "/etc/hosts", "problemas/../../outro.md", "conceitos/cefaleia.md",
                     "../../\(other.patientID)/wiki/index.md", "problemas/inexistente.md", ""] {
            await #expect(throws: OpenAIToolFailure.self) { _ = try await tools.readWikiPage(path) }
        }

        // Sources: the same labels as a single request, paged by characters.
        let sources = tools.listSources()
        #expect(sources.components(separatedBy: "\n").count == record.entries.count + 1)
        #expect(sources.contains("[F1] Exame-controle-sintetico.txt · ") && sources.contains("documento · \(longText.count) caracteres"))
        let head = try await tools.readSource("F1", start: nil, limit: nil)
        #expect(head.hasPrefix("[F1] Exame-controle-sintetico.txt · ") && head.contains("caracteres 0–8000 de \(longText.count)"))
        #expect(head.hasSuffix("[Continua: ler_fonte com id F1 e inicio=8000.]"))
        let tail = try await tools.readSource("[f1]", start: longText.count - 100, limit: 5_000)
        #expect(tail.contains("caracteres \(longText.count - 100)–\(longText.count) de") && !tail.contains("[Continua"))
        #expect(try await tools.readSource("F1", start: 0, limit: 1_000_000).contains("caracteres 0–16000"))
        for (label, start) in [("F99", 0), ("F0", 0), ("1", 0), ("\(record.entries[0].id)", 0), ("F1", longText.count + 1)] {
            await #expect(throws: OpenAIToolFailure.self) { _ = try await tools.readSource(label, start: start, limit: nil) }
        }

        // Search ignores case and accents and labels each passage with its source.
        let found = try await tools.search("CREATININA 1,0")
        #expect(found.contains("[F1] Exame-controle-sintetico.txt · ") && found.contains("Creatinina 1,0 mg/dL"))
        let wikiFound = try await tools.search("primeiro registro")
        #expect(wikiFound.contains("Wiki problemas/cefaleia.md: …") && wikiFound.contains("Primeiro registro [F2]"))
        #expect(try await tools.search(other.displayName).hasPrefix("Nenhuma ocorrência exata"))
        await #expect(throws: OpenAIToolFailure.self) { _ = try await tools.search(" a ") }

        // Nothing from another patient in any output.
        for output in [listing, page, sources, head, found, wikiFound] {
            #expect(!output.contains(other.displayName) && !output.contains(other.patientID))
        }

        let log = await tools.log.snapshot
        #expect(log.readSourceIDs == [record.entries[0].id])
        #expect(log.foundSourceIDs == [record.entries[0].id])
        #expect(log.wikiPages == ["problemas/cefaleia.md"])
        #expect(try Self.tree(vault.url) == before)

        // With part of the sources selected, the wiki is not offered.
        let partial = PatientReadTools.make(patient: patient, entries: Array(record.entries.prefix(1)), wiki: nil)
        #expect(partial.tools.map(\.name) == ["listar_fontes", "ler_fonte", "buscar_no_prontuario"])
        #expect(!(try await partial.search("primeiro registro")).contains("Wiki"))
    }

    @Test("a missing or invalid wiki says so and has no pages")
    func missingWiki() async throws {
        let entry = PatientHistoryEntry(id: "note_sintetica", title: "Consulta sintética", timestamp: "2026-09-01T12:00:00Z",
            status: "Nota final", text: "Texto sintético.", source: "content/notes/final/note_sintetica.md",
            assetID: nil, issue: nil)
        let patient = try #require(try Self.anyPatient())
        let missing = PatientReadTools.make(patient: patient, entries: [entry],
            wiki: PatientWikiSnapshot(summary: nil, corrections: nil, summaryIssue: nil, correctionsIssue: nil))
        #expect(missing.listWikiPages().contains("ainda não existe") && missing.listWikiPages().contains("Use listar_fontes"))
        await #expect(throws: OpenAIToolFailure.self) { _ = try await missing.readWikiPage("summary.md") }
        let invalid = PatientReadTools.make(patient: patient, entries: [entry],
            wiki: PatientWikiSnapshot(summary: nil, corrections: nil, summaryIssue: "inválida", correctionsIssue: nil))
        #expect(invalid.listWikiPages().contains("inválida; não pode ser lida"))
        #expect(missing.listSources() == "Fontes deste paciente (1), da mais recente para a mais antiga. Leia com ler_fonte e cite pelo rótulo.\n"
                + "[F1] Consulta sintética · 2026-09-01T12:00:00Z · Nota final · consulta · 16 caracteres")
    }

    @Test("paragraphs citing the registration never leave through the tools")
    func registrationStaysOut() async throws {
        let patient = try #require(try Self.anyPatient())
        let entry = PatientHistoryEntry(id: "note_sintetica", title: "Consulta sintética", timestamp: "2026-09-01T12:00:00Z",
            status: "Nota final", text: "Cefaleia tensional sintética.", source: "content/notes/final/note_sintetica.md",
            assetID: nil, issue: nil)
        let citations = [
            PatientWikiCitation(label: "F1", id: "note_sintetica", path: "content/notes/final/note_sintetica.md",
                                sha256: String(repeating: "a", count: 64)),
            PatientWikiCitation(label: "F2", id: patient.patientID, path: "patient.yaml", sha256: String(repeating: "b", count: 64)),
        ]
        let summary = PatientWikiSummary(
            markdown: "# Resumo\n\nJoana Registro Sintética, nascida em 12/04/1971 [F2].\n\nCefaleia tensional em acompanhamento [F1].",
            sourceFingerprint: "sintetico", model: "synthetic-model", generatedAt: "2026-12-05T12:00:00Z",
            sources: [], overview: nil, exclusions: nil, proposals: [], citations: citations,
            pageEntries: [], persistedData: Data())
        let page = PatientWikiPage(path: "problemas/cefaleia.md", title: "Cefaleia",
            markdown: "# Cefaleia\n\nDesde 1971 [F1].\n\n- Cadastro: Joana Registro Sintética [F2]\n- nascimento 12/04/1971\n\nSem sinais de alarme [F1].",
            citations: citations)
        let tools = PatientReadTools.make(patient: patient, entries: [entry], wiki: PatientWikiSnapshot(
            summary: summary, corrections: nil, summaryIssue: nil, correctionsIssue: nil, pages: [summary.page, page]))
        var outputs = [tools.listWikiPages(), tools.listSources()]
        for path in ["summary.md", "problemas/cefaleia.md"] { outputs.append(try await tools.readWikiPage(path)) }
        for term in ["Joana", "Registro Sintética", "12/04/1971", "1971", "Cefaleia", "cadastro"] {
            outputs.append(try await tools.search(term))
        }
        outputs.append(try await tools.readSource("F1", start: nil, limit: nil))
        for output in outputs {
            #expect(!output.contains("Joana") && !output.contains("Registro Sintética") && !output.contains("12/04/1971"))
        }
        let summaryText = try await tools.readWikiPage("summary.md")
        #expect(summaryText.contains("[trecho do cadastro omitido]\n\nCefaleia tensional em acompanhamento [F1]."))
        let pageText = try await tools.readWikiPage("problemas/cefaleia.md")
        #expect(pageText.contains("Desde 1971 [F1].\n\n[trecho do cadastro omitido]\n\nSem sinais de alarme [F1]."))
    }

    private static func anyPatient() throws -> PatientSummary? {
        let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-read-tools-any-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        return try SyntheticReleaseSeeder().seed(in: parent, at: Date()).patients.first
    }

    /// Every regular file under the vault, by relative path.
    static func tree(_ root: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let base = root.standardizedFileURL.path
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return result
        }
        for case let url as URL in enumerator {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            result[String(url.standardizedFileURL.path.dropFirst(base.count))] = try Data(contentsOf: url)
        }
        return result
    }
}
