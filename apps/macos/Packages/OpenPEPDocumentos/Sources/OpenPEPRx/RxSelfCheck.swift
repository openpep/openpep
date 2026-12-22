// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPAssinador
import Foundation
import OpenPEPDocumentos
import PDFKit
import Security

/// Run by the release script on the signed app (`--autoverificar`): what only holds with the real signature, sandbox and
/// hardened runtime. Uses synthetic data in a temporary folder and Keychain items of its own, removed at the end.
public enum RxSelfCheck {
    public static let argument = "--autoverificar"

    @MainActor public static func run(report: (String) -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "autoverificacao-" + UUID().uuidString)
        let service = "br.com.openpep.rx.autoverificacao." + UUID().uuidString, secrets = KeychainSecrets(service: service)
        defer { try? FileManager.default.removeItem(at: folder); secrets.removeAll() }
        func check(_ name: String, _ value: Bool) throws {
            guard value else { throw CockpitError.message("Falhou: " + name) }
            report(name)
        }
        let doctor = DoctorProfile(fullName: "Médica Sintética", registration: "123456/SP", cpf: "529.982.247-25",
            offices: [DoctorOffice(name: "Consultório", street: "Rua Sintética", number: "10", city: "São Paulo", state: "SP", phone: "(11) 3000-0000")])
        var prescription = CockpitPrescription(patient: DocumentPatient(name: "Paciente Sintético", cpf: "529.982.247-25", address: "Rua Fictícia, 20", city: "São Paulo", state: "SP"), doctor: doctor)
        let catalog = try CockpitMedicationCatalog.load()
        guard let entry = catalog.entries.first(where: { $0.recipeType == "NRB" && $0.quantity != nil }) else { throw CockpitError.invalidRegistry }
        try prescription.choose(entry, for: prescription.medications[0].id); prescription.medications[0].posologia = "Uso sintético."
        let who = prescription.prescriber, draft = RxDraft(id: UUID(), patientID: UUID(), patient: DocumentPatient(), content: .prescription(prescription), date: Date())

        try check("sandbox", ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil)
        let pdf = try await RxComposer(catalog: catalog, renderer: CockpitPDFRenderer()).render(draft, number: "9911635000000001", doctor: doctor, environment: .homologation).pdf
        try check("notificação montada com o número", PDFDocument(data: pdf)?.string?.contains("9911635000000001") == true)
        let prepared = try await DocumentStamp.prepare(pdf, appearance: nil, dated: true, with: DocumentStamp.preparer(),
            profile: SignatureProfile(kind: .prescription, crm: who.crm, uf: who.uf, specialty: ""))
        try check("PDF preparado para assinatura", !prepared.content.isEmpty)
        _ = try DocumentCertificate.anchors()
        try check("certificados da ICP-Brasil", true)
        // Last, because it needs the Mac unlocked.
        var vault: NumberVault? = try NumberVault(directory: folder, environment: .homologation, secrets: secrets)
        try vault!.importBatch(NumberBatch(environment: .homologation, type: "NRB", crm: who.crm, uf: who.uf, issuedAt: Date(), list: ["9911635000000001", "9911635000000002"]), prescriber: who)
        let number = try vault!.reserve(draft, prescriber: who.key)
        vault = nil
        vault = try NumberVault(directory: folder, environment: .homologation, secrets: secrets)
        try check("cofre reaberto com a chave do Keychain", vault!.pending.first?.id == number && vault!.available("NRB", prescriber: who.key) == 1)
        try check("chave só neste Mac, com ele desbloqueado", secrets.accessibility("chave.homologation") == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    }
}
