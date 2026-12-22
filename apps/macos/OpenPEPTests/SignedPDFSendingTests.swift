// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI
import OpenPEPDocumentos
import Testing
@testable import OpenPEP

/// The Assinador's "Enviar…". Nothing here opens Mail or WhatsApp: only the recipients, the links and the sheet are checked.
/// Keeping the copy in a record reuses the import of "Assinar PDF e importar…", covered by
/// DocumentImportBatchTests.signsAndImportsALoosePDF (signed bytes, staged and imported with no encounter).
@MainActor
struct SignedPDFSendingTests {
    private let date = ISO8601DateFormatter().date(from: "2026-09-05T18:00:00Z")!

    @Test func aTypedRecipientIsAnEmailOrAMobileWithTheCountryCode() {
        #expect(DeliveryChoice.typedDestination("medica.sintetica@example.org", for: .email) == "medica.sintetica@example.org")
        #expect(DeliveryChoice.typedDestination("sem-arroba", for: .email) == nil)
        #expect(DeliveryChoice.typedDestination("(11) 90000-0001", for: .whatsApp) == "+5511900000001")
        #expect(DeliveryChoice.typedDestination("011 90000-0001", for: .whatsApp) == "+5511900000001")
        #expect(DeliveryChoice.typedDestination("+351 900 000 001", for: .whatsApp) == "+351900000001")
        #expect(DeliveryChoice.typedDestination("+0 11 90000-0001", for: .whatsApp) == nil)
        #expect(DeliveryChoice.typedDestination("1234", for: .whatsApp) == nil)
        #expect(DeliveryChoice.typedDestination("   ", for: .whatsApp) == nil)
    }

    @Test func whatsAppOpensTheChatOrLetsThePersonChooseIt() throws {
        let chat = try #require(DocumentHandoff.whatsAppURL(to: "+5511900000001", message: "Olá + segue"))
        #expect(chat.host == "web.whatsapp.com" && chat.path == "/send")
        #expect(chat.query?.contains("phone=5511900000001") == true && chat.query?.contains("%2B") == true)
        let choose = try #require(DocumentHandoff.whatsAppURL(to: nil, message: "Olá"))
        #expect(choose.host == "wa.me" && choose.query?.contains("phone") == false && choose.query?.contains("text=") == true)
    }

    /// Without a writable record there is no patient to choose; with one, only its active patients, and the choice appears.
    @Test func thePatientChoiceAppearsOnlyWithPatients() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "openpep-envio-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try VaultCreator().create(in: root, identity: VaultCreationIdentity(
            vaultID: "vlt_0198f5c0-7f36-7b65-9f31-11a0d536a21f", deviceID: "dev_0198f5c1-0d8f-7f8f-82a2-0e4390d41a22"), createdAt: date)
        _ = try PatientCreator().createRegistered(in: vault.url,
            identity: PatientCreationIdentity(patientID: "pt_0198f5c2-0000-7000-8000-000000000041"),
            input: PatientRecordInput(fullName: "Paciente Sintética de Envio", preferredName: nil, birthDate: nil,
                                      contacts: [], identifiers: [], alerts: []),
            createdAt: date)
        let archived = try PatientCreator().createRegistered(in: vault.url,
            identity: PatientCreationIdentity(patientID: "pt_0198f5c2-0000-7000-8000-000000000042"),
            input: PatientRecordInput(fullName: "Paciente Sintético Arquivado", preferredName: nil, birthDate: nil,
                                      contacts: [], identifiers: [], alerts: []),
            createdAt: date)
        _ = try PatientEditor().update(patient: archived, input: PatientRecordInput(fullName: "Paciente Sintético Arquivado",
            preferredName: nil, birthDate: nil, contacts: [], identifiers: [], alerts: []), status: .archived)
        let summary = try VaultReader().open(vault.url)
        #expect(summary.writingAllowed && summary.patients.count == 2)
        // Only active patients, and none without a record.
        let patients = PDFSignerView.recordPatients(in: summary)
        #expect(patients.map(\.displayName) == ["Paciente Sintética de Envio"])
        #expect(PDFSignerView.recordPatients(in: nil).isEmpty)
        let file = root.appending(path: "declaracao-sintetica-assinado.pdf")
        func height(_ patients: [PatientSummary]) -> CGFloat {
            NSHostingView(rootView: SignedPDFSendView(file: file, patients: patients, savedTo: [],
                onSaveToRecord: { _ in nil }, onClose: {})).fittingSize.height
        }
        #expect(height(patients) > height([]))
        if let folder = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] {
            let view = NSHostingView(rootView: SignedPDFSendView(file: file, patients: patients, savedTo: [],
                onSaveToRecord: { _ in nil }, onClose: {}).background(Color(nsColor: .windowBackgroundColor)))
            view.frame = NSRect(origin: .zero, size: view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: folder), withIntermediateDirectories: true)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appending(path: "enviar.png"))
        }
    }
}
