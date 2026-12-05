// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

struct PatientWikiPagesTests {
    private let patientID = "pt_0198f5c2-0000-7000-8000-000000000001"
    private let encounterID = "enc_0198f5c3-0000-7000-8000-000000000001"
    private let assetID = "asset_0198f5c4-0000-7000-8000-000000000001"
    private let textHash = String(repeating: "a", count: 64)
    private let fileHash = String(repeating: "b", count: 64)
    /// Synthetic clinical sentence: it may appear in pages, never in log.md.
    private let clinicalSentence = "Cefaleia pulsátil sintética no fim da tarde."

    // MARK: Paths and links

    @Test("page paths are index, summary or one folder level of lowercase words")
    func pagePaths() {
        for valid in ["index.md", "summary.md", "problemas/cefaleia.md", "resultados/hba1c-2026.md", "outra-pasta/x.md"] {
            #expect(PatientWikiPagePath.isValid(valid), "\(valid)")
        }
        for invalid in ["", "log.md", "corrections.md", "review.json", "x.md", ".hidden/x.md", "problemas/.x.md",
                        "../x.md", "problemas/../x.md", "/problemas/x.md", "Problemas/x.md", "problemas/Cefaleia.md",
                        "problemas/cefaleia.txt", "problemas/ação.md", "a/b/c.md", "problemas//x.md", "problemas/x y.md",
                        "problemas/-x.md", "problemas/x--y.md"] {
            #expect(!PatientWikiPagePath.isValid(invalid), "\(invalid)")
        }
    }

    @Test("relative links resolve inside the wiki and never escape it")
    func linkResolution() {
        let resolve = PatientWikiPagePath.resolve
        #expect(resolve("problemas/cefaleia.md", "index.md") == "problemas/cefaleia.md")
        #expect(resolve("summary.md#plano", "index.md") == "summary.md")
        #expect(resolve("../summary.md", "problemas/cefaleia.md") == "summary.md")
        #expect(resolve("../medicamentos/losartana.md", "problemas/cefaleia.md") == "medicamentos/losartana.md")
        #expect(resolve("./sono.md", "problemas/cefaleia.md") == "problemas/sono.md")
        #expect(resolve("../../summary.md", "problemas/cefaleia.md") == nil)
        #expect(resolve("../index.md", "index.md") == nil)
        #expect(resolve("/summary.md", "index.md") == nil)
        #expect(resolve("https://example.com/x.md", "index.md") == nil)
        #expect(resolve("file:///etc/passwd", "index.md") == nil)
        #expect(resolve("#plano", "index.md") == nil)
        #expect(resolve("../log.md", "problemas/cefaleia.md") == nil)
        let links = PatientWikiMarkdown.links(in: "[A](a/b.md) ![img](x.png) texto [F2] [F3](c/d.md)")
        #expect(links == [.init(text: "A", target: "a/b.md"), .init(text: "F3", target: "c/d.md")])
        #expect(PatientWikiMarkdown.citationLabels(in: "x [F2] y [F10] [F2] [F3](c/d.md)") == ["F2", "F10"])
    }

    // MARK: Citations

    @Test("citations resolve to the durable id and the file hash; unknown labels are removed and reported")
    func citationResolution() {
        let sent = (1...3).map { PatientWikiCitation(label: "F\($0)", id: "enc_0198f5c3-0000-7000-8000-00000000000\($0)",
            path: "content/notes/final/enc_\($0).md", sha256: String(repeating: "\($0)", count: 64)) }
        let draft = PatientWikiPageDraft(path: "problemas/cefaleia.md", title: "Cefaleia",
            markdown: "# Cefaleia\n\nEpisódios [F2]. Sem fonte [F9]. Retorno [F1] [F2].", sources: ["F2", "F7", "inventada"])
        let (page, findings) = PatientWikiCitationResolver.resolve(draft, sent: sent)
        #expect(page.markdown == "# Cefaleia\n\nEpisódios [F2]. Sem fonte. Retorno [F1] [F2].")
        #expect(page.citations == [sent[0], sent[1]])
        #expect(findings.map(\.rule) == [.invalidCitation, .invalidCitation, .invalidCitation])
        #expect(Set(findings.map(\.detail)) == ["F9", "F7", "fora do formato F#"])
    }

    // MARK: Lint

    private func page(_ path: String, _ markdown: String, citations: [PatientWikiCitation] = []) -> PatientWikiPage {
        PatientWikiPage(path: path, title: "Título", markdown: markdown, citations: citations)
    }

    @Test("lint reports broken links, external links and pages unreachable from the index")
    func lintStructure() {
        let pages = [
            page("index.md", "- [Resumo](summary.md)\n- [Cefaleia](problemas/cefaleia.md)"),
            page("summary.md", "Ver [Cefaleia](problemas/cefaleia.md#evolucao)."),
            page("problemas/cefaleia.md", "[Índice](../index.md) [Losartana](../medicamentos/losartana.md) [Site](https://example.com)"),
            page("problemas/sono.md", "[Cefaleia](cefaleia.md)"),
        ]
        let findings = PatientWikiLint.run(pages, state: nil)
        #expect(findings == [
            .init(rule: .brokenLink, page: "problemas/cefaleia.md", detail: "../medicamentos/losartana.md"),
            .init(rule: .brokenLink, page: "problemas/cefaleia.md", detail: "https://example.com"),
            .init(rule: .orphanPage, page: "problemas/sono.md", detail: ""),
        ])
        #expect(PatientWikiLint.run(Array(pages.prefix(3)).map {
            page($0.path, $0.markdown.replacingOccurrences(of: " [Losartana](../medicamentos/losartana.md) [Site](https://example.com)", with: ""))
        }, state: nil).isEmpty)
    }

    @Test("lint reports changed and missing source files and final notes with a later addendum")
    func lintSources() {
        let note = PatientWikiCitation(label: "F1", id: encounterID, path: "content/notes/final/\(encounterID).md", sha256: fileHash)
        let document = PatientWikiCitation(label: "F2", id: assetID, path: "raw/2026/09/\(assetID).pdf", sha256: fileHash)
        let other = PatientWikiCitation(label: "F3", id: "enc_0198f5c3-0000-7000-8000-000000000002",
            path: "content/notes/final/enc_0198f5c3-0000-7000-8000-000000000002.md", sha256: fileHash)
        let pages = [page("index.md", "[Resumo](summary.md)"), page("summary.md", "Texto [F1] [F2] [F3]", citations: [note, document, other])]
        let readAddendum = "add_0198f5c5-0000-7000-8000-000000000001"
        let laterAddendum = "add_0198f5c5-0000-7000-8000-000000000002"
        let clean = PatientWikiSourceState(fileHashes: [note.path: fileHash, document.path: fileHash, other.path: fileHash],
            addenda: [encounterID: [readAddendum]], generationSourceIDs: [encounterID, assetID, other.id, readAddendum])
        #expect(PatientWikiLint.run(pages, state: clean).isEmpty)

        var changed = clean
        changed.fileHashes[document.path] = textHash
        changed.fileHashes[other.path] = nil
        changed.addenda[encounterID] = [readAddendum, laterAddendum]
        #expect(PatientWikiLint.run(pages, state: changed) == [
            .init(rule: .addendumAfterNote, page: "summary.md", detail: "F1 (\(encounterID)) · \(laterAddendum)"),
            .init(rule: .changedSource, page: "summary.md", detail: "F2 (\(assetID))"),
            .init(rule: .missingSource, page: "summary.md", detail: "F3 (\(other.id))"),
        ])
        // An addendum to a document id or to an uncited note is not this rule's business.
        var unrelated = clean
        unrelated.addenda[assetID] = [laterAddendum]
        unrelated.addenda["enc_0198f5c3-0000-7000-8000-000000000099"] = [laterAddendum]
        #expect(PatientWikiLint.run(pages, state: unrelated).isEmpty)
    }

    @Test("source state reads the file hashes the record verified and the addenda of the vault")
    func sourceStateFromVault() throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-wiki-pages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let vault = try SyntheticReleaseSeeder().seed(in: parent, at: Date())
        // The third Ensaio patient has an addendum to its third consultation.
        let patient = try #require(vault.patients.first { $0.displayName == SyntheticPatientScenarios.patients[2].name })
        let store = PatientWikiStore()
        var citations: [PatientWikiCitation] = []
        var addendumID: String?
        for encounter in patient.encounters {
            guard case let .verified(finalization) = encounter.finalizationStatus else { continue }
            let path = "content/notes/final/" + finalization.finalNote.url.lastPathComponent
            #expect(store.sourceFileDigest(for: patient, path: path) == finalization.finalNote.sha256)
            citations.append(.init(label: "F\(citations.count + 1)", id: encounter.metadata.encounterID, path: path,
                                   sha256: finalization.finalNote.sha256))
            if let addendum = finalization.addenda.first { addendumID = addendum.metadata.addendumID }
        }
        let asset = try #require(patient.rawAssets.first)
        let assetPath = asset.originalURL.path.replacingOccurrences(of: patient.url.path + "/", with: "")
        #expect(store.sourceFileDigest(for: patient, path: assetPath) == asset.sha256)
        #expect(store.sourceFileDigest(for: patient, path: "../patient.yaml") == nil)
        #expect(store.sourceFileDigest(for: patient, path: "content/notes/final/ausente.md") == nil)

        let addendum = try #require(addendumID)
        let pages = [page("index.md", "[Resumo](summary.md)"), page("summary.md", "Texto", citations: citations)]
        let ids = Set(citations.map(\.id))
        let read = PatientWikiSourceState.current(for: patient, pages: pages, generationSourceIDs: ids.union([addendum]))
        #expect(PatientWikiLint.run(pages, state: read).isEmpty)
        let before = PatientWikiSourceState.current(for: patient, pages: pages, generationSourceIDs: ids)
        #expect(PatientWikiLint.run(pages, state: before).map(\.rule) == [.addendumAfterNote])
    }

    @Test("an addendum written after the generation is reported on the pages that cite the note")
    func addendumAfterPublication() throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-wiki-addendum-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let vault = try SyntheticReleaseSeeder().seed(in: parent, at: Date())
        let name = SyntheticPatientScenarios.patients[0].name
        let before = try #require(vault.patients.first { $0.displayName == name })
        let wiki = try PatientWikiStore().load(for: before)
        let pages = try #require(wiki.pages)
        let ids = Set(try #require(wiki.summary).sources.map(\.id))
        #expect(PatientWikiLint.run(pages, state: .current(for: before, pages: pages, generationSourceIDs: ids)).isEmpty)

        let cited = Set(pages.flatMap(\.citations).map(\.id))
        let encounter = try #require(before.encounters.first { cited.contains($0.metadata.encounterID) })
        _ = try ClinicalAddendumWriter().add(patient: before, encounter: encounter,
            identity: try AddendumIdentity.generate(at: Date()), reason: "Complemento sintético",
            body: "Adendo sintético após a wiki.", createdAt: Date())
        let after = try #require(try VaultReader().open(vault.url).patients.first { $0.displayName == name })
        let findings = PatientWikiLint.run(pages, state: .current(for: after, pages: pages, generationSourceIDs: ids))
        #expect(!findings.isEmpty && findings.allSatisfy { $0.rule == .addendumAfterNote })
        #expect(Set(findings.map(\.page)) == Set(pages.filter {
            $0.citations.contains { $0.id == encounter.metadata.encounterID }
        }.map(\.path)))
    }

    // MARK: Store

    @Test("publishes every page with file-hash citations and reads the same generation back")
    func publishAndLoad() throws {
        try withPatient { _, patient in
            let store = PatientWikiStore()
            let summary = try store.publishWiki(for: patient, publication: publication(), expectedSummaryData: nil,
                                                expectedCorrectionsData: nil)
            #expect(String(decoding: summary.persistedData, as: UTF8.self).contains(PatientWikiStore.pagesSchema))
            #expect(summary.citations == [citation])
            #expect(summary.pageEntries?.map(\.path) == ["index.md", "problemas/cefaleia.md"])
            let loaded = try store.load(for: patient)
            #expect(loaded.summary == summary)
            #expect(loaded.pagesIssue == nil)
            let pages = try #require(loaded.pages)
            #expect(pages.map(\.path) == ["summary.md", "index.md", "problemas/cefaleia.md"])
            #expect(pages[2].citations == [citation])
            #expect(pages[2].markdown == "# Cefaleia\n\n\(clinicalSentence) [F1]\n\n[Índice](../index.md)\n")
            let pageText = try String(contentsOf: patient.url.appending(path: "wiki/problemas/cefaleia.md"), encoding: .utf8)
            #expect(pageText.contains(#""sha256":"\#(fileHash)""#) && pageText.contains(#""id":"\#(encounterID)""#))
            #expect(PatientWikiLint.structure(pages).isEmpty)
        }
    }

    @Test("a generation keeps review, overview, corrections and unknown files byte for byte and drops its old pages")
    func carriesFilesOwnedByOtherFlows() throws {
        try withPatient { _, patient in
            let store = PatientWikiStore()
            let wiki = patient.url.appending(path: "wiki")
            let first = try store.publishWiki(for: patient, publication: publication(extra: "problemas/sono.md"),
                                              expectedSummaryData: nil, expectedCorrectionsData: nil)
            let owned: [String: Data] = ["review.json": Data("{\"sintetico\":1}\n".utf8),
                                         "overview.json": Data("{\"sintetico\":2}\n".utf8),
                                         "corrections.md": Data("Correção sintética\n".utf8),
                                         ".DS_Store": Data([0, 1, 2]),
                                         "future/nested/data.bin": Data("formato futuro".utf8),
                                         "problemas/manual.md": Data("Página fora da lista\n".utf8)]
            try FileManager.default.createDirectory(at: wiki.appending(path: "future/nested"), withIntermediateDirectories: true)
            for (name, data) in owned { try data.write(to: wiki.appending(path: name)) }
            _ = try store.publishWiki(for: patient, publication: publication(), expectedSummaryData: first.persistedData,
                                      expectedCorrectionsData: owned["corrections.md"])
            for (name, data) in owned { #expect(try Data(contentsOf: wiki.appending(path: name)) == data, "\(name)") }
            #expect(!FileManager.default.fileExists(atPath: wiki.appending(path: "problemas/sono.md").path))
            #expect(try store.load(for: patient).pages?.count == 3)
            #expect(try leftovers(patient).isEmpty)
        }
    }

    @Test("log.md grows by one entry per generation, keeps earlier bytes and holds no clinical text")
    func logIsAppendOnly() throws {
        try withPatient { _, patient in
            let store = PatientWikiStore()
            let log = patient.url.appending(path: "wiki/log.md")
            let first = try store.publishWiki(for: patient, publication: publication(), expectedSummaryData: nil,
                                              expectedCorrectionsData: nil)
            let firstLog = try Data(contentsOf: log)
            var second = publication()
            second.log = logEntry(findings: [.init(rule: .brokenLink, page: "index.md", detail: "problemas/ausente.md")])
            _ = try store.publishWiki(for: patient, publication: second, expectedSummaryData: first.persistedData,
                                      expectedCorrectionsData: nil)
            let secondLog = try Data(contentsOf: log)
            #expect(secondLog.starts(with: firstLog))
            #expect(secondLog == firstLog + Data(second.log.markdown.utf8))
            let text = String(decoding: secondLog, as: UTF8.self)
            #expect(text.hasPrefix("# Registro da wiki\n"))
            for expected in ["- Modelo: synthetic-model", "- Prompt: \(AIPromptCatalog.patientWiki.id)",
                             "- Fingerprint das fontes: \(fileHash)",
                             "  - F1 · \(encounterID) · content/notes/final/\(encounterID).md · sha256 \(fileHash)",
                             "  - problemas/cefaleia.md", "- Conferência: sem avisos",
                             "- Conferência: 1 aviso", "  - broken_link · index.md · problemas/ausente.md"] {
                #expect(text.contains(expected), "\(expected)")
            }
            #expect(!text.contains(clinicalSentence) && !text.contains("Cefaleia") && !text.contains("Resumo sintético"))
        }
    }

    @Test("log entries name their kind and carry token counts only when the provider reported them")
    func logKindAndTokens() {
        let rebuild = logEntry().markdown
        #expect(rebuild.contains("- Tipo: rebuild\n"))
        #expect(!rebuild.contains("Tokens") && !rebuild.contains("não reenviadas") && !rebuild.contains("mantidas"))
        var ingest = logEntry()
        ingest.kind = .ingest
        ingest.correctionsDigest = textHash
        ingest.wikiUsage = OpenAITextUsage(inputTokens: 1_234, outputTokens: 567)
        ingest.codingUsage = .init(bridge: OpenAITextUsage(inputTokens: 40, outputTokens: 12), decisionInputTokens: 90)
        ingest.previousSourceCount = 3
        ingest.keptPages = ["problemas/enxaqueca.md"]
        let text = ingest.markdown
        for expected in ["- Tipo: ingest\n", "- Digest das correções: \(textHash)",
                         "- Tokens da wiki: entrada 1234 · saída 567",
                         "- Tokens da codificação SNOMED: ponte entrada 40 · saída 12; decisão entrada 90",
                         "- Fontes já citadas, não reenviadas: 3",
                         "- Páginas mantidas sem alteração (1):\n  - problemas/enxaqueca.md"] {
            #expect(text.contains(expected), "\(expected)")
        }
        var reasoned = logEntry()
        reasoned.reason = "pedida"
        #expect(reasoned.markdown.contains("- Tipo: rebuild · motivo: pedida\n"))
    }

    @Test("a stale summary or corrections file refuses the generation and keeps the wiki")
    func compareAndSwap() throws {
        try withPatient { _, patient in
            let store = PatientWikiStore()
            let first = try store.publishWiki(for: patient, publication: publication(), expectedSummaryData: nil,
                                              expectedCorrectionsData: nil)
            let before = try tree(patient)
            expectRule("wiki.revision_conflict") {
                _ = try store.publishWiki(for: patient, publication: publication(), expectedSummaryData: nil,
                                          expectedCorrectionsData: nil)
            }
            expectRule("wiki.revision_conflict") {
                _ = try store.publishWiki(for: patient, publication: publication(), expectedSummaryData: first.persistedData,
                                          expectedCorrectionsData: Data("outra\n".utf8))
            }
            #expect(try tree(patient) == before)
            #expect(try leftovers(patient).isEmpty)
        }
    }

    @Test("a failure before or after the swap leaves the previous wiki whole; readers see one generation", arguments: [
        PatientWikiWriteStep.candidateWritten, .published,
    ])
    func failedPublicationKeepsPreviousWiki(step: PatientWikiWriteStep) throws {
        try withPatient { _, patient in
            let first = try PatientWikiStore().publishWiki(for: patient, publication: publication(extra: "problemas/sono.md"),
                expectedSummaryData: nil, expectedCorrectionsData: nil)
            let before = try tree(patient)
            var observed: [Int] = []
            let failing = PatientWikiStore(faultInjector: { current in
                // A reader at each step sees a complete generation: the old one before the swap,
                // the new one right after it.
                let snapshot = try PatientWikiStore().load(for: patient)
                #expect(snapshot.summaryIssue == nil && snapshot.pagesIssue == nil)
                let pages = try #require(snapshot.pages)
                #expect(pages.map(\.path) == ["summary.md"] + (snapshot.summary?.pageEntries?.map(\.path) ?? []))
                observed.append(pages.count)
                if current == step { throw SyntheticPagesFailure() }
            })
            #expect(throws: SyntheticPagesFailure.self) {
                _ = try failing.publishWiki(for: patient, publication: publication(), expectedSummaryData: first.persistedData,
                                            expectedCorrectionsData: nil)
            }
            #expect(observed == (step == .candidateWritten ? [4] : [4, 3]))
            #expect(try tree(patient) == before)
            #expect(try PatientWikiStore().load(for: patient).summary == first)
            #expect(try leftovers(patient).isEmpty)
        }
    }

    @Test("a write into the wiki during publication is kept and the generation is refused", arguments: [
        PatientWikiWriteStep.candidateWritten, .published,
    ])
    func concurrentWriteIsNotLost(step: PatientWikiWriteStep) throws {
        try withPatient { _, patient in
            let first = try PatientWikiStore().publishWiki(for: patient, publication: publication(),
                expectedSummaryData: nil, expectedCorrectionsData: nil)
            let review = Data("{\"decisao\":\"concorrente\"}\n".utf8)
            let racing = PatientWikiStore(faultInjector: { current in
                guard current == step else { return }
                // Before the swap the writer hits wiki/; after it, the directory that was swapped out.
                let directory = step == .candidateWritten ? patient.url.appending(path: "wiki")
                    : try #require(try FileManager.default.contentsOfDirectory(at: recovery(patient),
                        includingPropertiesForKeys: nil).first)
                try review.write(to: directory.appending(path: "review.json"))
            })
            expectRule("wiki.revision_conflict") {
                _ = try racing.publishWiki(for: patient, publication: publication(extra: "problemas/sono.md"),
                    expectedSummaryData: first.persistedData, expectedCorrectionsData: nil)
            }
            #expect(try Data(contentsOf: patient.url.appending(path: "wiki/review.json")) == review)
            #expect(try PatientWikiStore().load(for: patient).summary == first)
            #expect(try leftovers(patient).isEmpty)
        }
    }

    @Test("a symbolic link inside wiki stops the generation without following it")
    func symbolicLinkStopsPublication() throws {
        try withPatient { vault, patient in
            let outside = vault.url.deletingLastPathComponent().appending(path: "fora.md")
            try Data("fora\n".utf8).write(to: outside)
            try FileManager.default.createSymbolicLink(at: patient.url.appending(path: "wiki/link.md"), withDestinationURL: outside)
            expectRule("filesystem.symlink") {
                _ = try PatientWikiStore().publishWiki(for: patient, publication: publication(), expectedSummaryData: nil,
                                                       expectedCorrectionsData: nil)
            }
            #expect(try Data(contentsOf: outside) == Data("fora\n".utf8))
            #expect(!FileManager.default.fileExists(atPath: patient.url.appending(path: "wiki/index.md").path))
        }
    }

    @Test("invalid pages and citations are refused before anything is written")
    func invalidPublicationIsRefused() throws {
        try withPatient { _, patient in
            var noIndex = publication()
            noIndex.pages.removeFirst()
            var traversal = publication()
            traversal.pages.append(page("../fora.md", "x"))
            var badCitation = publication()
            badCitation.pages[1] = page("problemas/cefaleia.md", "x [F1]", citations: [.init(label: "F1", id: "pt_outro",
                path: "patient.yaml", sha256: fileHash)])
            var summaryMismatch = publication()
            summaryMismatch.summary.citations = [.init(label: "F1", id: assetID, path: citation.path, sha256: fileHash)]
            let candidates: [(String, PatientWikiPublication)] = [("wiki.pages", noIndex), ("wiki.pages", traversal),
                ("wiki.citation", badCitation), ("wiki.citation", summaryMismatch)]
            for (rule, candidate) in candidates {
                expectRule(rule) {
                    _ = try PatientWikiStore().publishWiki(for: patient, publication: candidate, expectedSummaryData: nil,
                                                           expectedCorrectionsData: nil)
                }
            }
            let written = try tree(patient)
            let left = try leftovers(patient)
            #expect(written.isEmpty && left.isEmpty)
        }
    }

    @Test("a single-summary wiki still reads without pages and a generation replaces it")
    func legacySummaryCompatibility() throws {
        try withPatient { _, patient in
            let store = PatientWikiStore()
            var legacyInput = publication().summary
            legacyInput.citations = nil
            let legacy = try store.saveSummary(for: patient, input: legacyInput, expectedData: nil, expectedCorrectionsData: nil)
            #expect(String(decoding: legacy.persistedData, as: UTF8.self).contains("openpep/patient-wiki@3"))
            let loaded = try store.load(for: patient)
            #expect(loaded.summary == legacy && loaded.pages == nil && loaded.pagesIssue == nil)
            let summary = try store.publishWiki(for: patient, publication: publication(), expectedSummaryData: legacy.persistedData,
                                                expectedCorrectionsData: nil)
            #expect(try store.load(for: patient).summary == summary)
        }
    }

    @Test("a page edited outside the app is reported and summary.md stays readable")
    func editedPageIsReported() throws {
        try withPatient { _, patient in
            let summary = try PatientWikiStore().publishWiki(for: patient, publication: publication(),
                expectedSummaryData: nil, expectedCorrectionsData: nil)
            let url = patient.url.appending(path: "wiki/problemas/cefaleia.md")
            try (try Data(contentsOf: url) + Data("Linha editada.\n".utf8)).write(to: url)
            let loaded = try PatientWikiStore().load(for: patient)
            #expect(loaded.summary == summary)
            #expect(loaded.pages == nil)
            #expect(loaded.pagesIssue?.contains("mudaram") == true)
        }
    }

    // MARK: Fixtures

    private var citation: PatientWikiCitation {
        PatientWikiCitation(label: "F1", id: encounterID, path: "content/notes/final/\(encounterID).md", sha256: fileHash)
    }

    private func logEntry(findings: [PatientWikiLintFinding] = []) -> PatientWikiLogEntry {
        PatientWikiLogEntry(generatedAt: "2026-09-05T12:34:56Z", model: "synthetic-model",
            promptVersion: AIPromptCatalog.patientWiki.id, sourceFingerprint: fileHash, evidenceFingerprint: textHash,
            sent: [citation], pages: ["index.md", "summary.md", "problemas/cefaleia.md"], findings: findings)
    }

    private func publication(extra: String? = nil) -> PatientWikiPublication {
        var index = "# Índice\n\n- [Resumo](summary.md)\n- [Cefaleia](problemas/cefaleia.md)"
        var pages = [page("index.md", index), page("problemas/cefaleia.md",
            "# Cefaleia\n\n\(clinicalSentence) [F1]\n\n[Índice](../index.md)", citations: [citation])]
        if let extra {
            index += "\n- [Outra](\(extra))"
            pages[0] = page("index.md", index)
            pages.append(page(extra, "# Outra\n\nTexto sintético [F1]", citations: [citation]))
        }
        return PatientWikiPublication(
            summary: PatientWikiSummaryInput(markdown: "# Resumo breve\n\nResumo sintético [F1]", sourceFingerprint: fileHash,
                model: "synthetic-model", generatedAt: "2026-09-05T12:34:56Z",
                sources: [PatientWikiSource(id: encounterID, path: citation.path, sha256: textHash)],
                overview: "Resumo sintético", exclusions: PatientWikiExclusions(), promptVersion: AIPromptCatalog.patientWiki.id,
                evidenceFingerprint: textHash, citations: [citation]),
            pages: pages, log: logEntry())
    }

    private func recovery(_ patient: PatientSummary) -> URL {
        patient.url.deletingLastPathComponent().deletingLastPathComponent().appending(path: "recovery")
    }

    private func leftovers(_ patient: PatientSummary) throws -> [String] {
        guard FileManager.default.fileExists(atPath: recovery(patient).path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: recovery(patient).path)
    }

    private func tree(_ patient: PatientSummary) throws -> [String: Data] {
        let root = patient.url.appending(path: "wiki")
        var result: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            result[url.path.replacingOccurrences(of: root.path + "/", with: "")] = try Data(contentsOf: url)
        }
        return result
    }

    private func expectRule(_ rule: String, operation: () throws -> Void) {
        do {
            try operation()
            Issue.record("a operação deveria falhar com \(rule)")
        } catch let issue as VaultValidationIssue {
            #expect(issue.rule == rule)
        } catch {
            Issue.record("erro inesperado: \(error)")
        }
    }

    private func withPatient(_ body: (VaultSummary, PatientSummary) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "openpep-wiki-pages-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = try VaultCreator().create(
            in: directory,
            identity: VaultCreationIdentity(vaultID: "vlt_0198f5c0-7f36-7b65-9f31-11a0d536a21f",
                                            deviceID: "dev_0198f5c1-0d8f-7f8f-82a2-0e4390d41a22"),
            createdAt: ISO8601DateFormatter().date(from: "2026-09-05T12:00:00Z")!)
        let patient = try PatientCreator().createRegistered(
            in: vault.url, identity: PatientCreationIdentity(patientID: patientID),
            input: PatientRecordInput(fullName: "Paciente Wiki Sintético", preferredName: nil, birthDate: nil,
                                      contacts: [], identifiers: [], alerts: []),
            createdAt: ISO8601DateFormatter().date(from: "2026-09-05T12:01:00Z")!)
        try body(try VaultReader().open(vault.url), patient)
        // The vault stays valid for the app after every operation above.
        #expect(try VaultReader().open(vault.url).patients.map(\.patientID) == [patientID])
    }
}

private struct SyntheticPagesFailure: Error {}
