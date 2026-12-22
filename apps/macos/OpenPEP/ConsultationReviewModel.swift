// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Observation
import OpenPEPAssinador
import OpenPEPDocumentos
import OpenPEPRx

/// What a review signed or kept, offered again when it reopens over the same content.
struct ReviewedFile {
    var document: PreparedClinicalDocument
    var term: PreparedClinicalDocument?
    var signed: Bool
    var number: String?
}

/// The prescriptions and the other documents of a consultation, reviewed together.
/// Numbers come from the app's vault, which also holds the signed bytes until the archive takes them. The record's old
/// registry only finishes what already had a number in it.
@MainActor @Observable final class ConsultationReviewModel: Identifiable {
    struct Signing: Identifiable {
        let id: String
        let document: PreparedClinicalDocument
        let term: PreparedClinicalDocument?
        let number: String?
        let environment: SNCREnvironment
    }
    /// Signed and still out of the archive, with the certificate to check it again.
    struct Unsaved: Codable { var certificate: Data; var documents: [PreparedClinicalDocument] }
    private struct Held {
        enum State { case reserved, unsaved, issued(pdfHash: String?), voided }
        let number: String, state: State, isSameContent: Bool, draft: CockpitPrescription?, inRegistry: Bool
    }
    private struct Rendered { let document: PreparedClinicalDocument, term: PreparedClinicalDocument? }

    let texts: [ConsultationDocumentPreview]
    private(set) var prescriptions: [CockpitPrescription]
    private(set) var results: [String: ReviewedFile]
    private(set) var registry: SNCRRegistryStore?
    private(set) var ledger: SNCRRegistry?
    private(set) var registryIssue: String?
    let desk: NumberDesk?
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
         encounterID: String? = nil, authorizationURL: URL? = nil, allowsEditing: Bool = true, results: [String: ReviewedFile] = [:], numbers: NumberDesk? = nil,
         onApprove: @escaping ([ConsultationDocumentPreview]) async throws -> [URL], onArchive: ((PreparedClinicalDocument) throws -> URL)? = nil,
         onLock: @escaping () -> Void = {}, onResult: @escaping (String, ReviewedFile) -> Void = { _, _ in }) {
        self.texts = texts; self.prescriptions = prescriptions; self.locked = locked; self.patient = patient
        self.encounterID = encounterID; self.authorizationURL = authorizationURL; self.allowsEditing = allowsEditing; self.results = results
        self.onApprove = onApprove; self.onArchive = onArchive; self.onLock = onLock; self.onResult = onResult
        desk = prescriptions.isEmpty ? nil : numbers ?? OpenPEPNumbers.desk
        if !prescriptions.isEmpty { openRegistry() }
    }

    // MARK: Numbers

    var environment: SNCREnvironment { desk?.environment ?? .current }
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
                let store = SNCRRegistryStore(vaultURL: root, vaultID: vault.manifest.vaultID, environment: environment)
                ledger = try store.read(); registry = store
            }
            // A number already set apart belongs to the content it was reserved for.
            for (index, draft) in prescriptions.enumerated() {
                guard let held = held(draft), !held.isSameContent, let earlier = held.draft else { continue }
                prescriptions[index] = earlier; changed.insert(draft.id)
            }
            if holdsNumber { lock() }
        } catch { registryIssue = error.localizedDescription }
    }
    /// After "Meus números": another environment when nothing here has a number.
    func numbersClosed() { if registry?.environment != environment { rendered = [:]; openRegistry() } }
    var holdsNumber: Bool { prescriptions.contains { held($0) != nil } }
    /// A number of this review was given up: the list has to become other documents.
    var wasAbandoned: Bool { prescriptions.contains { if case .voided = held($0)?.state { true } else { false } } }
    /// Free numbers of the old registry, which are no longer used.
    var earlierNumbers: Int { ledger?.numbers.count { $0.state == "available" && $0.prescriber == prescriptions.first?.prescriber.key } ?? 0 }

    private func sealed(_ draft: CockpitPrescription) throws -> RxDraft {
        guard let patient else { throw CockpitError.invalidRegistry }
        if let kept = desk?.number(of: draft.id)?.draft, case let .prescription(content) = kept.content, content == draft { return kept }
        return try RxDraft(draft, patientID: patient.patientID, encounterID: encounterID)
    }
    private func held(_ draft: CockpitPrescription) -> Held? {
        if let number = ledger?.numbers.first(where: { $0.documentID == draft.id }) {
            return Held(number: number.id, state: number.state == "used" ? .issued(pdfHash: number.pdfHash) : number.pendingDocuments == nil ? .reserved : .unsaved,
                isSameContent: number.contentHash == draft.hash, draft: number.draft, inRegistry: true)
        }
        guard let desk, let number = desk.number(of: draft.id) else { return nil }
        let state: Held.State = switch number.state {
        case .issued: .issued(pdfHash: number.pdfHash)
        case .voided: .voided
        default: desk.vault?.hasSigned(draft.id) == true ? .unsaved : .reserved
        }
        return Held(number: number.id, state: state, isSameContent: (try? sealed(draft).hash) == number.contentHash, draft: number.prescription, inRegistry: false)
    }
    private func onVault<T>(_ work: (NumberVault) throws -> T) throws -> T {
        guard let desk else { throw CockpitError.invalidRegistry }
        return try desk.onVault(work)
    }
    private func updateRegistry(_ work: (inout SNCRRegistry) throws -> Void) throws {
        guard let registry else { throw CockpitError.message(registryIssue ?? "O registro de números não está disponível.") }
        try scoped { try registry.update(work); ledger = try registry.read() }
    }
    private func unsaved(_ draft: CockpitPrescription) throws -> Unsaved {
        if let number = ledger?.numbers.first(where: { $0.documentID == draft.id }) {
            guard let certificate = number.pendingCertificate, let documents = number.pendingDocuments else { throw CockpitError.invalidRegistry }
            return Unsaved(certificate: certificate, documents: documents)
        }
        return try JSONDecoder().decode(Unsaved.self, from: onVault { try $0.signed(draft.id) })
    }
    private func lock() { if !locked { locked = true; onLock() } }

    // MARK: What the screen shows

    private func key(_ draft: CockpitPrescription) -> String { "receita/" + environment.rawValue + "/" + draft.hash }
    private func draft(_ id: String) -> CockpitPrescription? { prescriptions.first { $0.id.uuidString == id } }
    private func text(_ id: String) -> ConsultationDocumentPreview? { texts.first { $0.section.rawValue == id } }
    private func result(_ id: String) -> ReviewedFile? { draft(id).map { results[key($0)] } ?? text(id).flatMap { results[$0.fingerprint] } }
    func section(_ id: String) -> ConsultationTextSection? { draft(id) == nil ? text(id)?.section : .prescription }
    /// The signed file of a number used in an earlier session.
    private func archived(_ held: Held?) -> RawAssetSummary? {
        guard case let .issued(hash?) = held?.state else { return nil }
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
        let held = held(draft)
        var item = ReviewDocument(id: draft.id.uuidString, title: CockpitPrescription.names[draft.tipo] ?? draft.tipo,
            summary: draft.medications.map(\.printedName).filter { !$0.isEmpty }.joined(separator: ", "), isNumbered: draft.tipo != "SIMPLE")
        item.version = environment.rawValue
        item.canEdit = allowsEditing && !locked
        item.canKeep = !item.isNumbered
        item.showsNumbers = registry != nil && desk != nil
        if let file = results[key(draft)] { item.state = Self.state(file) }
        else {
            switch held?.state {
            case .unsaved: item.state = .unsaved
            case .issued:
                item.state = .signed(number: held?.number)
                item.hasFile = archived(held) != nil
                if !item.hasFile { item.warning = "Esta é uma prévia, sem a assinatura. O PDF assinado não foi encontrado nos documentos do paciente." }
            case .voided: item.warning = "O número deste documento foi inutilizado. Volte à lista e revise de novo para usar outro."
            case .reserved, nil: break
            }
        }
        if item.isNumbered, item.state == .open {
            let count = desk?.available(draft.tipo, prescriber: draft.prescriber.key) ?? 0, issue = registryIssue ?? desk?.issue
            item.note = issue != nil ? "Números indisponíveis" : held != nil ? "Número já reservado" : count == 0 ? "Sem números deste tipo"
                : count == 1 ? "1 número disponível" : "\(count) números disponíveis"
            item.noteIsProblem = issue != nil || held == nil && count == 0
            if let issue { item.warning = issue }
        }
        if changed.contains(draft.id) { item.warning = "Este documento já tem número reservado com o conteúdo mostrado aqui, diferente do que está na lista. Vale o que está aqui." }
        return item
    }

    func page(_ id: String) async throws -> ReviewPage {
        if let file = result(id) { return ReviewPage(pdf: file.document.data, term: file.term?.data) }
        if let text = text(id) { return ReviewPage(pdf: text.data) }
        guard let draft = draft(id) else { throw ConsultationFieldsError.ambiguous }
        let held = held(draft)
        if case .unsaved = held?.state {
            let saved = try unsaved(draft)
            guard let pdf = saved.documents.first else { throw CockpitError.invalidRegistry }
            return ReviewPage(pdf: pdf.data, term: saved.documents.dropFirst().first?.data)
        }
        if let asset = archived(held) { return ReviewPage(pdf: try scoped { try PatientHistoryReader.verifiedData(asset) }) }
        let result = try await render(draft, number: held?.number)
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
        guard registry != nil else { throw CockpitError.message(registryIssue ?? "O prontuário não está disponível.") }
        if let held = held(draft) {
            guard held.isSameContent, case .reserved = held.state else { throw CockpitError.message("O número deste documento não pode ser usado de novo.") }
            return held.number
        }
        return try onVault { try $0.reserve(sealed(draft), prescriber: draft.prescriber.key) }
    }
    func willSign(_ item: Signing, certificate: Data) throws {
        guard item.environment == environment else { throw CockpitError.message("O ambiente mudou. Revise o documento de novo.") }
        if item.number != nil, let draft = draft(item.id), held(draft)?.inRegistry == false { try onVault { try $0.startSigning(sealed(draft)) } }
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
        var kept: Unsaved?
        if case .unsaved = held(draft)?.state { kept = try? unsaved(draft) }
        if kept?.documents.first?.data != data {
            let unsaved = Unsaved(certificate: certificate, documents: [signed] + (item.term.map { [$0] } ?? []))
            if held(draft)?.inRegistry == true {
                try updateRegistry { ledger in
                    guard let index = ledger.numbers.firstIndex(where: { $0.documentID == draft.id }), ledger.numbers[index].state == "reserved" else { throw CockpitError.invalidRegistry }
                    ledger.numbers[index].pendingCertificate = unsaved.certificate; ledger.numbers[index].pendingDocuments = unsaved.documents
                }
            } else { try onVault { try $0.keepSigned(JSONEncoder().encode(unsaved), for: draft.id) } }
        }
        try save(item.id)
    }
    /// Archives what is held signed and only then marks the number as used.
    func save(_ id: String) throws {
        guard let draft = draft(id), let onArchive, let held = held(draft) else { throw CockpitError.invalidRegistry }
        let unsaved = try unsaved(draft), documents = unsaved.documents
        guard let signed = documents.first else { throw CockpitError.invalidRegistry }
        try LocalPDFSigner.verifyPDF(signed.data, certificate: unsaved.certificate)
        for document in documents { _ = try onArchive(document) }
        let hash = SNCRNumbering.hash(signed.data)
        if held.inRegistry { try updateRegistry { try $0.confirm(documentID: draft.id, contentHash: draft.hash, pdfHash: hash) } }
        else { try onVault { try $0.issued(draft.id, pdfHash: hash) } }
        record(key(draft), ReviewedFile(document: signed, term: documents.dropFirst().first, signed: true, number: held.number))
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
