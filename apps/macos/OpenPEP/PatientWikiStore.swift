// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

struct PatientWikiSource: Codable, Equatable, Sendable {
    let id: String
    let path: String
    let sha256: String
}

struct PatientWikiSummaryInput: Equatable, Sendable {
    let markdown: String
    let sourceFingerprint: String
    let model: String
    let generatedAt: String
    let sources: [PatientWikiSource]
    var overview: String? = nil
    var exclusions: PatientWikiExclusions? = nil
    var proposals: [PatientWikiFact] = []
    var promptVersion: String? = nil
    var omittedFactCount: Int = 0
    /// Sources without the corrections block; written so a new note does not block IPS review.
    var evidenceFingerprint: String? = nil
    /// File hashes of the sources cited in summary.md; set only by a multi-page publication.
    var citations: [PatientWikiCitation]? = nil
}

struct PatientWikiSummary: Equatable, Sendable {
    let markdown: String
    let sourceFingerprint: String
    let model: String
    let generatedAt: String
    let sources: [PatientWikiSource]
    let overview: String?
    let exclusions: PatientWikiExclusions?
    let proposals: [PatientWikiFact]
    let promptVersion: String?
    let omittedFactCount: Int
    let evidenceFingerprint: String?
    /// File hashes of the sources cited in the narrative (multi-page wiki only).
    let citations: [PatientWikiCitation]
    /// The other pages of this generation; nil for a wiki with a single summary.
    let pageEntries: [PatientWikiPageEntry]?
    let persistedData: Data

    init(
        markdown: String,
        sourceFingerprint: String,
        model: String,
        generatedAt: String,
        sources: [PatientWikiSource],
        overview: String?,
        exclusions: PatientWikiExclusions?,
        proposals: [PatientWikiFact],
        promptVersion: String? = nil,
        omittedFactCount: Int = 0,
        evidenceFingerprint: String? = nil,
        citations: [PatientWikiCitation] = [],
        pageEntries: [PatientWikiPageEntry]? = nil,
        persistedData: Data
    ) {
        self.markdown = markdown
        self.sourceFingerprint = sourceFingerprint
        self.model = model
        self.generatedAt = generatedAt
        self.sources = sources
        self.overview = overview
        self.exclusions = exclusions
        self.proposals = proposals
        self.promptVersion = promptVersion
        self.omittedFactCount = omittedFactCount
        self.evidenceFingerprint = evidenceFingerprint
        self.citations = citations
        self.pageEntries = pageEntries
        self.persistedData = persistedData
    }

    /// summary.md as a page of the multi-page wiki.
    var page: PatientWikiPage {
        PatientWikiPage(path: PatientWikiPagePath.summary, title: "Resumo", markdown: markdown, citations: citations)
    }

    /// IPS review stays valid while the evidence is unchanged; a complementary note or a
    /// legacy correction asks for regeneration but does not block review. Summaries without
    /// the evidence fingerprint keep the full comparison.
    func allowsReview(in context: PatientWikiContext) -> Bool {
        if let evidenceFingerprint { return evidenceFingerprint == context.evidenceFingerprint }
        return sourceFingerprint == context.fingerprint
    }
}

struct PatientWikiCorrections: Equatable, Sendable {
    let markdown: String
    let persistedData: Data
}

struct PatientWikiSnapshot: Equatable, Sendable {
    let summary: PatientWikiSummary?
    let corrections: PatientWikiCorrections?
    let summaryIssue: String?
    let correctionsIssue: String?
    /// Every page of a multi-page wiki, summary.md included, read as one consistent generation.
    var pages: [PatientWikiPage]? = nil
    var pagesIssue: String? = nil
}

/// One generation of the multi-page wiki: summary.md, every other page and its log.md entry.
struct PatientWikiPublication: Sendable {
    var summary: PatientWikiSummaryInput
    /// Every page except summary.md; index.md is required.
    var pages: [PatientWikiPage]
    var log: PatientWikiLogEntry
}

enum PatientWikiWriteStep: Equatable, Sendable {
    case candidateWritten
    case published
}

struct PatientWikiStore {
    typealias FaultInjector = (PatientWikiWriteStep) throws -> Void

    private struct SummaryHeader: Codable, Equatable {
        let schema: String
        let patientID: String
        let sourceFingerprint: String
        let model: String
        let generatedAt: String
        let sources: [PatientWikiSource]
        let overview: String?
        let exclusions: PatientWikiExclusions?
        let proposals: [PatientWikiFact]?
        let promptVersion: String?
        let omittedFactCount: Int?
        var evidenceFingerprint: String? = nil
        var citations: [PatientWikiCitation]? = nil
        var pages: [PatientWikiPageEntry]? = nil

        enum CodingKeys: String, CodingKey {
            case schema
            case patientID = "patient_id"
            case sourceFingerprint = "source_fingerprint"
            case model
            case generatedAt = "generated_at"
            case sources
            case overview, exclusions, proposals
            case promptVersion = "prompt_version"
            case omittedFactCount = "omitted_fact_count"
            case evidenceFingerprint = "evidence_fingerprint"
            case citations, pages
        }
    }

    private let fileManager: FileManager
    private let faultInjector: FaultInjector?

    init(fileManager: FileManager = .default, faultInjector: FaultInjector? = nil) {
        self.fileManager = fileManager
        self.faultInjector = faultInjector
    }

    /// A generation replaces the whole directory at once. A read that straddles that swap finds
    /// pages that do not match summary.md and reads once more.
    func load(for patient: PatientSummary) throws -> PatientWikiSnapshot {
        let first = try loadOnce(for: patient)
        guard first.pagesChanged else { return first.snapshot }
        return try loadOnce(for: patient).snapshot
    }

    private func loadOnce(for patient: PatientSummary) throws -> (snapshot: PatientWikiSnapshot, pagesChanged: Bool) {
        let wikiURL = try validatedWikiDirectory(for: patient)
        let summaryURL = wikiURL.appending(path: "summary.md", directoryHint: .notDirectory)
        let correctionsURL = wikiURL.appending(path: "corrections.md", directoryHint: .notDirectory)

        var summary: PatientWikiSummary?
        var summaryIssue: String?
        do {
            if let data = try readManagedFileIfPresent(summaryURL) {
                summary = try decodeSummary(data, patientID: patient.patientID, source: summaryURL.path)
            }
        } catch {
            summaryIssue = wikiIssueText(error)
        }

        var corrections: PatientWikiCorrections?
        var correctionsIssue: String?
        do {
            if let data = try readManagedFileIfPresent(correctionsURL) {
                corrections = PatientWikiCorrections(
                    markdown: try decodeMarkdown(
                        data,
                        maximumBytes: 256 * 1_024,
                        source: correctionsURL.path
                    ),
                    persistedData: data
                )
            }
        } catch {
            correctionsIssue = wikiIssueText(error)
        }

        var pages: [PatientWikiPage]?
        var pagesIssue: String?
        var pagesChanged = false
        if let summary, let entries = summary.pageEntries {
            do {
                pages = try [summary.page] + entries.map { entry in
                    let url = wikiURL.appending(path: entry.path, directoryHint: .notDirectory)
                    guard let data = try readManagedFileIfPresent(url), PatientAIContext.digest(data) == entry.sha256 else {
                        pagesChanged = true
                        throw wikiIssue("wiki.pages_changed", entry.path, "As páginas da wiki mudaram durante a leitura. Reabra a wiki.")
                    }
                    return try decodePage(data, path: entry.path, patientID: patient.patientID)
                }
            } catch {
                pagesIssue = wikiIssueText(error)
            }
        }

        return (PatientWikiSnapshot(
            summary: summary,
            corrections: corrections,
            summaryIssue: summaryIssue,
            correctionsIssue: correctionsIssue,
            pages: pages,
            pagesIssue: pagesIssue
        ), pagesChanged)
    }

    func saveSummary(
        for patient: PatientSummary,
        input: PatientWikiSummaryInput,
        expectedData: Data?,
        expectedCorrectionsData: Data?,
        validateSources: () throws -> Void = {}
    ) throws -> PatientWikiSummary {
        let normalizedMarkdown = try normalizeMarkdown(input.markdown, maximumBytes: 1_048_576)
        let header = header(for: patient, input: input, pages: nil)
        try validate(header, expectedPatientID: patient.patientID)
        let candidateData = try encodeSummary(header: header, markdown: normalizedMarkdown)
        let wikiURL = try validatedWikiDirectory(for: patient)
        let summaryURL = wikiURL.appending(path: "summary.md", directoryHint: .notDirectory)
        let correctionsURL = wikiURL.appending(path: "corrections.md", directoryHint: .notDirectory)

        try coordinatedWrite(wikiURL) { coordinatedWiki in
            let destination = coordinatedWiki.appending(path: summaryURL.lastPathComponent)
            let corrections = coordinatedWiki.appending(path: correctionsURL.lastPathComponent)
            try assertExpectedData(expectedCorrectionsData, at: corrections)
            try publish(candidateData, to: destination, expectedData: expectedData) {
                try validateSources()
                try assertExpectedData(expectedCorrectionsData, at: corrections)
            }
        }
        let summary = try decodeSummary(candidateData, patientID: patient.patientID, source: summaryURL.path)
        PatientClinicalChange.post(for: patient)
        return summary
    }

    func saveCorrections(
        for patient: PatientSummary,
        markdown: String,
        expectedData: Data?
    ) throws -> PatientWikiCorrections {
        let normalized = try normalizeMarkdown(markdown, maximumBytes: 256 * 1_024)
        let candidateData = Data(normalized.utf8)
        let wikiURL = try validatedWikiDirectory(for: patient)
        let correctionsURL = wikiURL.appending(path: "corrections.md", directoryHint: .notDirectory)
        try coordinatedWrite(wikiURL) { coordinatedWiki in
            try publish(
                candidateData,
                to: coordinatedWiki.appending(path: correctionsURL.lastPathComponent),
                expectedData: expectedData
            ) {}
        }
        PatientClinicalChange.post(for: patient)
        return PatientWikiCorrections(markdown: normalized, persistedData: candidateData)
    }

    /// Professional selection after a published generation; never inferred by AI.
    func removeConfirmedCorrectionLines(
        for patient: PatientSummary,
        lineIndices: Set<Int>,
        generatedSummaryData: Data,
        usedCorrectionsData: Data,
        validateSources: () throws -> Void = {}
    ) throws -> PatientWikiCorrections {
        let markdown = try decodeMarkdown(usedCorrectionsData, maximumBytes: 256 * 1_024, source: "corrections.md")
        let lines = markdown.components(separatedBy: "\n")
        guard !lineIndices.isEmpty,
              lineIndices.allSatisfy({ lines.indices.contains($0) && !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }) else {
            throw wikiIssue("wiki.correction_selection", "/", "Selecione somente as correções que conferiu no resumo atualizado.")
        }
        let remaining = lines.enumerated().filter { !lineIndices.contains($0.offset) }.map(\.element).joined(separator: "\n")
        let normalized = try normalizeMarkdown(remaining, maximumBytes: 256 * 1_024)
        let candidateData = Data(normalized.utf8)
        let wikiURL = try validatedWikiDirectory(for: patient)
        try coordinatedWrite(wikiURL) { coordinatedWiki in
            let summary = coordinatedWiki.appending(path: "summary.md")
            let corrections = coordinatedWiki.appending(path: "corrections.md")
            try assertExpectedData(generatedSummaryData, at: summary)
            try publish(candidateData, to: corrections, expectedData: usedCorrectionsData) {
                try assertExpectedData(generatedSummaryData, at: summary)
                try validateSources()
            }
        }
        // Corrections participate in the fingerprint; trigger ordinary revalidation.
        PatientClinicalChange.post(for: patient)
        return PatientWikiCorrections(markdown: normalized, persistedData: candidateData)
    }

    private func header(for patient: PatientSummary, input: PatientWikiSummaryInput,
                        pages: [PatientWikiPageEntry]?) -> SummaryHeader {
        SummaryHeader(
            schema: pages != nil ? Self.pagesSchema
                : input.proposals.contains(where: \.requiresIPSSchema) ? "openpep/patient-wiki@4" : input.promptVersion == nil
                ? (input.overview == nil ? "openpep/patient-wiki@1" : "openpep/patient-wiki@2")
                : "openpep/patient-wiki@3",
            patientID: patient.patientID,
            sourceFingerprint: input.sourceFingerprint,
            model: input.model,
            generatedAt: input.generatedAt,
            sources: input.sources,
            overview: input.overview?.precomposedStringWithCanonicalMapping,
            exclusions: input.exclusions,
            proposals: input.overview == nil ? nil : input.proposals,
            promptVersion: input.promptVersion,
            omittedFactCount: input.overview == nil ? nil : input.omittedFactCount,
            evidenceFingerprint: input.overview == nil ? nil : input.evidenceFingerprint,
            citations: pages == nil ? nil : input.citations ?? [],
            pages: pages
        )
    }

    static let pagesSchema = "openpep/patient-wiki@5"
    static let pageSchema = "openpep/patient-wiki-page@1"
    static let maximumLogBytes = 8 * 1_048_576

    /// Publishes every page of a generation at once. The new wiki/ is assembled in the vault's
    /// recovery/ folder, with the files other flows own (review.json, overview.json, corrections.md)
    /// copied byte for byte, reopened and checked, then swapped with the current directory in one
    /// rename. The directory swapped out must still hold exactly what was read before, or the
    /// swap is undone. log.md receives one more entry after its previous bytes.
    func publishWiki(
        for patient: PatientSummary,
        publication: PatientWikiPublication,
        expectedSummaryData: Data?,
        expectedCorrectionsData: Data?,
        validateSources: () throws -> Void = {}
    ) throws -> PatientWikiSummary {
        let pages = publication.pages
        guard pages.count < PatientWikiPagePath.maximumCount,
              pages.allSatisfy({ PatientWikiPagePath.isValid($0.path) && $0.path != PatientWikiPagePath.summary }),
              Set(pages.map(\.path)).count == pages.count,
              pages.contains(where: { $0.path == PatientWikiPagePath.index }) else {
            throw wikiIssue("wiki.pages", "/pages", "As páginas da wiki não formam um conjunto válido.")
        }
        var files: [String: Data] = [:]
        var entries: [PatientWikiPageEntry] = []
        for page in pages {
            let data = try encodePage(page, patientID: patient.patientID)
            files[page.path] = data
            entries.append(PatientWikiPageEntry(path: page.path, sha256: PatientAIContext.digest(data)))
        }
        let header = header(for: patient, input: publication.summary, pages: entries)
        try validate(header, expectedPatientID: patient.patientID)
        let summaryData = try encodeSummary(header: header,
            markdown: normalizeMarkdown(publication.summary.markdown, maximumBytes: 1_048_576))
        files[PatientWikiPagePath.summary] = summaryData
        let logEntry = Data(publication.log.markdown.utf8)
        let wikiURL = try validatedWikiDirectory(for: patient)
        let recovery = try recoveryDirectory(for: patient)

        try coordinatedWrite(wikiURL) { wiki in
            let before = try tree(at: wiki)
            guard before[PatientWikiPagePath.summary] == expectedSummaryData,
                  before["corrections.md"] == expectedCorrectionsData else {
                throw wikiIssue("wiki.revision_conflict", wiki.path, "A wiki mudou. Reabra antes de salvar.")
            }
            // The generation replaces index.md, summary.md, log.md and the pages the previous
            // summary.md listed; everything else in wiki/ is carried over byte for byte.
            let previousPages = before[PatientWikiPagePath.summary].flatMap {
                try? decodeSummary($0, patientID: patient.patientID, source: PatientWikiPagePath.summary)
            }?.pageEntries?.map(\.path) ?? []
            let owned = PatientWikiPagePath.generated.union(previousPages)
            var candidate = files
            for (path, data) in before where !owned.contains(path) && candidate[path] == nil {
                candidate[path] = data
            }
            let log = (before[PatientWikiPagePath.log] ?? Data(PatientWikiLogEntry.header.utf8)) + logEntry
            guard log.count <= Self.maximumLogBytes else {
                throw wikiIssue("wiki.maximum_size", PatientWikiPagePath.log, "O registro da wiki excede 8 MiB.")
            }
            candidate[PatientWikiPagePath.log] = log
            try swapIn(candidate, at: wiki, recovery: recovery, expected: before, validate: validateSources)
        }
        let summary = try decodeSummary(summaryData, patientID: patient.patientID, source: PatientWikiPagePath.summary)
        PatientClinicalChange.post(for: patient)
        return summary
    }

    private func swapIn(_ candidate: [String: Data], at wiki: URL, recovery: URL,
                        expected before: [String: Data], validate: () throws -> Void) throws {
        let staging = recovery.appending(path: "wiki-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        var preserveStaging = false
        defer {
            if !preserveStaging, pathExists(staging) { try? fileManager.removeItem(at: staging) }
        }
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        for (path, data) in candidate.sorted(by: { $0.key < $1.key }) {
            let url = staging.appending(path: path, directoryHint: .notDirectory)
            let folder = url.deletingLastPathComponent()
            if !pathExists(folder) { try fileManager.createDirectory(at: folder, withIntermediateDirectories: true) }
            try data.write(to: url, options: [.withoutOverwriting])
        }
        guard try tree(at: staging) == candidate else {
            throw wikiIssue("wiki.reopen_mismatch", staging.path, "A wiki preparada diverge dos bytes validados.")
        }
        try faultInjector?(.candidateWritten)
        guard try tree(at: wiki) == before else {
            throw wikiIssue("wiki.revision_conflict", wiki.path, "A wiki mudou. Reabra antes de salvar.")
        }
        try validate()

        try atomicSwap(wiki, staging)
        var previous: [String: Data]?
        do {
            try faultInjector?(.published)
            previous = try tree(at: staging)
            guard previous == before else {
                throw wikiIssue("wiki.revision_conflict", wiki.path, "A wiki mudou durante a publicação e foi mantida.")
            }
            try validate()
            guard try tree(at: wiki) == candidate else {
                throw wikiIssue("wiki.reopen_mismatch", wiki.path, "A wiki reaberta diverge da escrita validada.")
            }
        } catch {
            do {
                try atomicSwap(wiki, staging)
                guard try tree(at: wiki) == (previous ?? before) else {
                    throw wikiIssue("wiki.rollback_mismatch", wiki.path, "A recuperação não restaurou a wiki anterior.")
                }
            } catch let recoveryError {
                preserveStaging = true
                throw wikiIssue("wiki.rollback_failed", staging.path,
                                "A recuperação da wiki falhou; a outra versão foi preservada em recovery. \(recoveryError.localizedDescription)")
            }
            throw error
        }
    }

    /// Every regular file under a wiki directory by relative path. Links and special files stop
    /// the publication instead of being followed or dropped.
    private func tree(at root: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        func visit(_ directory: URL, prefix: String, depth: Int) throws {
            for child in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) {
                let name = prefix + child.lastPathComponent
                let values = try child.resourceValues(forKeys: Set(keys))
                if values.isSymbolicLink == true {
                    throw wikiIssue("filesystem.symlink", name, "A wiki contém um link simbólico; nada foi publicado.")
                } else if values.isDirectory == true, depth < 4 {
                    try visit(child, prefix: name + "/", depth: depth + 1)
                } else if values.isRegularFile == true {
                    result[name] = try Data(contentsOf: child)
                } else {
                    throw wikiIssue("filesystem.regular_file", name, "A wiki contém um item não reconhecido; nada foi publicado.")
                }
            }
        }
        try visit(root, prefix: "", depth: 0)
        return result
    }

    private func recoveryDirectory(for patient: PatientSummary) throws -> URL {
        let patients = patient.url.deletingLastPathComponent()
        guard patients.lastPathComponent == "patients" else {
            throw wikiIssue("wiki.patient_binding", patient.patientID, "A wiki não pertence a um paciente válido.")
        }
        let recovery = patients.deletingLastPathComponent().appending(path: "recovery", directoryHint: .isDirectory)
        if !pathExists(recovery) { try fileManager.createDirectory(at: recovery, withIntermediateDirectories: false) }
        try requireDirectory(recovery)
        return recovery
    }

    private func atomicSwap(_ first: URL, _ second: URL) throws {
        let result = first.path.withCString { firstPath in
            second.path.withCString { secondPath in
                renameatx_np(AT_FDCWD, firstPath, AT_FDCWD, secondPath, UInt32(RENAME_SWAP))
            }
        }
        guard result == 0 else {
            if errno == ENOTSUP {
                throw wikiIssue("filesystem.atomic_swap", first.path, "Este volume não permite trocar a wiki de uma só vez.")
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private struct PageHeader: Codable, Equatable {
        let schema: String
        let patientID: String
        let title: String
        let citations: [PatientWikiCitation]

        enum CodingKeys: String, CodingKey {
            case schema, title, citations
            case patientID = "patient_id"
        }
    }

    private func encodePage(_ page: PatientWikiPage, patientID: String) throws -> Data {
        let title = page.title.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard isSafeShortText(title, maximum: 200) else {
            throw wikiIssue("wiki.page_title", page.path, "O título de uma página é inválido.")
        }
        try validateCitations(page.citations, patientID: patientID, path: page.path)
        let markdown = try normalizeMarkdown(page.markdown, maximumBytes: 256 * 1_024)
        guard !markdown.isEmpty else { throw wikiIssue("wiki.markdown", page.path, "Uma página da wiki está vazia.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let metadata = try encoder.encode(PageHeader(schema: Self.pageSchema, patientID: patientID,
                                                     title: title, citations: page.citations))
        return Data(("---\n" + String(decoding: metadata, as: UTF8.self) + "\n---\n" + markdown).utf8)
    }

    private func decodePage(_ data: Data, path: String, patientID: String) throws -> PatientWikiPage {
        guard PatientWikiPagePath.isValid(path), path != PatientWikiPagePath.summary,
              data.count <= 512 * 1_024,
              !data.starts(with: [0xef, 0xbb, 0xbf]),
              let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: { $0.value == 0x0d || $0.value == 0 }),
              text.precomposedStringWithCanonicalMapping.utf8.elementsEqual(text.utf8),
              text.hasPrefix("---\n"),
              let separator = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 4)..<text.endIndex) else {
            throw wikiIssue("wiki.page_format", path, "A página deve ser Markdown UTF-8, NFC e LF com metadados JSON.")
        }
        let metadata = String(text[text.index(text.startIndex, offsetBy: 4)..<separator.lowerBound])
        guard let header = try? JSONDecoder().decode(PageHeader.self, from: Data(metadata.utf8)),
              header.schema == Self.pageSchema, isSafeShortText(header.title, maximum: 200) else {
            throw wikiIssue("wiki.metadata", path, "Os metadados JSON da página são inválidos.")
        }
        guard header.patientID == patientID else {
            throw wikiIssue("wiki.patient_binding", path, "A página pertence a outro paciente.")
        }
        try validateCitations(header.citations, patientID: patientID, path: path)
        return PatientWikiPage(path: path, title: header.title, markdown: String(text[separator.upperBound...]),
                               citations: header.citations)
    }

    private func validateCitations(_ citations: [PatientWikiCitation], patientID: String, path: String) throws {
        var labels = Set<String>()
        guard citations.count <= 1_000 else {
            throw wikiIssue("wiki.citation", path, "Uma página cita fontes demais.")
        }
        for citation in citations {
            let registration = citation.id == patientID && citation.path == "patient.yaml"
            guard citation.label.range(of: "^F[1-9][0-9]{0,5}$", options: .regularExpression) != nil,
                  labels.insert(citation.label).inserted,
                  registration || (isWikiSourceID(citation.id) && isSafeSourcePath(citation.path)),
                  isSHA256(citation.sha256) else {
                throw wikiIssue("wiki.citation", path, "Uma citação da wiki não identifica uma fonte válida.")
            }
        }
    }

    private func validatePageEntries(_ pages: [PatientWikiPageEntry]) throws {
        guard pages.count < PatientWikiPagePath.maximumCount,
              pages.allSatisfy({ PatientWikiPagePath.isValid($0.path) && $0.path != PatientWikiPagePath.summary
                  && isSHA256($0.sha256) }),
              Set(pages.map(\.path)).count == pages.count,
              pages.contains(where: { $0.path == PatientWikiPagePath.index }) else {
            throw wikiIssue("wiki.pages", "/pages", "A lista de páginas da wiki é inválida.")
        }
    }

    /// SHA-256 of a cited source file as it is now, or nil when it is no longer a regular file.
    func sourceFileDigest(for patient: PatientSummary, path: String) -> String? {
        guard path == "patient.yaml" || isSafeSourcePath(path) else { return nil }
        let url = patient.url.appending(path: path, directoryHint: .notDirectory)
        guard (try? requireRegularFile(url)) != nil,
              let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        return PatientAIContext.digest(data)
    }

    func coordinatedWrite(_ wikiURL: URL, operation: (URL) throws -> Void) throws {
        var outcome: Result<Void, Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(
            writingItemAt: wikiURL,
            options: .forMerging,
            error: &coordinationError
        ) { coordinatedWiki in
            do {
                try requireDirectory(coordinatedWiki)
                try operation(coordinatedWiki)
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else {
            throw wikiIssue("filesystem.coordination", wikiURL.path, "A escrita coordenada da wiki não foi concluída.")
        }
        try outcome.get()
    }

    func publish(
        _ candidateData: Data,
        to destination: URL,
        expectedData: Data?,
        validateCompanion: () throws -> Void
    ) throws {
        try assertExpectedData(expectedData, at: destination)
        let token = UUID().uuidString.lowercased()
        let directory = destination.deletingLastPathComponent()
        let temporary = directory.appending(path: ".openpep-wiki-\(token)")
        let backup = directory.appending(path: ".openpep-wiki-backup-\(token)")
        var preserveBackup = false
        defer {
            if pathExists(temporary) { try? fileManager.removeItem(at: temporary) }
            if !preserveBackup, pathExists(backup) { try? fileManager.removeItem(at: backup) }
        }

        try candidateData.write(to: temporary, options: [.withoutOverwriting])
        try requireRegularFile(temporary)
        guard try Data(contentsOf: temporary) == candidateData else {
            throw wikiIssue("wiki.reopen_mismatch", temporary.path, "O candidato da wiki diverge dos bytes preparados.")
        }
        try faultInjector?(.candidateWritten)
        try assertExpectedData(expectedData, at: destination)
        try validateCompanion()

        let destinationExisted = expectedData != nil
        do {
            if destinationExisted {
                _ = try fileManager.replaceItemAt(
                    destination,
                    withItemAt: temporary,
                    backupItemName: backup.lastPathComponent,
                    options: [.usingNewMetadataOnly, .withoutDeletingBackupItem]
                )
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
            }
            try faultInjector?(.published)
            try validateCompanion()
            try requireRegularFile(destination)
            guard try Data(contentsOf: destination) == candidateData else {
                throw wikiIssue("wiki.reopen_mismatch", destination.path, "A wiki reaberta diverge da escrita validada.")
            }
            if destinationExisted { try fileManager.removeItem(at: backup) }
        } catch {
            let publicationError = error
            do {
                try recoverPublication(
                    destination: destination,
                    backup: backup,
                    expectedData: expectedData,
                    candidateData: candidateData
                )
            } catch let recoveryError {
                preserveBackup = true
                throw wikiIssue("wiki.rollback_failed", backup.path,
                                "A recuperação da wiki falhou; o estado concorrente e o backup foram preservados. \(recoveryError.localizedDescription)")
            }
            throw publicationError
        }
    }

    private func recoverPublication(
        destination: URL,
        backup: URL,
        expectedData: Data?,
        candidateData: Data
    ) throws {
        let current = try dataIfRegularFile(at: destination)
        if let expectedData {
            if current == expectedData { return }
            guard current == candidateData, pathExists(backup) else {
                throw wikiIssue("wiki.rollback_conflict", destination.path,
                                "A wiki mudou durante a recuperação e não foi substituída.")
            }
            _ = try fileManager.replaceItemAt(destination, withItemAt: backup)
            guard try dataIfRegularFile(at: destination) == expectedData else {
                throw wikiIssue("wiki.rollback_mismatch", destination.path,
                                "A recuperação não restaurou os bytes anteriores da wiki.")
            }
        } else if current == candidateData {
            try fileManager.removeItem(at: destination)
        } else if pathExists(destination) {
            throw wikiIssue("wiki.rollback_conflict", destination.path,
                            "A wiki mudou durante a recuperação e não foi removida.")
        }
    }

    func validatedWikiDirectory(for patient: PatientSummary) throws -> URL {
        guard OpenPEPIdentifier.isPatient(patient.patientID),
              patient.url.lastPathComponent == patient.patientID else {
            throw wikiIssue("wiki.patient_binding", patient.patientID, "A wiki não pertence a um paciente válido.")
        }
        let wikiURL = patient.url.appending(path: "wiki", directoryHint: .isDirectory)
        try requireDirectory(wikiURL)
        return wikiURL
    }

    func readManagedFileIfPresent(_ url: URL) throws -> Data? {
        guard pathExists(url) else { return nil }
        try requireRegularFile(url)
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 2_097_152 else {
            throw wikiIssue("wiki.maximum_size", url.path, "O arquivo da wiki excede 2 MiB.")
        }
        return try Data(contentsOf: url, options: [.mappedIfSafe])
    }

    private func assertExpectedData(_ expectedData: Data?, at url: URL) throws {
        let exists = pathExists(url)
        if let expectedData {
            guard exists, try dataIfRegularFile(at: url) == expectedData else {
                throw wikiIssue("wiki.revision_conflict", url.path, "A wiki mudou. Reabra antes de salvar.")
            }
        } else if exists {
            throw wikiIssue("wiki.revision_conflict", url.path, "A wiki foi criada por outra edição. Reabra antes de salvar.")
        }
    }

    private func dataIfRegularFile(at url: URL) throws -> Data? {
        guard pathExists(url) else { return nil }
        try requireRegularFile(url)
        return try Data(contentsOf: url)
    }

    private func encodeSummary(header: SummaryHeader, markdown: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let metadata = try encoder.encode(header)
        guard let metadataText = String(data: metadata, encoding: .utf8) else {
            throw wikiIssue("wiki.encoding", "/", "Os metadados da wiki não puderam ser codificados.")
        }
        let data = Data(("---\n" + metadataText + "\n---\n" + markdown).utf8)
        guard data.count <= 2 * 1_048_576 else {
            throw wikiIssue("wiki.maximum_size", "/", "A página da wiki excede 2 MiB.")
        }
        return data
    }

    private func decodeSummary(_ data: Data, patientID: String, source: String) throws -> PatientWikiSummary {
        guard data.count <= 2 * 1_048_576,
              !data.starts(with: [0xef, 0xbb, 0xbf]),
              let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: { $0.value == 0x0d }),
              !text.unicodeScalars.contains(where: { $0.value == 0 }),
              text.precomposedStringWithCanonicalMapping.utf8.elementsEqual(text.utf8),
              text.hasPrefix("---\n") else {
            throw wikiIssue("wiki.format", source, "A página deve ser Markdown UTF-8, NFC e LF com metadados JSON.")
        }
        let metadataStart = text.index(text.startIndex, offsetBy: 4)
        guard let separator = text.range(of: "\n---\n", range: metadataStart..<text.endIndex) else {
            throw wikiIssue("wiki.format", source, "O frontmatter JSON da página não foi encerrado.")
        }
        let metadataText = String(text[metadataStart..<separator.lowerBound])
        let header: SummaryHeader
        do {
            header = try JSONDecoder().decode(SummaryHeader.self, from: Data(metadataText.utf8))
        } catch {
            throw wikiIssue("wiki.metadata", source, "Os metadados JSON da página são inválidos.")
        }
        try validate(header, expectedPatientID: patientID)
        let markdown = String(text[separator.upperBound...])
        guard markdown.utf8.count <= 1_048_576 else {
            throw wikiIssue("wiki.maximum_size", source, "O resumo excede 1 MiB.")
        }
        return PatientWikiSummary(
            markdown: markdown,
            sourceFingerprint: header.sourceFingerprint,
            model: header.model,
            generatedAt: header.generatedAt,
            sources: header.sources,
            overview: header.overview,
            exclusions: header.exclusions,
            proposals: header.proposals ?? [],
            promptVersion: header.promptVersion,
            omittedFactCount: header.omittedFactCount ?? 0,
            evidenceFingerprint: header.evidenceFingerprint,
            citations: header.citations ?? [],
            pageEntries: header.pages,
            persistedData: data
        )
    }

    private func validate(_ header: SummaryHeader, expectedPatientID: String) throws {
        guard ["openpep/patient-wiki@1", "openpep/patient-wiki@2", "openpep/patient-wiki@3", "openpep/patient-wiki@4",
               Self.pagesSchema].contains(header.schema) else {
            throw wikiIssue("wiki.schema", "/schema", "O schema da wiki não é reconhecido.")
        }
        let structured = header.schema != "openpep/patient-wiki@1"
        let version3 = ["openpep/patient-wiki@3", "openpep/patient-wiki@4", Self.pagesSchema].contains(header.schema)
        let multiPage = header.schema == Self.pagesSchema
        if structured {
            guard let overview = header.overview, isSafeShortText(overview, maximum: 8_000),
                  let exclusions = header.exclusions, exclusions.isValid,
                  let proposals = header.proposals, proposals.count <= 100,
                  (0...100).contains(header.omittedFactCount ?? 0) else {
                throw wikiIssue("wiki.metadata", "/", "Resumo breve ou cobertura inválidos.")
            }
            for fact in proposals {
                try fact.validate()
                guard header.schema == "openpep/patient-wiki@4" || multiPage || !fact.requiresIPSSchema else {
                    throw OpenAITextIssue.invalidResponse
                }
                guard fact.patientID == expectedPatientID, header.sources.contains(fact.source) else {
                    throw wikiIssue("wiki.fact_source", "/proposals", "Proposta sem fonte correspondente.")
                }
            }
            guard Set(proposals.map(\.id)).count == proposals.count else {
                throw wikiIssue("wiki.fact_duplicate", "/proposals", "Proposta duplicada.")
            }
        } else if header.overview != nil || header.exclusions != nil || header.proposals != nil
                    || header.omittedFactCount != nil {
            throw wikiIssue("wiki.metadata", "/", "Metadados da versão 2 exigem schema próprio.")
        }
        if version3 {
            guard let promptVersion = header.promptVersion,
                  AIPromptCatalog.definition(id: promptVersion)?.purpose == .patientWiki else {
                throw wikiIssue("wiki.prompt_version", "/prompt_version", "A revisão do prompt da wiki não é reconhecida.")
            }
        } else if header.promptVersion != nil {
            throw wikiIssue("wiki.prompt_version", "/prompt_version", "A revisão do prompt exige schema próprio.")
        }
        guard header.patientID == expectedPatientID, OpenPEPIdentifier.isPatient(header.patientID) else {
            throw wikiIssue("wiki.patient_binding", "/patient_id", "A página pertence a outro paciente.")
        }
        if multiPage {
            guard let citations = header.citations, let pages = header.pages else {
                throw wikiIssue("wiki.pages", "/pages", "A wiki de páginas exige a lista de páginas e as citações do resumo.")
            }
            try validateCitations(citations, patientID: expectedPatientID, path: "/citations")
            for citation in citations {
                guard let index = Int(citation.label.dropFirst()), header.sources.indices.contains(index - 1),
                      header.sources[index - 1].id == citation.id, header.sources[index - 1].path == citation.path else {
                    throw wikiIssue("wiki.citation", "/citations", "Uma citação do resumo não corresponde às fontes enviadas.")
                }
            }
            try validatePageEntries(pages)
        } else if header.citations != nil || header.pages != nil {
            throw wikiIssue("wiki.pages", "/pages", "Páginas da wiki exigem schema próprio.")
        }
        guard header.evidenceFingerprint.map(isSHA256) ?? true,
              header.evidenceFingerprint == nil || structured else {
            throw wikiIssue("wiki.evidence_fingerprint", "/evidence_fingerprint", "O fingerprint das evidências não é SHA-256.")
        }
        guard isSHA256(header.sourceFingerprint) else {
            throw wikiIssue("wiki.source_fingerprint", "/source_fingerprint", "O fingerprint das fontes não é SHA-256.")
        }
        guard isSafeShortText(header.model, maximum: 200) else {
            throw wikiIssue("wiki.model", "/model", "O identificador do modelo é inválido.")
        }
        guard isUTCTimestamp(header.generatedAt) else {
            throw wikiIssue("wiki.generated_at", "/generated_at", "generated_at deve ser uma data UTC válida.")
        }
        guard header.sources.count <= 1_000 else {
            throw wikiIssue("wiki.sources", "/sources", "A página excede o limite de fontes.")
        }
        var ids = Set<String>()
        var paths = Set<String>()
        for (index, source) in header.sources.enumerated() {
            let registration = structured && source.id == expectedPatientID && source.path == "patient.yaml"
            guard registration || isWikiSourceID(source.id) else {
                throw wikiIssue("wiki.source_id", "/sources/\(index)/id", "O identificador da fonte não é permitido.")
            }
            guard registration || isSafeSourcePath(source.path) else {
                throw wikiIssue("wiki.source_path", "/sources/\(index)/path", "O caminho da fonte não é seguro ou aponta para rascunho.")
            }
            guard isSHA256(source.sha256) else {
                throw wikiIssue("wiki.source_hash", "/sources/\(index)/sha256", "O hash da fonte não é SHA-256.")
            }
            guard ids.insert(source.id).inserted, paths.insert(source.path).inserted else {
                throw wikiIssue("wiki.source_duplicate", "/sources/\(index)", "Uma fonte aparece mais de uma vez.")
            }
        }
    }

    private func normalizeMarkdown(_ value: String, maximumBytes: Int) throws -> String {
        var normalized = value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .precomposedStringWithCanonicalMapping
        guard !normalized.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw wikiIssue("wiki.markdown", "/", "O Markdown contém um caractere inválido.")
        }
        while normalized.hasSuffix("\n") { normalized.removeLast() }
        if !normalized.isEmpty { normalized.append("\n") }
        guard normalized.utf8.count <= maximumBytes else {
            throw wikiIssue("wiki.maximum_size", "/", "O Markdown excede o limite permitido.")
        }
        return normalized
    }

    private func decodeMarkdown(_ data: Data, maximumBytes: Int, source: String) throws -> String {
        guard data.count <= maximumBytes,
              !data.starts(with: [0xef, 0xbb, 0xbf]),
              let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: { $0.value == 0x0d || $0.value == 0 }),
              text.precomposedStringWithCanonicalMapping.utf8.elementsEqual(text.utf8) else {
            throw wikiIssue("wiki.markdown", source, "As correções devem usar Markdown UTF-8, NFC e LF.")
        }
        return text
    }

    private func isSafeShortText(_ value: String, maximum: Int) -> Bool {
        !value.isEmpty && value.count <= maximum
            && value == value.precomposedStringWithCanonicalMapping
            && value.unicodeScalars.allSatisfy { scalar in
                !CharacterSet.controlCharacters.contains(scalar)
            }
    }

    private func isSHA256(_ value: String) -> Bool {
        value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    func isWikiSourceID(_ value: String) -> Bool {
        OpenPEPIdentifier.isEncounter(value)
            || OpenPEPIdentifier.isAsset(value)
            || value.range(
                of: "^add_[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$",
                options: .regularExpression
            ) != nil
    }

    func isSafeSourcePath(_ value: String) -> Bool {
        guard value.count <= 1_000,
              value == value.precomposedStringWithCanonicalMapping,
              !value.hasPrefix("/"),
              value.unicodeScalars.allSatisfy({ scalar in
                  scalar.value != 0 && !CharacterSet.controlCharacters.contains(scalar)
              }) else {
            return false
        }
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty,
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return false
        }
        return value.hasPrefix("content/notes/final/")
            || value.hasPrefix("content/notes/addenda/")
            || value.hasPrefix("raw/")
    }

    private func isUTCTimestamp(_ value: String) -> Bool {
        guard value.range(
            of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$"#,
            options: .regularExpression
        ) != nil else {
            return false
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = value.contains(".")
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return formatter.date(from: value) != nil
    }

    private func pathExists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path)
            || (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private func requireDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw wikiIssue("filesystem.directory", url.path, "wiki deve ser um diretório sem link simbólico.")
        }
    }

    private func requireRegularFile(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw wikiIssue("filesystem.regular_file", url.path, "O arquivo da wiki deve ser regular e sem link simbólico.")
        }
    }
}

private func wikiIssueText(_ error: Error) -> String {
    if let issue = error as? VaultValidationIssue { return issue.message }
    return error.localizedDescription
}

private func wikiIssue(_ rule: String, _ path: String, _ message: String) -> VaultValidationIssue {
    VaultValidationIssue(rule: rule, path: path, message: message)
}
