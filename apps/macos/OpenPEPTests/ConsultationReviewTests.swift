// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Foundation
import OpenPEPAssinador
import OpenPEPDocumentos
@testable import OpenPEPRx
import PDFKit
import SwiftUI
import Testing
@testable import OpenPEP

/// Never the real Keychain nor the app's own vault.
final class ReviewSecrets: VaultSecrets, @unchecked Sendable {
    private let lock = NSLock(); private var values: [String: Data] = [:]
    func read(_ account: String) throws -> Data? { lock.withLock { values[account] } }
    func write(_ data: Data, account: String) throws { lock.withLock { values[account] = data } }
}

@MainActor @Suite(.serialized) struct ConsultationReviewTests {
    let root: URL, vault: VaultSummary, patient: PatientSummary, store: SNCRRegistryStore, desk: NumberDesk, defaults: UserDefaults
    let number = "2610.1-00.0000001"
    init() throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appending(path: "openpep-review-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        vault = try VaultCreator().create(in: root, identity: .init(vaultID: "vlt_0198f5c0-7f36-7b65-9f31-11a0d536a21f", deviceID: "dev_0198f5c1-0d8f-7f8f-82a2-0e4390d41a22"), createdAt: Date())
        patient = try PatientCreator().createRegistered(in: vault.url, identity: .init(patientID: "pt_0198f5c2-0000-7000-8000-000000000001"),
            input: .init(fullName: "Paciente Sintético", preferredName: nil, birthDate: nil, contacts: [], identifiers: [], alerts: []), createdAt: Date())
        store = SNCRRegistryStore(vaultURL: vault.url, vaultID: vault.manifest.vaultID, environment: .homologation)
        defaults = try #require(UserDefaults(suiteName: "openpep-review-test-" + UUID().uuidString))
        desk = NumberDesk(directory: root.appending(path: "numeros"), secrets: ReviewSecrets(), owner: .openpep, defaults: defaults)
        desk.open()
    }
    func draft(_ type: String) -> CockpitPrescription {
        var draft = CockpitPrescription(patient: patient)
        draft.id = UUID(); draft.tipo = type
        draft.prescriber = .init(nome: "Médico Sintético", crm: "000001", uf: "SP", cpf: "52998224725")
        draft.emitente = .init(endereco: "Rua de Ensaio, 100", cidade: "São Paulo", uf: "SP")
        draft.paciente = .init(nome: "Paciente Sintético", documento: "52998224725", endereco: "Rua de Ensaio, 200", cidade: "São Paulo", uf: "SP")
        draft.medications = [.init(nome: "Item sintético", concentracao: "1 mg", forma: "comprimido", quantidade: "10", unidade: "comprimidos", posologia: "Texto de ensaio.")]
        return draft
    }
    func stock(_ draft: CockpitPrescription) throws {
        try desk.onVault { try $0.importBatch(NumberBatch(environment: .homologation, type: draft.tipo, crm: draft.prescriber.crm, uf: draft.prescriber.uf, issuedAt: Date(), list: [number]), prescriber: draft.prescriber) }
    }
    /// The record's old file, with one number already set apart and another free.
    func earlierRegistry(_ draft: CockpitPrescription, encounterID: String? = nil) throws {
        let request = UUID()
        try store.update {
            $0.requests.append(.init(id: request, prescriber: draft.prescriber.key, type: draft.tipo, quantity: 2, state: "received"))
            $0.numbers = [.init(id: number, requestID: request, prescriber: draft.prescriber.key, type: draft.tipo, state: "reserved", documentID: draft.id,
                contentHash: draft.hash, patientID: patient.patientID, encounterID: encounterID, draft: draft),
                .init(id: "2610.1-00.0000002", requestID: request, prescriber: draft.prescriber.key, type: draft.tipo)]
        }
    }
    func texts() throws -> [ConsultationDocumentPreview] {
        try ConsultationDocumentPreview.make(bodyText: LinearConsultationPage(body: "").replacing(.exam, text: "Exame sintético"), patientName: "Paciente Sintético")
    }
    func archive(_ document: PreparedClinicalDocument) throws -> URL {
        try ClinicalDocumentArchiver().archive(document, patient: patient, encounterID: nil, deviceID: vault.manifest.deviceID, expectedVaultID: vault.manifest.vaultID).pdf.originalURL
    }
    func sign(_ item: ConsultationReviewModel.Signing, _ model: ConsultationReviewModel) async throws -> Data {
        let identity = try DocumentCertificatesTests.syntheticIdentity()
        let preparation = try await CockpitPDFRenderer().prepareSignature(item.document.data)
        try model.willSign(item, certificate: identity.certificate)
        return try LocalPDFSigner.sign(preparation, with: identity)
    }

    @Test func aRefusedArchiveKeepsTheNumberAndTheSignedPDF() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = draft("RCE"); try stock(draft)
        var locks = 0
        let model = ConsultationReviewModel(texts: [], prescriptions: [draft], patient: patient, numbers: desk, onApprove: { _ in [] },
            onArchive: { _ in throw CockpitError.message("arquivo recusado") }, onLock: { locks += 1 })
        #expect(model.documents[0].note == "1 número disponível" && model.documents[0].canEdit && !model.documents[0].canKeep)
        await #expect(throws: (any Error).self) { try await model.keep(draft.id.uuidString) }
        let item = try await model.prepare(draft.id.uuidString)
        #expect(item.number == number && locks == 1 && !model.documents[0].canEdit)
        #expect(PDFDocument(data: item.document.data)?.string?.contains(number) == true)
        let signed = try await sign(item, model)
        await #expect(throws: (any Error).self) { try await model.finish(item, signed: signed) }
        #expect(model.documents[0].state == .unsaved && model.documents.deliverable.isEmpty)

        #expect(throws: (any Error).self) { try desk.onVault { try $0.void(draft.id, reason: "teste") } }
        // The app is opened again: same number, same bytes, nothing to sign twice.
        desk.open()
        var archived: [PreparedClinicalDocument] = []
        let reopened = ConsultationReviewModel(texts: [], prescriptions: [draft], locked: true, patient: patient, numbers: desk, onApprove: { _ in [] },
            onArchive: { document in archived.append(document); return try archive(document) })
        #expect(reopened.documents[0].state == .unsaved)
        #expect(try await reopened.page(draft.id.uuidString).pdf == signed)
        try reopened.save(draft.id.uuidString)
        #expect(archived.first?.data == signed && reopened.documents[0].state == .signed(number: number))
        #expect(try await reopened.files([draft.id.uuidString]).first?.data == signed)
        let used = try #require(desk.vault?.numbers)
        #expect(used.count == 1 && used[0].state == .issued && used[0].pdfHash == SNCRRegistry.hash(signed))
        // Nothing of this went to the record's old file.
        #expect(!FileManager.default.fileExists(atPath: vault.url.appending(path: SNCREnvironment.homologation.registryFilename).path))

        // Another launch finds the signed file by its hash and never offers to sign.
        let current = try #require(VaultReader().open(vault.url).patients.first)
        let later = ConsultationReviewModel(texts: [], prescriptions: [draft], locked: true, patient: current, numbers: desk, onApprove: { _ in [] }, onArchive: archive)
        #expect(later.documents[0].state == .signed(number: number) && later.documents[0].hasFile)
        #expect(try await later.page(draft.id.uuidString).pdf == signed)
        await #expect(throws: (any Error).self) { try await later.prepare(draft.id.uuidString) }
    }

    @Test func anArchiveInterruptedBeforeTheLastMarkIsNotRepeated() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = draft("RCE"); try stock(draft)
        let failing = ConsultationReviewModel(texts: [], prescriptions: [draft], patient: patient, numbers: desk, onApprove: { _ in [] },
            onArchive: { document in _ = try archive(document); throw CockpitError.message("interrompido depois de guardar") })
        let item = try await failing.prepare(draft.id.uuidString)
        let signed = try await sign(item, failing)
        await #expect(throws: (any Error).self) { try await failing.finish(item, signed: signed) }
        let before = try #require(VaultReader().open(vault.url).patients.first).rawAssets.count
        let model = ConsultationReviewModel(texts: [], prescriptions: [draft], locked: true, patient: patient, numbers: desk, onApprove: { _ in [] }, onArchive: archive)
        try model.save(draft.id.uuidString)
        #expect(try #require(VaultReader().open(vault.url).patients.first).rawAssets.count == before)
        #expect(desk.vault?.numbers.map(\.state) == [.issued])
    }

    @Test func aReservedNumberKeepsTheContentItWasReservedFor() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = draft("RCE"); try stock(draft)
        let first = ConsultationReviewModel(texts: [], prescriptions: [draft], patient: patient, numbers: desk, onApprove: { _ in [] }, onArchive: archive)
        _ = try await first.prepare(draft.id.uuidString)
        var other = draft; other.medications[0].posologia = "Outro texto de ensaio."
        var locked = false
        let model = ConsultationReviewModel(texts: [], prescriptions: [other], patient: patient, numbers: desk, onApprove: { _ in [] }, onArchive: archive, onLock: { locked = true })
        #expect(model.prescriptions == [draft] && locked && model.documents[0].warning != nil && model.documents[0].note == "Número já reservado")
        #expect(try await model.prepare(draft.id.uuidString).number == number)
    }

    @Test func prescriptionsAndOtherDocumentsShareOneReview() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let simple = draft("SIMPLE"), texts = try texts()
        var approvals: [[ConsultationDocumentPreview]] = [], archived: [PreparedClinicalDocument] = [], kept: [String: ReviewedFile] = [:]
        let model = ConsultationReviewModel(texts: texts, prescriptions: [simple], patient: patient, numbers: desk,
            onApprove: { approvals.append($0); return [] }, onArchive: { archived.append($0); return root }, onResult: { kept[$0] = $1 })
        #expect(model.documents.map(\.title) == [CockpitPrescription.names["SIMPLE"] ?? "SIMPLE", texts[0].title] && !model.documents.isComplete)
        let shown = try await model.page(simple.id.uuidString).pdf
        try await model.keep(simple.id.uuidString)
        // What was read is what was kept.
        #expect(archived.map(\.data) == [shown] && model.documents[0].state == .kept)
        #expect(model.documents.deliverable.count == 1)
        let item = try await model.prepare(texts[0].section.rawValue), signed = try await sign(item, model)
        try await model.finish(item, signed: signed)
        #expect(approvals.count == 1 && approvals[0][0].data == signed && approvals[0][0].fingerprint == texts[0].fingerprint)
        #expect(model.documents.isComplete)
        #expect(try await model.files(model.documents.map(\.id)).map(\.data) == [shown, signed])
        #expect(approvals.count == 2)
        // Reopened over the same content, nothing is offered to sign again; over another content, it is.
        let same = ConsultationReviewModel(texts: texts, prescriptions: [simple], locked: true, patient: patient, results: kept, numbers: desk, onApprove: { _ in [] }, onArchive: archive)
        #expect(same.documents.isComplete)
        var other = simple; other.medications[0].posologia = "Outro."
        #expect(ConsultationReviewModel(texts: [], prescriptions: [other], patient: patient, results: kept, numbers: desk, onApprove: { _ in [] }).documents[0].state == .open)
    }

    @Test func aNumberOfTheOldRegistryIsFinishedThereAndNoOtherIsTaken() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let earlier = draft("RCE"), new = draft("RCE"); try earlierRegistry(earlier)
        let model = ConsultationReviewModel(texts: [], prescriptions: [earlier, new], patient: patient, numbers: desk, onApprove: { _ in [] }, onArchive: archive)
        #expect(model.documents.map(\.note) == ["Número já reservado", "Sem números deste tipo"] && model.earlierNumbers == 1)
        await #expect(throws: (any Error).self) { try await model.prepare(new.id.uuidString) }
        #expect(try store.read().numbers.map(\.state) == ["reserved", "available"])
        let item = try await model.prepare(earlier.id.uuidString), signed = try await sign(item, model)
        #expect(item.number == number)
        try await model.finish(item, signed: signed)
        #expect(try store.read().numbers.map(\.state) == ["used", "available"] && desk.vault?.numbers.isEmpty == true)
    }

    @Test func aNumberGivenUpLeavesTheItemsToAnotherDocument() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var draft = draft("RCE"); draft.medications[0].id = draft.id; try stock(draft)
        let model = ConsultationReviewModel(texts: [], prescriptions: [draft], patient: patient, numbers: desk, onApprove: { _ in [] }, onArchive: archive)
        _ = try await model.prepare(draft.id.uuidString)
        var list = try UnifiedPrescription(patient: patient, text: ""); list.draft = draft; list.locked = true
        let before = list
        #expect(!list.leaveAbandoned(desk) && list == before)
        try desk.onVault { try $0.void(draft.id, reason: "Desistência") }
        #expect(model.wasAbandoned)
        await #expect(throws: (any Error).self) { try await model.prepare(draft.id.uuidString) }
        #expect(list.leaveAbandoned(desk) && !list.locked && list.draft.id != draft.id)
        #expect(list.succeeds(before, desk) && !before.succeeds(list, desk))
        list.draft.medications[0].posologia = "Outro."
        #expect(!list.succeeds(before, desk))
    }

    @Test func theListStaysClosedWhileAnotherDocumentOfItMayExist() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let numbered = draft("RCE"); try stock(numbered)
        var list = try UnifiedPrescription(patient: patient, text: ""); list.draft = draft("RCE"); list.locked = true
        // As in a real list: a numbered document has the identity of its item, the simple one that of the list.
        var item = numbered.medications[0]; item.id = numbered.id
        list.draft.medications = [item, draft("SIMPLE").medications[0]]
        let before = list
        _ = try desk.onVault { try $0.reserve(RxDraft(numbered, patientID: patient.patientID, encounterID: nil), prescriber: numbered.prescriber.key) }
        try desk.onVault { try $0.void(numbered.id, reason: "Desistência") }
        #expect(list.leaveAbandoned(desk) && list.locked)
        // Only the abandoned one changes; what may already be archived keeps its identity.
        #expect(list.draft.id == before.draft.id && list.draft.medications[0].id != numbered.id && list.draft.medications[1] == before.draft.medications[1])
        #expect(list.succeeds(before, desk))
    }

    /// The way back after closing the app: the list is read from the consultation's text and split again.
    @Test func theListReadBackFromItsTextFindsItsNumber() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try CockpitMedicationCatalog.load()
        let entry = try #require(catalog.entries.first { $0.recipeType == "NRB" && $0.quantity != nil })
        var list = try UnifiedPrescription(patient: patient, text: ""); list.draft = draft("NRB")
        try list.choose(entry, for: list.draft.medications[0].id); list.draft.medications[0].posologia = "Uso sintético."
        list.draft.date = Date()
        func split() throws -> [CockpitPrescription] { try UnifiedPrescription(patient: patient, text: list.text).documents(catalog: catalog) }
        let first = try split(); try stock(first[0])
        let encounter = "enc_0198f5c2-0000-7000-8000-000000000009"
        let model = ConsultationReviewModel(texts: [], prescriptions: first, patient: patient, encounterID: encounter, numbers: desk, onApprove: { _ in [] }, onArchive: archive,
            onLock: { list.locked = true })
        #expect(try await model.prepare(first[0].id.uuidString).number == number && list.locked)
        desk.open()
        let again = ConsultationReviewModel(texts: [], prescriptions: try split(), locked: true, patient: patient, encounterID: encounter, numbers: desk, onApprove: { _ in [] }, onArchive: archive)
        #expect(again.documents.count == 1 && again.documents[0].warning == nil && again.documents[0].note == "Número já reservado")
        #expect(try await again.prepare(first[0].id.uuidString).number == number && desk.vault?.numbers.count == 1)
    }

    @Test func aNumberIsFoundAgainFromAnotherConsultationContext() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = draft("RCE"); try stock(draft)
        let first = ConsultationReviewModel(texts: [], prescriptions: [draft], patient: patient, encounterID: "enc_0198f5c2-0000-7000-8000-000000000009", numbers: desk, onApprove: { _ in [] }, onArchive: archive)
        _ = try await first.prepare(draft.id.uuidString)
        #expect(desk.pending.first?.draft?.encounterID != nil && desk.pending.first?.prescription == draft)
        let model = ConsultationReviewModel(texts: [], prescriptions: [draft], patient: patient, numbers: desk, onApprove: { _ in [] }, onArchive: archive)
        let item = try await model.prepare(draft.id.uuidString), signed = try await sign(item, model)
        try await model.finish(item, signed: signed)
        #expect(item.number == number && model.documents.isComplete)
    }

    /// Only in a signed build, whose sandbox and Keychain are the real ones. Its items have a name of their own and are removed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil))
    func theSignedAppReopensItsVaultWithTheKeychain() async throws {
        let secrets = KeychainSecrets(service: "br.com.openpep.numeros.teste." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); secrets.removeAll() }
        let kept = NumberDesk(directory: root.appending(path: "cofre"), secrets: secrets, owner: .openpep, defaults: defaults), draft = draft("RCE")
        kept.open()
        #expect(kept.issue == nil)
        try kept.onVault { try $0.importBatch(NumberBatch(environment: .homologation, type: "RCE", crm: draft.prescriber.crm, uf: draft.prescriber.uf, issuedAt: Date(), list: [number]), prescriber: draft.prescriber) }
        let model = ConsultationReviewModel(texts: [], prescriptions: [draft], patient: patient, numbers: kept, onApprove: { _ in [] }, onArchive: archive)
        let item = try await model.prepare(draft.id.uuidString)
        kept.open()
        #expect(kept.issue == nil && kept.pending.first?.id == item.number && kept.pending.first?.prescription == draft)
        #expect(secrets.accessibility("chave.homologation") == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    }

    @Test func theNumbersScreenFits() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = draft("RCE"); try stock(draft)
        let view = NSHostingView(rootView: OpenPEPNumbersView(desk: desk, prescriber: draft.prescriber, allowsEnvironmentChange: true, earlierNumbers: 3, onClose: {}).defaultAppStorage(defaults))
        view.frame = NSRect(x: 0, y: 0, width: 760, height: 680)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua); window.contentView = view; window.orderFront(nil); view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width <= 760)
        if let path = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] {
            try await Task.sleep(for: .milliseconds(500))
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds)); view.cacheDisplay(in: view.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appending(path: "numeros-760.png"))
        }
        window.orderOut(nil)
    }

    @Test func theReviewFitsItsSheet() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let numbered = draft("RCE"); try stock(numbered)
        for (width, scheme) in [(820.0, ColorScheme.light), (1040.0, ColorScheme.dark)] {
            let model = ConsultationReviewModel(texts: try texts(), prescriptions: [numbered, draft("SIMPLE")], patient: patient, numbers: desk, onApprove: { _ in [] }, onArchive: archive)
            let view = NSHostingView(rootView: ConsultationDocumentReviewView(model: model, onEdit: { _ in }, onClose: {})
                .frame(width: width, height: 780).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 780), styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = view; window.orderFront(nil); view.layoutSubtreeIfNeeded()
            func pdf(_ view: NSView) -> PDFView? { view as? PDFView ?? view.subviews.lazy.compactMap(pdf).first }
            for _ in 0..<100 where pdf(view) == nil { try await Task.sleep(for: .milliseconds(100)) }
            #expect(pdf(view)?.document?.pageCount ?? 0 > 0)
            #expect(view.fittingSize.width <= width)
            if let path = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] {
                try await Task.sleep(for: .milliseconds(500))
                let folder = URL(fileURLWithPath: path); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds)); view.cacheDisplay(in: view.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "revisao-\(Int(width)).png"))
            }
            window.orderOut(nil)
        }
    }
}
