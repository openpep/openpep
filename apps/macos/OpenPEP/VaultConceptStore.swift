// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

struct VaultConceptPage: Equatable, Sendable {
    /// Relative to wiki/conceitos/.
    let path: String
    let header: VaultConceptHeader
    let markdown: String
}

/// The concept pages as they are on disk, for the screen.
struct VaultConceptCatalog: Equatable, Sendable {
    let entries: [VaultConceptIndexEntry]
    let pages: [String: VaultConceptPage]

    /// The concepts whose backlinks name this patient, with the patient page each one points to.
    func concepts(of patientID: String) -> [VaultConceptLink] {
        entries.compactMap { entry in
            pages[entry.path]?.header.backlinks.first { $0.patientID == patientID }.map {
                VaultConceptLink(path: entry.path, title: entry.title, kind: entry.kind, page: $0.page)
            }
        }
    }
}

/// A concept as a patient's wiki shows it: the concept page and the patient page it points to.
struct VaultConceptLink: Equatable, Sendable {
    let path: String
    let title: String
    let kind: VaultConceptKind
    let page: String
}

/// One rebuild in wiki/log.md at the vault root, written by the app: counts, paths and hashes, no
/// clinical text.
struct VaultConceptLogEntry: Equatable, Sendable {
    static let header = """
        # Registro da wiki do prontuário

        Escrito pelo aplicativo a cada reconstrução das páginas de conceitos; a IA não edita este arquivo. \
        Contém contagens, caminhos e hashes, sem texto clínico.

        """

    let generatedAt: String
    let patientCount: Int
    let counts: [VaultConceptKind: Int]
    let written: [(path: String, sha256: String)]
    let removed: [String]

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.markdown == rhs.markdown }

    var markdown: String {
        var lines = ["", "## \(generatedAt)", "", "- Tipo: conceitos",
                     "- Wikis de pacientes lidas: \(patientCount)",
                     "- Conceitos: \(counts.values.reduce(0, +)) · "
                        + VaultConceptKind.allCases.map { "\($0.rawValue) \(counts[$0] ?? 0)" }.joined(separator: " · "),
                     "- Páginas escritas (\(written.count)):"]
        lines += written.map { "  - \($0.path) · sha256 \($0.sha256)" }
        if !removed.isEmpty {
            lines.append("- Páginas removidas (\(removed.count)):")
            lines += removed.map { "  - \($0)" }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Reads the patient wikis and publishes wiki/conceitos/ at the vault root in one swap of wiki/,
/// assembled under recovery/ like a patient wiki. Nothing here calls a model.
struct VaultConceptStore {
    static let folder = "conceitos"
    static let log = "log.md"

    enum Outcome: Equatable, Sendable {
        case unchanged
        case published(concepts: Int)
    }

    private let fileManager: FileManager
    private let wikiStore: PatientWikiStore

    init(fileManager: FileManager = .default, faultInjector: PatientWikiStore.FaultInjector? = nil) {
        self.fileManager = fileManager
        wikiStore = PatientWikiStore(fileManager: fileManager, faultInjector: faultInjector)
    }

    /// Patients with a multi-page wiki that reads cleanly; a wiki or review file that does not is left
    /// out rather than guessed.
    func patients(in vault: VaultSummary) -> [VaultConceptPatient] {
        vault.patients.sorted { $0.patientID < $1.patientID }.compactMap { patient in
            guard let snapshot = try? wikiStore.load(for: patient), let summary = snapshot.summary,
                  summary.pageEntries != nil, let pages = snapshot.pages,
                  let (reviews, _) = try? wikiStore.loadReviews(for: patient) else { return nil }
            return VaultConceptPatient(patientID: patient.patientID, name: patient.displayName,
                pages: Dictionary(pages.map { ($0.path, $0.title) }, uniquingKeysWith: { first, _ in first }),
                facts: VaultConceptBuilder.facts(of: summary, reviews: reviews))
        }
    }

    /// Rebuilds the concept pages from every patient wiki and publishes them when their bytes change.
    /// A vault without multi-page wikis and without concept pages is left untouched.
    @discardableResult
    func rebuild(vaultURL: URL, now: Date = Date()) throws -> Outcome {
        let reader = VaultReader(fileManager: fileManager)
        let vault = try reader.open(vaultURL)
        guard vault.writingAllowed else { return .unchanged }
        let patients = patients(in: vault)
        let built = VaultConceptBuilder.build(patients)
        let wikiURL = vaultURL.appending(path: "wiki", directoryHint: .isDirectory)
        let exists = fileManager.fileExists(atPath: wikiURL.path)
        let current = exists ? Self.concepts(in: try wikiStore.tree(at: wikiURL)) : [:]
        guard current != built else { return .unchanged }
        if !exists { try fileManager.createDirectory(at: wikiURL, withIntermediateDirectories: false) }
        let recovery = vaultURL.appending(path: "recovery", directoryHint: .isDirectory)
        if !fileManager.fileExists(atPath: recovery.path) {
            try fileManager.createDirectory(at: recovery, withIntermediateDirectories: false)
        }
        var outcome = Outcome.unchanged
        try wikiStore.coordinatedWrite(wikiURL) { wiki in
            let before = try wikiStore.tree(at: wiki)
            let previous = Self.concepts(in: before)
            guard previous != built else { return }
            var candidate = before.filter { !$0.key.hasPrefix(Self.folder + "/") }
            for (path, data) in built { candidate[Self.folder + "/" + path] = data }
            var counts: [VaultConceptKind: Int] = [:]
            for path in built.keys {
                guard let kind = VaultConceptKind(rawValue: String(path.split(separator: "/").first ?? "")),
                      path.contains("/") else { continue }
                counts[kind, default: 0] += 1
            }
            let entry = VaultConceptLogEntry(
                generatedAt: ISO8601DateFormatter().string(from: now), patientCount: patients.count, counts: counts,
                written: built.filter { previous[$0.key] != $0.value }.keys.sorted()
                    .map { (Self.folder + "/" + $0, PatientAIContext.digest(built[$0] ?? Data())) },
                removed: previous.keys.filter { built[$0] == nil }.sorted().map { Self.folder + "/" + $0 })
            let log = (before[Self.log] ?? Data(VaultConceptLogEntry.header.utf8)) + Data(entry.markdown.utf8)
            guard log.count <= PatientWikiStore.maximumLogBytes else {
                throw VaultValidationIssue(rule: "wiki.maximum_size", path: Self.log,
                                           message: "O registro da wiki do prontuário excede 8 MiB.")
            }
            candidate[Self.log] = log
            try wikiStore.swapIn(candidate, at: wiki, recovery: recovery, expected: before) {
                // A patient wiki published meanwhile makes this tree stale; the next rebuild catches it.
                let latest = try reader.open(vaultURL)
                guard latest.writingAllowed, VaultConceptBuilder.build(self.patients(in: latest)) == built else {
                    throw VaultValidationIssue(rule: "wiki.revision_conflict", path: Self.folder,
                                               message: "As wikis dos pacientes mudaram durante a reconstrução dos conceitos.")
                }
            }
            outcome = .published(concepts: counts.values.reduce(0, +))
        }
        return outcome
    }

    /// The concept pages on disk; nil when the vault has none.
    func load(vaultURL: URL) throws -> VaultConceptCatalog? {
        let folder = vaultURL.appending(path: "wiki/\(Self.folder)", directoryHint: .isDirectory)
        guard fileManager.fileExists(atPath: folder.path) else { return nil }
        let files = try wikiStore.tree(at: folder)
        guard let indexData = files[VaultConceptBuilder.index],
              let index = VaultConceptBuilder.decode(VaultConceptIndexHeader.self, from: indexData),
              index.header.schema == VaultConceptBuilder.indexSchema else {
            throw VaultValidationIssue(rule: "wiki.concepts_index", path: "wiki/\(Self.folder)/index.md",
                                       message: "O índice de conceitos não pôde ser lido.")
        }
        var pages: [String: VaultConceptPage] = [:]
        for entry in index.header.concepts {
            guard let data = files[entry.path],
                  let page = VaultConceptBuilder.decode(VaultConceptHeader.self, from: data),
                  page.header.schema == VaultConceptBuilder.pageSchema else { continue }
            pages[entry.path] = VaultConceptPage(path: entry.path, header: page.header, markdown: page.markdown)
        }
        return VaultConceptCatalog(entries: index.header.concepts.filter { pages[$0.path] != nil }, pages: pages)
    }

    private static func concepts(in tree: [String: Data]) -> [String: Data] {
        var result: [String: Data] = [:]
        for (path, data) in tree where path.hasPrefix(folder + "/") {
            result[String(path.dropFirst(folder.count + 1))] = data
        }
        return result
    }
}
