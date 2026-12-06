// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// One accepted fact as it appears in a built IPS document.
struct PatientIPSDocumentItem: Equatable, Sendable {
    let fact: PatientWikiFact
    let review: PatientWikiReview
    /// LOINC code of the section that holds the item.
    let section: String
    /// The resource fullUrl, or nil when the item lives only in the section narrative.
    let resource: String?
}

struct PatientIPSDocument: Sendable {
    let data: Data
    let items: [PatientIPSDocumentItem]
    let compositionIdentifier: String
}

/// The published IPS of a patient: `ips/versions/vNNNN.json`, one FHIR Bundle per version, and the
/// append-only `ips/validations.ndjson`. The app never overwrites or removes a version; changes made
/// outside the app are detected against the log, not repaired.
enum PatientIPSArtifact {
    static let directory = "ips"
    static let versionsDirectory = "ips/versions"
    static let validationsPath = "ips/validations.ndjson"
    static let recordSchema = "openpep/ips-validation@1"
    static let maximumVersions = 9_999
    static let maximumVersionBytes = 16 * 1_048_576
    static let maximumValidationsBytes = 64 * 1_048_576

    static func fileName(_ version: Int) -> String { String(format: "v%04d.json", version) }

    static func versionNumber(_ fileName: String) -> Int? {
        guard fileName.range(of: "^v[0-9]{4}\\.json$", options: .regularExpression) != nil,
              let number = Int(fileName.dropFirst().prefix(4)), number > 0 else { return nil }
        return number
    }

    /// Whether accepted facts differ from the latest publication: the same build, with the latest
    /// version's number, chain, author and time, must give back its exact bytes.
    static func hasUnpublishedChanges(_ publication: PatientIPSPublication, context: PatientWikiContext,
                                      reviews: PatientWikiReviews, summary: PatientWikiSummary? = nil) -> Bool {
        guard let rebuilt = try? PatientWikiExport.ipsDocument(context: context, reviews: reviews,
            author: publication.publishedBy, timestamp: publication.publishedAt, version: publication.version,
            previousCompositionIdentifier: publication.previousCompositionIdentifier, summary: summary) else { return true }
        return rebuilt.data != publication.data
    }
}

/// One line of `ips/validations.ndjson`: either an item validated in a version, or the
/// publication of that version. Keys are sorted and absent values are omitted.
struct PatientIPSValidationRecord: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case item, published }

    struct Evidence: Codable, Equatable, Sendable {
        let sourceID: String
        let path: String
        /// SHA-256 of the source file bytes on disk, not of the extracted text.
        let fileSHA256: String
        enum CodingKeys: String, CodingKey {
            case sourceID = "source_id", path, fileSHA256 = "file_sha256"
        }
    }

    struct Proposal: Codable, Equatable, Sendable {
        let model: String
        let promptVersion: String?
        enum CodingKeys: String, CodingKey { case model, promptVersion = "prompt_version" }
    }

    /// Terminology binding of the item: what the Bundle carries plus how it was chosen.
    struct Terminology: Codable, Equatable, Sendable {
        let system: String
        let version: String
        let code: String
        let display: String
        let mapping: String
        var probability: Double? = nil
    }

    var schema = PatientIPSArtifact.recordSchema
    let type: Kind
    let version: String
    var itemKey: String? = nil
    var section: String? = nil
    var resource: String? = nil
    var narrativeOnly: Bool? = nil
    var decision: String? = nil
    var validatedBy: String? = nil
    var validatedAt: String? = nil
    var evidence: Evidence? = nil
    var proposedBy: Proposal? = nil
    var terminology: Terminology? = nil
    var sha256: String? = nil
    var previousSHA256: String? = nil
    /// SHA-256 of every log byte before this line, so earlier item and publication lines cannot change unnoticed.
    var logSHA256: String? = nil
    var publishedAt: String? = nil
    var publishedBy: String? = nil
    var compositionIdentifier: String? = nil

    enum CodingKeys: String, CodingKey {
        case schema, type, version, section, resource, decision, evidence, terminology, sha256
        case itemKey = "item_key", narrativeOnly = "narrative_only", validatedBy = "validated_by"
        case validatedAt = "validated_at", proposedBy = "proposed_by", previousSHA256 = "previous_sha256"
        case logSHA256 = "log_sha256"
        case publishedAt = "published_at", publishedBy = "published_by"
        case compositionIdentifier = "composition_identifier"
    }

    func encodedLine() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0a)
        return data
    }

    func validate() throws {
        func sha(_ value: String?) -> Bool { value?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }
        func uuidURN(_ value: String?) -> Bool {
            value?.range(of: "^urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: .regularExpression) != nil
        }
        func text(_ value: String?, maximum: Int = 300) -> Bool {
            guard let value else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.count <= maximum
                && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        }
        func timestamp(_ value: String?) -> Bool {
            value.flatMap { $0.hasSuffix("Z") ? ISO8601DateFormatter().date(from: $0) : nil } != nil
        }
        guard schema == PatientIPSArtifact.recordSchema, PatientIPSArtifact.versionNumber(version) != nil else {
            throw ipsIssue("ips.validation_record", version, "Um registro de validação do IPS não é reconhecido.")
        }
        switch type {
        case .item:
            let sections = Set(PatientWikiExport.ipsSections.map(\.loinc))
            guard sha(itemKey), section.map(sections.contains) == true,
                  (uuidURN(resource) && narrativeOnly == nil) || (resource == nil && narrativeOnly == true),
                  decision == "accepted", text(validatedBy), timestamp(validatedAt),
                  let evidence, text(evidence.sourceID), sha(evidence.fileSHA256),
                  evidence.path.range(of: "^[^/]", options: .regularExpression) != nil,
                  !evidence.path.split(separator: "/").contains(".."), text(evidence.path, maximum: 1_024),
                  proposedBy.map({ text($0.model) && ($0.promptVersion == nil || text($0.promptVersion)) }) ?? true,
                  terminology.map({ text($0.system, maximum: 1_024) && text($0.version, maximum: 1_024) && text($0.code)
                      && text($0.display, maximum: 1_024) && text($0.mapping)
                      && ($0.probability.map { $0.isFinite && (0...1).contains($0) } ?? true) }) ?? true,
                  sha256 == nil, previousSHA256 == nil, logSHA256 == nil, publishedAt == nil, publishedBy == nil,
                  compositionIdentifier == nil else {
                throw ipsIssue("ips.validation_record", version, "Um item validado do IPS tem campos inválidos.")
            }
        case .published:
            guard sha(sha256), previousSHA256 == nil || sha(previousSHA256), sha(logSHA256), timestamp(publishedAt),
                  text(publishedBy), uuidURN(compositionIdentifier),
                  itemKey == nil, section == nil, resource == nil, narrativeOnly == nil, decision == nil,
                  validatedBy == nil, validatedAt == nil, evidence == nil, proposedBy == nil, terminology == nil else {
                throw ipsIssue("ips.validation_record", version, "Um registro de publicação do IPS tem campos inválidos.")
            }
        }
    }
}

struct PatientIPSPublication: Equatable, Sendable {
    let version: Int
    let url: URL
    let data: Data
    let sha256: String
    let publishedAt: String
    let publishedBy: String
    let compositionIdentifier: String
    let previousCompositionIdentifier: String?
    /// Item records of this version, in log order.
    let items: [PatientIPSValidationRecord]
}

enum PatientIPSArtifactStatus: Equatable, Sendable {
    case none
    case published(PatientIPSPublication)
    /// A version or the log changed outside the app. Only the IPS is affected.
    case altered(String)

    var publication: PatientIPSPublication? {
        if case let .published(publication) = self { return publication }
        return nil
    }
}

/// Verifies the version chain against `validations.ndjson`: each logged version exists with its
/// SHA-256, chains to the previous one, and no unlogged file exists. Never throws.
struct PatientIPSInspector {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func status(patientURL: URL) -> PatientIPSArtifactStatus {
        do {
            return try inspect(patientURL: patientURL).last.map(PatientIPSArtifactStatus.published) ?? .none
        } catch let issue as VaultValidationIssue {
            return .altered(issue.message)
        } catch {
            return .altered("O IPS publicado não pôde ser verificado.")
        }
    }

    /// Every verified version, oldest first; empty when there is none or the IPS is altered.
    func publications(patientURL: URL) -> [PatientIPSPublication] {
        (try? inspect(patientURL: patientURL)) ?? []
    }

    private func inspect(patientURL: URL) throws -> [PatientIPSPublication] {
        let ipsURL = patientURL.appending(path: PatientIPSArtifact.directory, directoryHint: .isDirectory)
        guard fileManager.entryExists(ipsURL) else { return [] }
        try requireDirectory(ipsURL)
        let names = Set(try managedDirectoryEntries(in: ipsURL, fileManager: fileManager).map(\.lastPathComponent))
        guard names.isSubset(of: ["versions", "validations.ndjson"]) else {
            throw ipsIssue("ips.unexpected_entry", PatientIPSArtifact.directory, "A pasta do IPS contém um arquivo desconhecido.")
        }
        let versionsURL = patientURL.appending(path: PatientIPSArtifact.versionsDirectory, directoryHint: .isDirectory)
        var files = Set<String>()
        if names.contains("versions") {
            try requireDirectory(versionsURL)
            for url in try managedDirectoryEntries(in: versionsURL, fileManager: fileManager) {
                guard PatientIPSArtifact.versionNumber(url.lastPathComponent) != nil else {
                    throw ipsIssue("ips.unexpected_entry", url.lastPathComponent, "A pasta de versões do IPS contém um arquivo desconhecido.")
                }
                try requireRegularFile(url)
                files.insert(url.lastPathComponent)
            }
        }
        var records: [(record: PatientIPSValidationRecord, precedingDigest: String)] = []
        if names.contains("validations.ndjson") {
            let url = patientURL.appending(path: PatientIPSArtifact.validationsPath)
            try requireRegularFile(url)
            let data = try readLimited(url, maximum: PatientIPSArtifact.maximumValidationsBytes)
            guard data.isEmpty || data.last == 0x0a else {
                throw ipsIssue("ips.validations_truncated", PatientIPSArtifact.validationsPath, "A última linha das validações do IPS está incompleta.")
            }
            var offset = 0
            for line in data.split(separator: 0x0a, omittingEmptySubsequences: false).dropLast() {
                guard let record = try? JSONDecoder().decode(PatientIPSValidationRecord.self, from: Data(line)),
                      try record.encodedLine() == Data(line) + [0x0a] else {
                    throw ipsIssue("ips.validation_record", PatientIPSArtifact.validationsPath, "Uma linha das validações do IPS foi alterada.")
                }
                try record.validate()
                records.append((record, PatientAIContext.digest(data.prefix(offset))))
                offset += line.count + 1
            }
        }

        var publications: [PatientIPSPublication] = []
        var pending: [PatientIPSValidationRecord] = []
        for (record, precedingDigest) in records {
            let expected = PatientIPSArtifact.fileName(publications.count + 1)
            guard record.version == expected else {
                throw ipsIssue("ips.chain", record.version, "As validações do IPS não seguem a sequência de versões.")
            }
            guard record.type == .published else {
                guard !pending.contains(where: { $0.itemKey == record.itemKey }) else {
                    throw ipsIssue("ips.chain", record.version, "Um item aparece duas vezes na mesma versão do IPS.")
                }
                pending.append(record)
                continue
            }
            let previous = publications.last
            guard record.previousSHA256 == previous?.sha256, record.logSHA256 == precedingDigest else {
                throw ipsIssue("ips.chain", record.version, "A versão do IPS não aponta para a versão anterior registrada.")
            }
            let url = versionsURL.appending(path: record.version, directoryHint: .notDirectory)
            guard files.contains(record.version) else {
                throw ipsIssue("ips.missing_version", record.version, "Uma versão publicada do IPS está ausente.")
            }
            let data = try readLimited(url, maximum: PatientIPSArtifact.maximumVersionBytes)
            guard PatientAIContext.digest(data) == record.sha256 else {
                throw ipsIssue("ips.hash_mismatch", record.version, "Uma versão publicada do IPS foi alterada fora do aplicativo.")
            }
            let bundle = try BundleHeader(data)
            guard bundle.compositionIdentifier == record.compositionIdentifier,
                  bundle.timestamp == record.publishedAt, bundle.practitioners.contains(record.publishedBy ?? ""),
                  bundle.replaces == previous?.compositionIdentifier,
                  pending.allSatisfy({ $0.resource.map(bundle.fullUrls.contains) ?? true }) else {
                throw ipsIssue("ips.binding", record.version, "A versão do IPS diverge do registro de publicação.")
            }
            publications.append(PatientIPSPublication(version: publications.count + 1, url: url, data: data,
                sha256: record.sha256!, publishedAt: record.publishedAt!, publishedBy: record.publishedBy!,
                compositionIdentifier: bundle.compositionIdentifier,
                previousCompositionIdentifier: bundle.replaces, items: pending))
            pending = []
        }
        guard pending.isEmpty else {
            throw ipsIssue("ips.chain", PatientIPSArtifact.validationsPath, "Há itens validados sem a publicação da versão.")
        }
        guard files == Set(publications.map { $0.url.lastPathComponent }) else {
            throw ipsIssue("ips.unrecorded_version", PatientIPSArtifact.versionsDirectory, "Há uma versão do IPS sem registro de publicação.")
        }
        return publications
    }

    private struct BundleHeader {
        let compositionIdentifier: String
        let replaces: String?
        let timestamp: String
        let fullUrls: Set<String>
        let practitioners: Set<String>

        init(_ data: Data) throws {
            guard let bundle = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  bundle["resourceType"] as? String == "Bundle", bundle["type"] as? String == "document",
                  let timestamp = bundle["timestamp"] as? String,
                  let entries = bundle["entry"] as? [[String: Any]],
                  let composition = entries.first?["resource"] as? [String: Any],
                  composition["resourceType"] as? String == "Composition",
                  let identifier = (composition["identifier"] as? [String: Any])?["value"] as? String else {
                throw ipsIssue("ips.bundle", "Bundle", "Uma versão do IPS não é um documento FHIR reconhecido.")
            }
            let relations = composition["relatesTo"] as? [[String: Any]] ?? []
            guard relations.count <= 1, relations.allSatisfy({ $0["code"] as? String == "replaces" }) else {
                throw ipsIssue("ips.bundle", "Composition.relatesTo", "A versão do IPS tem uma relação não reconhecida.")
            }
            compositionIdentifier = identifier
            replaces = (relations.first?["targetIdentifier"] as? [String: Any])?["value"] as? String
            self.timestamp = timestamp
            fullUrls = Set(entries.compactMap { $0["fullUrl"] as? String })
            practitioners = Set(entries.compactMap { $0["resource"] as? [String: Any] }
                .filter { $0["resourceType"] as? String == "Practitioner" }
                .compactMap { (($0["name"] as? [[String: Any]])?.first?["text"]) as? String })
        }
    }

    private func readLimited(_ url: URL, maximum: Int) throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maximum else {
            throw ipsIssue("ips.size", url.lastPathComponent, "Um arquivo do IPS excede o limite de tamanho.")
        }
        return try Data(contentsOf: url)
    }

    private func requireDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw ipsIssue("filesystem.directory", url.lastPathComponent, "Era esperado um diretório sem link simbólico no IPS.")
        }
    }

    private func requireRegularFile(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw ipsIssue("filesystem.regular_file", url.lastPathComponent, "Era esperado um arquivo regular sem link simbólico no IPS.")
        }
    }
}

enum PatientIPSPublicationStep: Equatable, Sendable {
    case temporaryVersionWritten, versionPublished, validationsAppended
}

/// Publishes the accepted facts as the next immutable version. The caller authenticated the
/// device owner; publication is the professional's validation of the document.
struct PatientIPSPublisher {
    typealias FaultInjector = (PatientIPSPublicationStep) throws -> Void

    private let fileManager: FileManager
    private let faultInjector: FaultInjector?

    init(fileManager: FileManager = .default, faultInjector: FaultInjector? = nil) {
        self.fileManager = fileManager
        self.faultInjector = faultInjector
    }

    /// `summary` attributes an item to the model and prompt only when the summary proposed exactly
    /// the reviewed fact. `validate` runs inside the coordinated write, before anything is written.
    func publish(context: PatientWikiContext, reviews: PatientWikiReviews, summary: PatientWikiSummary?,
                 author: String, publishedAt: Date, validate: () throws -> Void = {}) throws -> PatientIPSPublication {
        let patient = context.patient
        guard context.writingAllowed, !patient.isArchived, reviews.patientID == patient.patientID,
              OpenPEPIdentifier.isPatient(patient.patientID) else { throw PatientAIIssue.changed }
        var result: Result<PatientIPSPublication, Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: patient.url, options: .forMerging, error: &coordinationError) { _ in
            do {
                try validate()
                result = .success(try publishUncoordinated(context: context, reviews: reviews, summary: summary,
                                                           author: author, publishedAt: publishedAt))
            } catch { result = .failure(error) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else {
            throw ipsIssue("filesystem.coordination", patient.url.path, "A escrita coordenada não foi concluída.")
        }
        let publication = try result.get()
        PatientClinicalChange.post(for: patient, kind: .reviews)
        return publication
    }

    private func publishUncoordinated(context: PatientWikiContext, reviews: PatientWikiReviews,
                                      summary: PatientWikiSummary?, author: String,
                                      publishedAt: Date) throws -> PatientIPSPublication {
        let patientURL = context.patient.url
        let inspector = PatientIPSInspector(fileManager: fileManager)
        let previous: PatientIPSPublication?
        switch inspector.status(patientURL: patientURL) {
        case .none: previous = nil
        case let .published(publication): previous = publication
        case let .altered(message):
            throw ipsIssue("ips.altered", PatientIPSArtifact.directory, "O IPS publicado tem alteração detectada e não recebe nova versão. " + message)
        }
        let version = (previous?.version ?? 0) + 1
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let timestamp = formatter.string(from: publishedAt)
        let document = try PatientWikiExport.ipsDocument(context: context, reviews: reviews, author: author,
            timestamp: timestamp, version: version, previousCompositionIdentifier: previous?.compositionIdentifier,
            summary: summary)
        let fileName = PatientIPSArtifact.fileName(version)

        var lines = Data()
        for item in document.items {
            let fact = item.fact
            let proposal = summary.flatMap { summary in
                summary.proposals.contains(fact)
                    ? PatientIPSValidationRecord.Proposal(model: summary.model, promptVersion: summary.promptVersion) : nil
            }
            let record = PatientIPSValidationRecord(type: .item, version: fileName, itemKey: fact.id,
                section: item.section, resource: item.resource, narrativeOnly: item.resource == nil ? true : nil,
                decision: "accepted", validatedBy: item.review.reviewer, validatedAt: item.review.reviewedAt,
                evidence: .init(sourceID: fact.source.id, path: fact.source.path,
                                fileSHA256: try evidenceDigest(fact.source.path, patientURL: patientURL)),
                proposedBy: proposal,
                terminology: fact.terminology.map { .init(system: $0.system, version: $0.version, code: $0.code,
                    display: $0.display, mapping: $0.mapping, probability: $0.probability) })
            try record.validate()
            lines += try record.encodedLine()
        }
        let validationsURL = patientURL.appending(path: PatientIPSArtifact.validationsPath)
        let existingLog = fileManager.entryExists(validationsURL) ? try Data(contentsOf: validationsURL) : Data()
        let published = PatientIPSValidationRecord(type: .published, version: fileName,
            sha256: PatientAIContext.digest(document.data), previousSHA256: previous?.sha256,
            logSHA256: PatientAIContext.digest(existingLog + lines), publishedAt: timestamp, publishedBy: author, compositionIdentifier: document.compositionIdentifier)
        try published.validate()
        lines += try published.encodedLine()

        let ipsURL = patientURL.appending(path: PatientIPSArtifact.directory, directoryHint: .isDirectory)
        let versionsURL = patientURL.appending(path: PatientIPSArtifact.versionsDirectory, directoryHint: .isDirectory)
        let destination = versionsURL.appending(path: fileName, directoryHint: .notDirectory)
        var createdDirectories: [URL] = []
        for directory in [ipsURL, versionsURL] {
            if !fileManager.entryExists(directory) {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
                createdDirectories.append(directory)
            }
            try requireDirectory(directory)
        }
        guard !fileManager.entryExists(destination) else {
            throw ipsIssue("ips.destination_exists", fileName, "A versão do IPS já existe e não será substituída.")
        }
        let temporary = versionsURL.appending(path: ".openpep-ips-\(UUID().uuidString.lowercased())")
        var moved = false, appended = false, createdValidations = false
        defer {
            if fileManager.fileExists(atPath: temporary.path) { try? fileManager.removeItem(at: temporary) }
            if moved, !appended { try? fileManager.removeItem(at: destination) }
            if createdValidations, !appended { try? fileManager.removeItem(at: validationsURL) }
            if !appended {
                for created in createdDirectories.reversed()
                    where (try? fileManager.contentsOfDirectory(atPath: created.path).isEmpty) == true {
                    try? fileManager.removeItem(at: created)
                }
            }
        }
        try document.data.write(to: temporary, options: [.withoutOverwriting])
        guard try Data(contentsOf: temporary) == document.data else {
            throw ipsIssue("ips.write", fileName, "A versão do IPS não foi gravada integralmente.")
        }
        try faultInjector?(.temporaryVersionWritten)
        // moveItem refuses an existing destination, so a concurrent version is never replaced.
        try fileManager.moveItem(at: temporary, to: destination)
        moved = true
        try faultInjector?(.versionPublished)
        if !fileManager.entryExists(validationsURL) {
            guard fileManager.createFile(atPath: validationsURL.path, contents: nil) else {
                throw ipsIssue("ips.validations_create", PatientIPSArtifact.validationsPath, "As validações do IPS não puderam ser criadas.")
            }
            createdValidations = true
        }
        try requireRegularFile(validationsURL)
        // The log hash above covers exactly these bytes; a concurrent append would break it.
        guard try Data(contentsOf: validationsURL) == existingLog else {
            throw ipsIssue("ips.validations_changed", PatientIPSArtifact.validationsPath, "As validações do IPS mudaram durante a publicação.")
        }
        try appendAuditLine(lines, to: validationsURL)
        appended = true
        try faultInjector?(.validationsAppended)

        guard let reopened = inspector.status(patientURL: patientURL).publication,
              reopened.version == version, reopened.data == document.data else {
            throw ipsIssue("ips.reopen", fileName, "A versão do IPS não pôde ser verificada após a publicação.")
        }
        return reopened
    }

    private func evidenceDigest(_ path: String, patientURL: URL) throws -> String {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
            throw ipsIssue("ips.evidence", path, "O caminho da evidência não é seguro.")
        }
        let url = patientURL.appending(path: path)
        guard fileManager.entryExists(url) else {
            throw ipsIssue("ips.evidence", path, "O arquivo de origem de um item aceito não está disponível.")
        }
        try requireRegularFile(url)
        return PatientAIContext.digest(try Data(contentsOf: url, options: [.mappedIfSafe]))
    }

    private func requireDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw ipsIssue("filesystem.directory", url.lastPathComponent, "Era esperado um diretório sem link simbólico.")
        }
    }

    private func requireRegularFile(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw ipsIssue("filesystem.regular_file", url.lastPathComponent, "Era esperado um arquivo regular sem link simbólico.")
        }
    }
}

/// The two IPS actions of the app, run against freshly loaded files. The caller authenticated
/// the device owner before `publish`.
enum PatientIPSActions {
    static func publish(historyContext: PatientHistoryContext, author: String,
                        at date: Date = Date()) throws -> PatientIPSPublication {
        let granted = historyContext.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { historyContext.authorizationURL.stopAccessingSecurityScopedResource() } }
        let store = PatientWikiStore()
        func load() throws -> (PatientWikiContext, PatientWikiSnapshot) {
            let vault = try VaultReader().open(historyContext.vaultURL)
            guard let patient = vault.patients.first(where: { $0.patientID == historyContext.patientID }) else {
                throw PatientAIIssue.patientUnavailable
            }
            let saved = try store.load(for: patient)
            let context = try PatientWikiContext.load(context: historyContext, corrections: saved.corrections?.markdown ?? "")
            return (context, saved)
        }
        let (context, saved) = try load()
        let (reviews, bytes) = try store.loadReviews(for: context.patient)
        // A version identical to the latest one would be an undeletable duplicate.
        if let latest = context.patient.ips.publication,
           !PatientIPSArtifact.hasUnpublishedChanges(latest, context: context, reviews: reviews, summary: saved.summary) {
            throw ipsIssue("ips.no_changes", context.patient.patientID,
                           "Não há mudanças aceitas desde a versão \(latest.version) do IPS.")
        }
        return try PatientIPSPublisher().publish(context: context, reviews: reviews, summary: saved.summary,
                                                 author: author, publishedAt: date) {
            let (latest, _) = try load()
            guard latest.fingerprint == context.fingerprint,
                  try store.loadReviews(for: latest.patient).1 == bytes else { throw PatientAIIssue.changed }
        }
    }

    /// Approves what the IPS shows now and publishes it as the next version, or returns the latest
    /// version when nothing changed. This is the only approval the IPS asks for, right before export;
    /// the caller authenticated the device owner.
    static func approveCurrent(historyContext: PatientHistoryContext, author: String,
                               at date: Date = Date()) throws -> PatientIPSPublication {
        let granted = historyContext.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { historyContext.authorizationURL.stopAccessingSecurityScopedResource() } }
        let store = PatientWikiStore()
        let vault = try VaultReader().open(historyContext.vaultURL)
        guard let patient = vault.patients.first(where: { $0.patientID == historyContext.patientID }) else {
            throw PatientAIIssue.patientUnavailable
        }
        let saved = try store.load(for: patient)
        guard let summary = saved.summary else {
            throw ipsIssue("ips.no_summary", patient.patientID, "O resumo do paciente ainda não foi gerado.")
        }
        let context = try PatientWikiContext.load(context: historyContext, corrections: saved.corrections?.markdown ?? "")
        let (reviews, bytes) = try store.loadReviews(for: context.patient)
        let current = reviews.exportable(for: summary, in: context)
        // Refuse divergent items before writing any acceptance, so a failed export leaves no trace.
        guard PatientWikiFact.conflictingIDs(in: current).isEmpty else {
            throw VaultValidationIssue(rule: "wiki.unresolved_conflict", path: "wiki/review.json",
                message: "Há dados divergentes para o mesmo assunto. Retire uma das versões na revisão do IPS antes de exportar.")
        }
        let selected = Set(current.filter { reviews.decision(for: $0) != .accepted }.map(\.id))
        let approved = selected.isEmpty ? reviews : try PatientWikiApproval.approve(summary: summary, context: context,
            historyContext: historyContext, reviews: reviews, expectedReviews: bytes, proposals: [],
            selectedIDs: selected, reviewer: author).reviews
        if let latest = context.patient.ips.publication,
           !PatientIPSArtifact.hasUnpublishedChanges(latest, context: context, reviews: approved, summary: summary) {
            return latest
        }
        return try publish(historyContext: historyContext, author: author, at: date)
    }

    /// Copies the latest stored version as is; nothing is rebuilt.
    static func exportLatest(historyContext: PatientHistoryContext, to parent: URL) throws -> URL {
        let granted = historyContext.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { historyContext.authorizationURL.stopAccessingSecurityScopedResource() } }
        let vault = try VaultReader().open(historyContext.vaultURL)
        guard let patient = vault.patients.first(where: { $0.patientID == historyContext.patientID }) else {
            throw PatientAIIssue.patientUnavailable
        }
        switch patient.ips {
        case let .published(latest): return try export(latest, patient: patient, vaultURL: historyContext.vaultURL, to: parent)
        case .none: throw ipsIssue("ips.not_published", patient.patientID, "Ainda não há IPS publicado para exportar.")
        case .altered: throw ipsIssue("ips.altered", patient.patientID, "O IPS publicado possui alteração detectada e não pode ser exportado.")
        }
    }

    /// Copies one stored version as is, after checking it still matches the log.
    static func export(_ publication: PatientIPSPublication, patient: PatientSummary, vaultURL: URL,
                       to parent: URL) throws -> URL {
        let vaultPath = vaultURL.resolvingSymlinksInPath().standardizedFileURL.path
        let parentPath = parent.resolvingSymlinksInPath().standardizedFileURL.path
        guard parentPath != vaultPath, !parentPath.hasPrefix(vaultPath + "/") else {
            throw ipsIssue("ips.export_destination", parent.path, "Escolha uma pasta fora do cofre clínico para exportar.")
        }
        let readme = """
            IPS versão \(publication.version), publicado em \(publication.publishedAt) por \(publication.publishedBy).
            Documento FHIR R4 (Bundle do tipo document) montado segundo o IPS 2.0.1, copiado sem alteração do prontuário.
            A conformidade com os perfis HL7 não foi verificada por validador oficial.
            Dados ausentes não são negativos clínicos. Textos sem códigos permanecem textuais.
            Não constitui integração validada com RNDS ou outro receptor.
            Assinatura digital ICP-Brasil não está disponível nesta versão.

            """
        let destination = parent.appending(path: "OpenPEP-IPS-v\(publication.version)-" + UUID().uuidString.lowercased())
        try PatientWikiExport.write(["ips.json": publication.data, "LEIA-ME.txt": Data(readme.utf8)], to: destination) {
            guard let current = try? Data(contentsOf: publication.url), current == publication.data,
                  case .published = PatientIPSInspector().status(patientURL: patient.url) else {
                throw PatientAIIssue.changed
            }
        }
        return destination
    }
}

private extension FileManager {
    /// True for any entry, including a dangling symbolic link.
    func entryExists(_ url: URL) -> Bool {
        (try? attributesOfItem(atPath: url.path)) != nil
    }
}

private func ipsIssue(_ rule: String, _ path: String, _ message: String) -> VaultValidationIssue {
    VaultValidationIssue(rule: rule, path: path, message: message)
}
