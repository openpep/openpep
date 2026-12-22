// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import OpenPEPDocumentos
import SwiftUI

/// The Assinador's "Enviar…": the signed PDF goes by e-mail or WhatsApp, to a patient of the open record or to anyone,
/// and can be kept in the chosen patient's record. Sending is a handoff: the person sends it in Mail or WhatsApp.
/// Keeping it in the record goes through the same import as "Assinar PDF e importar…", after a confirmation by name.
struct SignedPDFSendView: View {
    /// The signed copy the person saved; it is the one attached or shown in the Finder.
    let file: URL
    /// Active patients of the open record, when it can be written; empty otherwise, and the patient choice is hidden.
    let patients: [PatientSummary]
    /// Patients whose record already got this signed copy, so it is not imported twice.
    let savedTo: Set<String>
    /// Imports into the patient's record and waits: nil when it is there, otherwise why not.
    let onSaveToRecord: (PatientSummary) async -> String?
    let onClose: () -> Void

    @State private var patientID = ""
    @State private var keepsInRecord = true
    @State private var choice = DeliveryChoice(message: "Olá, segue o documento assinado.")
    @State private var confirmsSave = false
    @State private var sendsAfterSaving = true
    @State private var opened = false
    @State private var saving = false
    @State private var notice: String?
    @State private var error: String?
    @State private var mailService: NSSharingService?

    private var patient: PatientSummary? { patients.first { $0.patientID == patientID } }
    private var alreadySaved: Bool { patient.map { savedTo.contains($0.patientID) } ?? false }
    private var savesToRecord: Bool { patient != nil && keepsInRecord && !alreadySaved }
    private var contacts: [DeliveryContact] { DocumentDeliveryView.contacts(of: patient) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Enviar PDF assinado").font(.title2.weight(.semibold))
            Text(file.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if !patients.isEmpty {
                Picker("Paciente", selection: $patientID) {
                    Text("Nenhum: outro destinatário").tag("")
                    Divider()
                    ForEach(patients, id: \.patientID) { Text($0.displayName).tag($0.patientID) }
                }
                if let patient {
                    if alreadySaved {
                        Label("Já guardado no prontuário de \(patient.displayName).", systemImage: "checkmark.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Toggle("Guardar no prontuário de \(patient.displayName)", isOn: $keepsInRecord)
                    }
                }
            }
            DeliveryFields(choice: $choice, contacts: contacts, requiresContact: false, hasPatient: patient != nil)
            if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Button(opened ? "Concluir" : "Fechar", action: onClose).keyboardShortcut(.cancelAction)
                if saving { ProgressView().controlSize(.small).padding(.leading, 6) }
                Spacer()
                if savesToRecord {
                    Button("Só guardar") { sendsAfterSaving = false; confirmsSave = true }
                }
                Button(choice.channel == .email ? "Abrir e-mail" : "Abrir WhatsApp") {
                    if savesToRecord { sendsAfterSaving = true; confirmsSave = true } else { compose() }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!choice.canOpen(among: contacts, requiresContact: false))
            }
            .disabled(saving)
        }
        .interactiveDismissDisabled(saving)
        .padding(24).frame(width: 480)
        .onChange(of: patientID) { _, _ in choice.channelChanged(); keepsInRecord = true; error = nil }
        .onChange(of: choice.channel) { _, _ in choice.channelChanged(); error = nil }
        .confirmationDialog("Guardar no prontuário de \(patient?.displayName ?? "")?", isPresented: $confirmsSave, titleVisibility: .visible) {
            Button("Guardar no prontuário") { saveThenSend() }
        } message: {
            Text("O PDF assinado entra nos documentos deste paciente e não pode ser retirado pelo OpenPEP. Confira o nome antes de continuar.")
        }
    }

    /// Sends only once the PDF is in the record; if it is not, nothing is sent and saving can be tried again.
    private func saveThenSend() {
        guard let patient, !saving else { return }
        error = nil
        notice = "Guardando no prontuário de \(patient.displayName)…"
        saving = true
        Task {
            let failure = await onSaveToRecord(patient)
            saving = false
            if let failure {
                notice = nil
                error = "Não foi guardado no prontuário. \(failure) Nada foi enviado."
                return
            }
            notice = "Guardado no prontuário de \(patient.displayName)."
            if sendsAfterSaving { compose() }
        }
    }

    private func compose() {
        error = nil
        do {
            mailService = try DocumentHandoff.open(choice, among: contacts, files: [file], subject: "Documento assinado")
            opened = true
        } catch { self.error = error.localizedDescription }
    }
}
