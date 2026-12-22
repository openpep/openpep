// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import OpenPEPAssinador
import SwiftUI
import OpenPEPDocumentos

struct ConsultationDocumentPreview: Identifiable {
    let section: ConsultationTextSection
    let title: String
    let data: Data
    let sourceText: String
    let fingerprint: String
    let prepared: PreparedClinicalDocument
    var id: ConsultationTextSection { section }

    static func make(bodyText: String, patientName: String, professional: String = "", doctorIdentity: DoctorDocumentIdentity? = nil, date: Date = Date()) throws -> [Self] {
        let page = try LinearConsultationPage(body: bodyText)
        return try ConsultationTextSection.documentSections.compactMap { section in
            guard let kind = section.kind, let text = page.text(for: kind),
                DocumentPages.split(text).contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            else { return nil }
            if section == .prescription, text.contains(UnifiedPrescription.marker) { return nil }
            if section == .prescription {
                for part in DocumentPages.split(text) {
                    let prescription = PrescriptionPage(text: part)
                    if !prescription.legacy && !prescription.compounded && prescription.medications.contains(where: { $0.dosage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                        throw VaultValidationIssue(rule: "prescription.dosage", path: "", message: "Preencha a posologia de cada medicamento antes de revisar.")
                    }
                }
            }
            let title = section == .custom && !page.customTitle.isEmpty ? page.customTitle : kind.documentTitle
            let data = try ClinicalDocumentPDF.make(title: title, patientName: patientName,
                professional: professional, body: text, doctorIdentity: doctorIdentity, date: date)
            let identity = doctorIdentity ?? DoctorProfileStore.load().documentIdentity
            return Self(section: section, title: title, data: data, sourceText: text,
                fingerprint: DocumentReviewRecord.fingerprint(section: section, text: title + "\n" + text,
                    patientName: patientName, identity: identity),
                prepared: try PreparedClinicalDocument(title: title, data: data, sourceText: text,
                    professional: professional, doctorIdentity: doctorIdentity, createdAt: date))
        }
    }
}

/// The shared review over the record: its archive, its numbers and its patient's contacts.
struct ConsultationDocumentReviewView: View {
    let model: ConsultationReviewModel
    let onEdit: (ConsultationTextSection) -> Void
    let onClose: () -> Void
    var onFinish: (() -> Void)? = nil
    var onDelivered: (() -> Void)? = nil
    @State private var signing: ConsultationReviewModel.Signing?
    @State private var delivery: DocumentDelivery?
    @State private var delivered = false
    @State private var showsNumbers = false

    var body: some View {
        DocumentReviewView(documents: model.documents, archive: " no prontuário", actions: ReviewActions(
            page: { try await model.page($0) }, sign: { signing = try await model.prepare($0) },
            keep: { try await model.keep($0) }, save: { try model.save($0) },
            edit: { if let section = model.section($0) { onEdit(section) } }, numbers: { showsNumbers = true },
            print: { try ReviewDelivery.print(try await model.files($0).map(\.data)) },
            send: { delivery = DocumentDelivery(files: try ReviewDelivery.copies(try await model.files($0), prefix: "OpenPEP-Delivery-")) },
            back: { onClose() }, conclude: { onFinish?(); onClose() }))
        .frame(minWidth: 700, idealWidth: 940, minHeight: 540, idealHeight: 780)
        .interactiveDismissDisabled()
        .sheet(item: $signing) { window($0) }
        .sheet(isPresented: $showsNumbers, onDismiss: {
            model.numbersClosed()
            if model.wasAbandoned { onClose() }
        }) {
            if let desk = model.desk, let prescriber = model.prescriptions.first?.prescriber {
                OpenPEPNumbersView(desk: desk, prescriber: prescriber, allowsEnvironmentChange: !model.holdsNumber, earlierNumbers: model.earlierNumbers,
                    onClose: { showsNumbers = false })
            }
        }
        .sheet(item: $delivery, onDismiss: {
            // With something still to sign, the review stays.
            if delivered { delivered = false; if model.documents.isComplete { onDelivered?() } }
        }) { delivery in
            DocumentDeliveryView(files: delivery.files, patient: model.patient, onClose: { self.delivery = nil },
                onCompleted: { delivered = true; self.delivery = nil })
        }
    }
    private func window(_ item: ConsultationReviewModel.Signing) -> some View {
        let trial = item.environment == .production ? "Produção" : "Ensaio, sem validade clínica"
        var view = LocalDocumentSigningView(title: item.document.title, pdf: item.document.data, subtitle: item.number.map { "Número \($0) · " + trial },
            onSigned: { try await model.finish(item, signed: $0) }, onClose: { signing = nil })
        view.onWillSign = { try model.willSign(item, certificate: $0.identity.certificate) }
        return view
    }
}
