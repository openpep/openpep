// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Observation
import OpenPEPAssinador
import OpenPEPDocumentos

/// What a review signed or kept, offered again when it reopens over the same content.
struct ReviewedFile {
    var document: PreparedClinicalDocument
    var term: PreparedClinicalDocument?
    var signed: Bool
    var number: String?
}

/// The prescriptions and the other documents of a consultation, reviewed together.
/// Numbers are set apart in the record's registry, which also holds the signed bytes until the archive takes them.
@MainActor @Observable final class ConsultationReviewModel: Identifiable {
    struct Signing: Identifiable {
        let id: String
        let document: PreparedClinicalDocument
        let term: PreparedClinicalDocument?
        let number: String?
        let environment: SNCREnvironment
    }
    private struct Rendered { let document: PreparedClinicalDocument, term: PreparedClinicalDocument? }

    let texts: [ConsultationDocumentPreview]
    private(set) var prescriptions: [CockpitPrescription]
    private(set) var results: [String: ReviewedFile]
    private(set) var registry: SNCRRegistryStore?
    private(set) var ledger: SNCRRegistry?
    private(set) var registryIssue: String?
    /// The list started an emission: its items are finished as they are.
    private(set) var locked: Bool
    let patient: PatientSummary?
    private let encounterID: String?
    private let authorizationURL: URL?
    private let allowsEditing: Bool
    private let onApprove: ([ConsultationDocumentPreview]) async throws -> [URL]
    private let onArchive: ((PreparedClinicalDocument) throws -> URL)?
    private let onLock: () -> Void
    private let onResult: (String, ReviewedFile) -> Void
    @ObservationIgnored private let renderer = CockpitPDFRenderer()
    /// The page that was read is the one kept or signed, so each is typeset once.
    @ObservationIgnored private var rendered: [String: Rendered] = [:]
    /// The signed copy being archived, with the same identity in every attempt.
    @ObservationIgnored private var attempts: [String: PreparedClinicalDocument] = [:]
    @ObservationIgnored private var certificates: [String: Data] = [:]
    private var changed: Set<UUID> = []

    init(texts: [ConsultationDocumentPreview], prescriptions: [CockpitPrescription] = [], locked: Bool = false, patient: PatientSummary? = nil,
         encounterID: String? = nil, authorizationURL: URL? = nil, allowsEditing: Bool = true, results: [String: ReviewedFile] = [:],
         onApprove: @escaping ([ConsultationDocumentPreview]) async throws -> [URL], onArchive: ((PreparedClinicalDocument) throws -> URL)? = nil,
         onLock: @escaping () -> Void = {}, onResult: @escaping (String, ReviewedFile) -> Void = { _, _ in }) {
        self.texts = texts; self.prescriptions = prescriptions; self.locked = locked; self.patient = patient
        self.encounterID = encounterID; self.authorizationURL = authorizationURL; self.allowsEditing = allowsEditing; self.results = results
        self.onApprove = onApprove; self.onArchive = onArchive; self.onLock = onLock; self.onResult = onResult
        if !prescriptions.isEmpty { openRegistry() }
    }

    // MARK: Registry

    private var environment: SNCREnvironment { registry?.environment ?? .current }
    private func scoped<T>(_ work: () throws -> T) rethrows -> T {
        let granted = authorizationURL?.startAccessingSecurityScopedResource() ?? false
        defer { if granted { authorizationURL?.stopAccessingSecurityScopedResource() } }
        return try work()
    }
    private func openRegistry() {
        registry = nil; ledger = nil; registryIssue = nil
        guard let patient else { return }
        do {
            try scoped {
                let root = patient.url.deletingLastPathComponent().deletingLastPathComponent()
                let vault = try VaultReader().open(root)
                guard vault.writingAllowed else { throw CockpitError.invalidRegistry }
                let store = SNCRRegistryStore(vaultURL: root, vaultID: vault.manifest.vaultID)
                ledger = try store.read(); registry = store
            }
            // A number already set apart belongs to the content it was reserved for.
            for (index, draft) in prescriptions.enumerated() {
                guard let kept = number(of: draft), kept.state == "reserved", let earlier = kept.draft else { continue }
                if kept.contentHash != draft.hash { prescriptions[index] = earlier; changed.insert(draft.id) }
            }
            if prescriptions.contains(where: { number(of: $0) != nil }) { lock() }
        } catch { registryIssue = error.localizedDescription }
    }
    /// After "Meus números": new numbers, or another environment when nothing here has a number.
    func numbersClosed() {
        if registry?.environment != .current, !holdsNumber { rendered = [:]; openRegistry() } else { refresh() }
    }
    var holdsNumber: Bool { prescriptions.contains { number(of: $0) != nil } }
    private func refresh() {
        do { if let registry { ledger = try scoped { try registry.read() } } } catch { registryIssue = error.localizedDescription }
    }
    private func update<T>(_ work: (inout SNCRRegistry) throws -> T) throws -> T {
        guard let registry else { throw CockpitError.message(registryIssue ?? "O registro de números não está disponível.") }
        defer { refresh() }
        return try scoped { try registry.update(work) }
    }
    private func number(of draft: CockpitPrescription) -> SNCRRegistry.Number? { ledger?.numbers.first { $0.documentID == draft.id } }
    private func lock() { if !locked { locked = true; onLock() } }

    // MARK: What the screen shows

    private func key(_ draft: CockpitPrescription) -> String { "receita/" + environment.rawValue + "/" + draft.hash }
    private func draft(_ id: String) -> CockpitPrescription? { prescriptions.first { $0.id.uuidString == id } }
    private func text(_ id: String) -> ConsultationDocumentPreview? { texts.first { $0.section.rawValue == id } }
    private func result(_ id: String) -> ReviewedFile? { draft(id).map { results[key($0)] } ?? text(id).flatMap { results[$0.fingerprint] } }
    func section(_ id: String) -> ConsultationTextSection? { draft(id) == nil ? text(id)?.section : .prescription }
    /// The signed file of a number used in an earlier session.
    private func archived(_ number: SNCRRegistry.Number) -> RawAssetSummary? {
        guard number.state == "used", let hash = number.pdfHash else { return nil }
        return patient?.rawAssets.first { $0.sha256 == hash }
    }

    var documents: [ReviewDocument] { prescriptions.map(item) + texts.map(item) }
    private static func state(_ file: ReviewedFile) -> ReviewDocument.State { file.signed ? .signed(number: file.number) : .kept }
    private func item(_ text: ConsultationDocumentPreview) -> ReviewDocument {
        let first = text.sourceText.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        var item = ReviewDocument(id: text.section.rawValue, title: text.title, summary: String((first ?? "").prefix(80)),
            state: results[text.fingerprint].map(Self.state) ?? .open)
        item.canKeep = true; item.canEdit = allowsEditing
        return item
    }
    private func item(_ draft: CockpitPrescription) -> ReviewDocument {
        let number = number(of: draft)
        var item = ReviewDocument(id: draft.id.uuidString, title: CockpitPrescription.names[draft.tipo] ?? draft.tipo,
            summary: draft.medications.map(\.printedName).filter { !$0.isEmpty }.joined(separator: ", "), isNumbered: draft.tipo != "SIMPLE")
        item.version = environment.rawValue
        item.canEdit = allowsEditing && !locked
        item.canKeep = !item.isNumbered
        item.showsNumbers = registry != nil
        if let file = results[key(draft)] { item.state = Self.state(file) }
        else if number?.pendingDocuments != nil { item.state = .unsaved }
        else if let number, number.state == "used" {
            item.state = .signed(number: number.id)
            item.hasFile = archived(number) != nil
            if !item.hasFile { item.warning = "Esta é uma prévia, sem a assinatura. O PDF assinado não foi encontrado nos documentos do paciente." }
        }
        if item.isNumbered, item.state == .open {
            let count = ledger?.numbers.filter { $0.state == "available" && $0.type == draft.tipo && $0.prescriber == draft.prescriber.key }.count ?? 0
            item.note = registryIssue != nil ? "Números indisponíveis" : number != nil ? "Número já reservado" : count == 0 ? "Sem números deste tipo"
                : count == 1 ? "1 número disponível" : "\(count) números disponíveis"
            item.noteIsProblem = registryIssue != nil || number == nil && count == 0
            item.warning = registryIssue
        }
        if changed.contains(draft.id) { item.warning = "Este documento já tem número reservado com o conteúdo mostrado aqui, diferente do que está na lista. Vale o que está aqui." }
        return item
    }

    func page(_ id: String) async throws -> ReviewPage {
        if let file = result(id) { return ReviewPage(pdf: file.document.data, term: file.term?.data) }
        if let text = text(id) { return ReviewPage(pdf: text.data) }
        guard let draft = draft(id) else { throw ConsultationFieldsError.ambiguous }
        let number = number(of: draft)
        if let saved = number?.pendingDocuments, let pdf = saved.first { return ReviewPage(pdf: pdf.data, term: saved.dropFirst().first?.data) }
        if let number, let asset = archived(number) { return ReviewPage(pdf: try scoped { try PatientHistoryReader.verifiedData(asset) }) }
        let result = try await render(draft, number: number?.id)
        return ReviewPage(pdf: result.document.data, term: result.term?.data)
    }
    private func render(_ draft: CockpitPrescription, number: String?) async throws -> Rendered {
        let environment = environment, cache = key(draft) + "/" + (number ?? "")
        if let kept = rendered[cache] { return kept }
        let identity = DoctorProfileStore.load().documentIdentity, name = CockpitPrescription.names[draft.tipo] ?? draft.tipo
        func prepared(_ title: String, _ data: Data, _ source: String) throws -> PreparedClinicalDocument {
            try PreparedClinicalDocument(title: title, data: data, sourceText: source, professional: draft.prescriber.nome, doctorIdentity: identity, createdAt: draft.date)
        }
        let result: Rendered
        if draft.tipo == "SIMPLE" {
            let body = (environment == .production ? "" : "ENSAIO SINTÉTICO — SEM VALIDADE CLÍNICA\n\n") + UnifiedPrescription.medicationText(draft.medications)
            let data = try ClinicalDocumentPDF.make(title: "Receita simples", patientName: draft.paciente.nome,
                professional: draft.prescriber.nome, body: body, doctorIdentity: identity, date: draft.date)
            result = Rendered(document: try prepared("Receita simples", data, String(decoding: JSONEncoder().encode(draft), as: UTF8.self)), term: nil)
        } else {
            var input = try draft.input(number: number); input["environment"] = environment.rawValue
            let pages = try await renderer.render(input)
            result = Rendered(document: try prepared(name, pages.pdf, pages.source), term: try pages.term.map { try prepared("Termo · " + name, $0, pages.source) })
        }
        rendered[cache] = result
        return result
    }

    // MARK: Signing and keeping

    /// The number is set apart here, so the bytes shown for signing already carry it.
    func prepare(_ id: String) async throws -> Signing {
        guard result(id) == nil else { throw CockpitError.message("Este documento já foi guardado.") }
        if let text = text(id) { return Signing(id: id, document: text.prepared, term: nil, number: nil, environment: environment) }
        guard let draft = draft(id) else { throw ConsultationFieldsError.ambiguous }
        guard draft.tipo != "SIMPLE" else {
            return Signing(id: id, document: try await render(draft, number: nil).document, term: nil, number: nil, environment: environment)
        }
        let number = try reserve(draft)
        lock()
        let result = try await render(draft, number: number)
        return Signing(id: id, document: result.document, term: result.term, number: number, environment: environment)
    }
    private func reserve(_ draft: CockpitPrescription) throws -> String {
        guard let patient else { throw CockpitError.invalidRegistry }
        return try update { ledger in
            let number = try ledger.reserve(prescriber: draft.prescriber.key, type: draft.tipo, documentID: draft.id, contentHash: draft.hash)
            guard let index = ledger.numbers.firstIndex(where: { $0.id == number }) else { throw CockpitError.invalidRegistry }
            ledger.numbers[index].patientID = patient.patientID; ledger.numbers[index].encounterID = encounterID
            ledger.numbers[index].draft = draft
            return number
        }
    }
    func willSign(_ item: Signing, certificate: Data) throws {
        guard item.environment == environment else { throw CockpitError.message("O ambiente mudou. Revise o documento de novo.") }
        certificates[item.id] = certificate
    }
    /// Trying again after a failure goes on from where it stopped, over the same signed bytes.
    func finish(_ item: Signing, signed data: Data) async throws {
        var signed = attempts[item.id]
        if signed?.data != data {
            let source = item.document
            signed = try PreparedClinicalDocument(title: source.title, data: data, sourceText: source.sourceText, professional: source.professional,
                doctorIdentity: source.doctorIdentity, createdAt: source.createdAt)
            attempts[item.id] = signed
        }
        guard let signed else { return }
        if let text = text(item.id) { return try await archive(text, signed, signed: true) }
        guard let draft = draft(item.id), let onArchive else { throw ConsultationFieldsError.ambiguous }
        guard item.number != nil else {
            lock(); _ = try onArchive(signed)
            return record(key(draft), ReviewedFile(document: signed, signed: true))
        }
        guard let certificate = certificates[item.id] else { throw CockpitError.invalidRegistry }
        if number(of: draft)?.pendingDocuments?.first?.data != data {
            try update { ledger in
                guard let index = ledger.numbers.firstIndex(where: { $0.documentID == draft.id }), ledger.numbers[index].state == "reserved" else { throw CockpitError.invalidRegistry }
                ledger.numbers[index].pendingCertificate = certificate
                ledger.numbers[index].pendingDocuments = [signed] + (item.term.map { [$0] } ?? [])
            }
        }
        try save(item.id)
    }
    /// Archives what the registry holds signed and only then marks the number as used.
    func save(_ id: String) throws {
        guard let draft = draft(id), let onArchive, let number = number(of: draft), let certificate = number.pendingCertificate,
              let documents = number.pendingDocuments, let signed = documents.first else { throw CockpitError.invalidRegistry }
        try LocalPDFSigner.verifyPDF(signed.data, certificate: certificate)
        for document in documents { _ = try onArchive(document) }
        try update { try $0.confirm(documentID: draft.id, contentHash: draft.hash, pdfHash: SNCRRegistry.hash(signed.data)) }
        record(key(draft), ReviewedFile(document: signed, term: documents.dropFirst().first, signed: true, number: number.id))
    }
    func keep(_ id: String) async throws {
        guard result(id) == nil else { return }
        if let text = text(id) { return try await archive(text, text.prepared, signed: false) }
        guard let draft = draft(id), draft.tipo == "SIMPLE", let onArchive else { throw ConsultationFieldsError.ambiguous }
        let document = try await render(draft, number: nil).document
        lock(); _ = try onArchive(document)
        record(key(draft), ReviewedFile(document: document, signed: false))
    }
    private func archive(_ text: ConsultationDocumentPreview, _ document: PreparedClinicalDocument, signed: Bool) async throws {
        _ = try await onApprove([text.replacing(document)])
        record(text.fingerprint, ReviewedFile(document: document, signed: signed))
    }
    private func record(_ key: String, _ file: ReviewedFile) { results[key] = file; onResult(key, file) }

    // MARK: Delivery

    /// The archived files, after the record confirms once more that the texts are still the reviewed ones.
    func files(_ ids: [String]) async throws -> [(name: String, data: Data)] {
        let chosen = ids.compactMap { id in text(id).flatMap { text in results[text.fingerprint].map { text.replacing($0.document) } } }
        if !chosen.isEmpty { _ = try await onApprove(chosen) }
        var files: [(name: String, data: Data)] = []
        for item in documents where ids.contains(item.id) && item.isDone && item.hasFile {
            let page = try await page(item.id)
            files.append((item.title, page.pdf))
            if let term = page.term { files.append(("Termo - " + item.title, term)) }
        }
        return files
    }
}

extension ConsultationDocumentPreview {
    func replacing(_ document: PreparedClinicalDocument) -> Self {
        Self(section: section, title: title, data: document.data, sourceText: sourceText, fingerprint: fingerprint, prepared: document)
    }
}
