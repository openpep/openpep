// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Foundation
import OpenPEPAssinador
import OpenPEPDocumentos
import PDFKit
import SwiftUI
import Testing
@testable import OpenPEP

@MainActor @Suite(.serialized) struct ConsultationReviewTests {
    let root: URL, vault: VaultSummary, patient: PatientSummary, store: SNCRRegistryStore
    let number = "2610.1-00.0000001"
    init() throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appending(path: "openpep-review-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        vault = try VaultCreator().create(in: root, identity: .init(vaultID: "vlt_0198f5c0-7f36-7b65-9f31-11a0d536a21f", deviceID: "dev_0198f5c1-0d8f-7f8f-82a2-0e4390d41a22"), createdAt: Date())
        patient = try PatientCreator().createRegistered(in: vault.url, identity: .init(patientID: "pt_0198f5c2-0000-7000-8000-000000000001"),
            input: .init(fullName: "Paciente Sintético", preferredName: nil, birthDate: nil, contacts: [], identifiers: [], alerts: []), createdAt: Date())
        store = SNCRRegistryStore(vaultURL: vault.url, vaultID: vault.manifest.vaultID)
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
        let request = UUID()
        try store.update {
            $0.requests.append(.init(id: request, prescriber: draft.prescriber.key, type: draft.tipo, quantity: 1, state: "received"))
            $0.numbers.append(.init(id: number, requestID: request, prescriber: draft.prescriber.key, type: draft.tipo))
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
        let model = ConsultationReviewModel(texts: [], prescriptions: [draft], patient: patient, onApprove: { _ in [] },
            onArchive: { _ in throw CockpitError.message("arquivo recusado") }, onLock: { locks += 1 })
        #expect(model.documents[0].note == "1 número disponível" && model.documents[0].canEdit && !model.documents[0].canKeep)
        await #expect(throws: (any Error).self) { try await model.keep(draft.id.uuidString) }
        let item = try await model.prepare(draft.id.uuidString)
        #expect(item.number == number && locks == 1 && !model.documents[0].canEdit)
        #expect(PDFDocument(data: item.document.data)?.string?.contains(number) == true)
        let signed = try await sign(item, model)
        await #expect(throws: (any Error).self) { try await model.finish(item, signed: signed) }
        #expect(model.documents[0].state == .unsaved && model.documents.deliverable.isEmpty)

        // The app is opened again: same number, same bytes, nothing to sign twice.
        var archived: [PreparedClinicalDocument] = []
        let reopened = ConsultationReviewModel(texts: [], prescriptions: [draft], locked: true, patient: patient, onApprove: { _ in [] },
            onArchive: { document in archived.append(document); return try archive(document) })
        #expect(reopened.documents[0].state == .unsaved)
        #expect(try await reopened.page(draft.id.uuidString).pdf == signed)
        try reopened.save(draft.id.uuidString)
        #expect(archived.first?.data == signed && reopened.documents[0].state == .signed(number: number))
        #expect(try await reopened.files([draft.id.uuidString]).first?.data == signed)
        let ledger = try store.read()
        #expect(ledger.numbers.count == 1 && ledger.numbers[0].state == "used" && ledger.numbers[0].pdfHash == SNCRRegistry.hash(signed))

        // Another launch finds the signed file by its hash and never offers to sign.
        let current = try #require(VaultReader().open(vault.url).patients.first)
        let later = ConsultationReviewModel(texts: [], prescriptions: [draft], locked: true, patient: current, onApprove: { _ in [] }, onArchive: archive)
        #expect(later.documents[0].state == .signed(number: number) && later.documents[0].hasFile)
        #expect(try await later.page(draft.id.uuidString).pdf == signed)
        await #expect(throws: (any Error).self) { try await later.prepare(draft.id.uuidString) }
    }

    @Test func anArchiveInterruptedBeforeTheLastMarkIsNotRepeated() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = draft("RCE"); try stock(draft)
        let failing = ConsultationReviewModel(texts: [], prescriptions: [draft], patient: patient, onApprove: { _ in [] },
            onArchive: { document in _ = try archive(document); throw CockpitError.message("interrompido depois de guardar") })
        let item = try await failing.prepare(draft.id.uuidString)
        let signed = try await sign(item, failing)
        await #expect(throws: (any Error).self) { try await failing.finish(item, signed: signed) }
        let before = try #require(VaultReader().open(vault.url).patients.first).rawAssets.count
        let model = ConsultationReviewModel(texts: [], prescriptions: [draft], locked: true, patient: patient, onApprove: { _ in [] }, onArchive: archive)
        try model.save(draft.id.uuidString)
        #expect(try #require(VaultReader().open(vault.url).patients.first).rawAssets.count == before)
        #expect(try store.read().numbers[0].state == "used")
    }

    @Test func aReservedNumberKeepsTheContentItWasReservedFor() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = draft("RCE"); try stock(draft)
        let first = ConsultationReviewModel(texts: [], prescriptions: [draft], patient: patient, onApprove: { _ in [] }, onArchive: archive)
        _ = try await first.prepare(draft.id.uuidString)
        var other = draft; other.medications[0].posologia = "Outro texto de ensaio."
        var locked = false
        let model = ConsultationReviewModel(texts: [], prescriptions: [other], patient: patient, onApprove: { _ in [] }, onArchive: archive, onLock: { locked = true })
        #expect(model.prescriptions == [draft] && locked && model.documents[0].warning != nil && model.documents[0].note == "Número já reservado")
        #expect(try await model.prepare(draft.id.uuidString).number == number)
    }

    @Test func prescriptionsAndOtherDocumentsShareOneReview() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let simple = draft("SIMPLE"), texts = try texts()
        var approvals: [[ConsultationDocumentPreview]] = [], archived: [PreparedClinicalDocument] = [], kept: [String: ReviewedFile] = [:]
        let model = ConsultationReviewModel(texts: texts, prescriptions: [simple], patient: patient,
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
        let same = ConsultationReviewModel(texts: texts, prescriptions: [simple], locked: true, patient: patient, results: kept, onApprove: { _ in [] }, onArchive: archive)
        #expect(same.documents.isComplete)
        var other = simple; other.medications[0].posologia = "Outro."
        #expect(ConsultationReviewModel(texts: [], prescriptions: [other], patient: patient, results: kept, onApprove: { _ in [] }).documents[0].state == .open)
    }

    @Test func theReviewFitsItsSheet() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let numbered = draft("RCE"); try stock(numbered)
        for (width, scheme) in [(820.0, ColorScheme.light), (1040.0, ColorScheme.dark)] {
            let model = ConsultationReviewModel(texts: try texts(), prescriptions: [numbered, draft("SIMPLE")], patient: patient, onApprove: { _ in [] }, onArchive: archive)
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
