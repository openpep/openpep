// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import CryptoKit
import Foundation
import OpenPEPDocumentos

/// The light registration of the prescription app: only what a document prints or a delivery needs.
public struct RxPatient: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var document = DocumentPatient()
    public var email = ""
    /// The parts of the address. Registrations made before them have only the printed line.
    public var home: PostalAddress?
    public init(id: UUID = UUID(), document: DocumentPatient = DocumentPatient(), email: String = "") {
        self.id = id; self.document = document; self.email = email
    }
    public var postal: PostalAddress {
        get { home ?? PostalAddress(street: document.address, city: document.city, state: document.state) }
        set { home = newValue; document.address = newValue.line; document.city = newValue.city; document.state = newValue.state }
    }
}

extension ConsultationTextSection: Codable {}

/// A text of the doctor's own, kept to start another document from.
public struct RxTemplate: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var section: ConsultationTextSection
    public var name: String
    public var title = ""
    public var text: String
}

/// What is being written. It is saved as it changes, so closing the app does not lose it.
public struct RxComposition: Codable, Equatable, Sendable {
    public var patientID: UUID?
    public var prescription: UnifiedPrescription?
    public var texts: [ConsultationTextSection: String] = [:]
    public var customTitle = ""
    public init() {}
    public var isEmpty: Bool {
        (prescription?.text ?? "").isEmpty && texts.values.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// One document ready to be reviewed and signed on its own.
public struct RxDraft: Codable, Equatable, Identifiable, Sendable {
    public enum Content: Codable, Equatable, Sendable {
        case prescription(CockpitPrescription)
        case text(ConsultationTextSection, title: String, body: String)
    }
    public var id: UUID
    public var patientID: UUID
    public var patient: DocumentPatient
    public var content: Content
    public var date: Date
    /// The consultation in the record it belongs to, in OpenPEP. Absent in this app, whose saved drafts keep their hash.
    public var encounterID: String?
    public init(id: UUID, patientID: UUID, patient: DocumentPatient, content: Content, date: Date, encounterID: String? = nil) {
        self.id = id; self.patientID = patientID; self.patient = patient; self.content = content; self.date = date; self.encounterID = encounterID
    }

    public var section: ConsultationTextSection {
        if case let .text(section, _, _) = content { section } else { .prescription }
    }
    /// SNCR type, only for the models that carry a number.
    public var numberedType: String? {
        if case let .prescription(draft) = content, draft.tipo != "SIMPLE" { draft.tipo } else { nil }
    }
    public var title: String {
        switch content {
        case let .prescription(draft): CockpitPrescription.names[draft.tipo] ?? draft.tipo
        case let .text(_, title, _): title
        }
    }
    public var summary: String {
        switch content {
        case let .prescription(draft): draft.medications.map(\.printedName).filter { !$0.isEmpty }.joined(separator: ", ")
        case let .text(_, _, body): String(body.split(separator: "\n").first ?? "").prefix(80).description
        }
    }
    public var hash: String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return SNCRNumbering.hash((try? encoder.encode(self)) ?? Data())
    }
    /// Equal but for the moment each one was reviewed.
    func says(theSameAs other: RxDraft) -> Bool {
        func timeless(_ draft: RxDraft) -> RxDraft {
            var draft = draft; draft.date = .distantPast
            if case var .prescription(content) = draft.content { content.date = .distantPast; draft.content = .prescription(content) }
            return draft
        }
        return timeless(self).hash == timeless(other).hash
    }
}

/// A signed document in the archive. The PDF next to it is never rewritten.
public struct RxRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID { draft.id }
    public var draft: RxDraft
    public var number: String?
    public var environment: SNCREnvironment
    public var signedAt: Date
    public var pdfSHA256: String
    public var termSHA256: String?
    /// Unknown in documents signed before it was kept.
    public var format: String?
}

/// Splits what was written into separate documents and typesets each one.
@MainActor public struct RxComposer {
    let catalog: CockpitMedicationCatalog
    let renderer: CockpitPDFRenderer
    public init(catalog: CockpitMedicationCatalog, renderer: CockpitPDFRenderer) { self.catalog = catalog; self.renderer = renderer }

    /// Everything is typeset once here, so a missing field shows up before any number is used.
    public func drafts(_ composition: RxComposition, patient: RxPatient, doctor: DoctorProfile, environment: SNCREnvironment, date: Date = Date()) async throws -> [RxDraft] {
        guard !patient.document.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw CockpitError.message("Escolha o paciente antes de revisar.") }
        guard CockpitPrescription(patient: patient.document, doctor: doctor).prescriber.isComplete else {
            throw CockpitError.message("Preencha nome, CPF e CRM/UF em Ajustes › Dados do médico antes de emitir.")
        }
        var result: [RxDraft] = []
        if let prescription = composition.prescription, !prescription.text.isEmpty {
            result = try prescription.documents(catalog: catalog).map { document in
                var document = document; document.date = date
                return RxDraft(id: document.id, patientID: patient.id, patient: patient.document, content: .prescription(document), date: date)
            }
        }
        for section in [ConsultationTextSection.certificate, .exams, .guidance, .custom] {
            let body = composition.texts[section] ?? ""
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let title = section == .custom ? composition.customTitle.trimmingCharacters(in: .whitespacesAndNewlines) : Self.title(section)
            guard !title.isEmpty else { throw CockpitError.message("Dê um título ao documento personalizado.") }
            result.append(RxDraft(id: UUID(), patientID: patient.id, patient: patient.document, content: .text(section, title: title, body: body), date: date))
        }
        guard !result.isEmpty else { throw ConsultationFieldsError.emptyDocument }
        for draft in result { _ = try await render(draft, number: nil, doctor: doctor, environment: environment) }
        return result
    }
    static func title(_ section: ConsultationTextSection) -> String {
        switch section {
        case .certificate: "Atestado"
        case .exams: "Solicitação de exames"
        case .guidance: "Orientações ao paciente"
        case .prescription: "Receita"
        case .consultation, .custom: "Documento"
        }
    }
    public func render(_ draft: RxDraft, number: String?, doctor: DoctorProfile, environment: SNCREnvironment) async throws -> (pdf: Data, term: Data?) {
        var printed = doctor
        let who = CockpitPrescription(patient: DocumentPatient(), doctor: doctor).prescriber
        if !who.crm.isEmpty { printed.registration = "CRM \(who.crm)/\(who.uf)" }
        let identity = printed.documentIdentity
        func text(_ title: String, _ body: String) throws -> Data {
            let person = draft.patient
            // The simple prescription needs the patient's address (Lei 5.991/1973, art. 35), so it is printed when known.
            let lines = [person.name, person.cpf.isEmpty ? "" : "CPF: " + person.cpf,
                         [person.address, person.city, person.state].filter { !$0.isEmpty }.joined(separator: ", ")]
            let trial = environment == .homologation
            return try ClinicalDocumentPDF.make(title: title, patientName: lines.filter { !$0.isEmpty }.joined(separator: "\n"),
                professional: identity.signatureText, body: (trial ? "ENSAIO — SEM VALIDADE CLÍNICA\n\n" : "") + body, doctorIdentity: identity,
                date: draft.date, footer: trial ? "OpenPEP Rx · ensaio, sem validade clínica" : "OpenPEP Rx · confira a assinatura em validar.iti.gov.br")
        }
        switch draft.content {
        case let .text(_, title, body): return (try text(title, body), nil)
        case let .prescription(document) where document.tipo == "SIMPLE":
            return (try text("Receita simples", UnifiedPrescription.medicationText(document.medications)), nil)
        case let .prescription(document):
            var input = try document.input(number: number); input["environment"] = environment.rawValue
            let result = try await renderer.render(input)
            return (result.pdf, result.term)
        }
    }
}
