// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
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
    @State private var channel = PatientContactType.email
    @State private var contactID = ""
    @State private var typed = ""
    @State private var message = "Olá, segue o documento assinado."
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
    private var contacts: [TelemedicineContactOption] {
        guard let patient else { return [] }
        return channel == .email ? ConsultationInvitation.emailContacts(for: patient) : WhatsAppShare.contacts(for: patient)
    }
    /// The patient's contact when there is one; otherwise what was typed (optional).
    private var destination: String? {
        if !contacts.isEmpty { return contacts.first { $0.id == DocumentDeliveryView.validContactID(contactID, available: contacts.map(\.id)) }?.destination }
        return Self.typedDestination(typed, for: channel)
    }
    private var typedIsValid: Bool { !contacts.isEmpty || typed.trimmingCharacters(in: .whitespaces).isEmpty || destination != nil }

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
            Picker("Enviar por", selection: $channel) {
                Text("E-mail").tag(PatientContactType.email)
                Text("WhatsApp").tag(PatientContactType.phone)
            }.pickerStyle(.segmented)
            if contacts.isEmpty {
                TextField(channel == .email ? "E-mail (opcional)" : "Celular com DDD (opcional)", text: $typed)
                    .textFieldStyle(.roundedBorder)
                Text(patient == nil
                    ? "Sem destinatário, você escolhe para quem enviar no " + (channel == .email ? "e-mail." : "WhatsApp.")
                    : (channel == .email ? "Sem e-mail válido no cadastro." : "Sem celular com código do país (+55) no cadastro.")
                        + " Digite um ou escolha no " + (channel == .email ? "e-mail." : "WhatsApp."))
                    .font(.callout).foregroundStyle(typedIsValid ? .secondary : Color.red)
            } else {
                Picker(channel == .email ? "E-mail" : "Celular",
                       selection: Binding(get: { DocumentDeliveryView.validContactID(contactID, available: contacts.map(\.id)) },
                                          set: { contactID = $0 })) {
                    ForEach(contacts) { Text($0.displayValue).tag($0.id) }
                }
            }
            TextField("Mensagem", text: $message, axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
            if channel == .phone {
                Text("O WhatsApp abre com a mensagem. Anexe o PDF, que será mostrado no Finder.").font(.callout).foregroundStyle(.secondary)
            }
            if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Button(opened ? "Concluir" : "Fechar", action: onClose).keyboardShortcut(.cancelAction)
                if saving { ProgressView().controlSize(.small).padding(.leading, 6) }
                Spacer()
                if savesToRecord {
                    Button("Só guardar") { sendsAfterSaving = false; confirmsSave = true }
                }
                Button(channel == .email ? "Abrir e-mail" : "Abrir WhatsApp") {
                    if savesToRecord { sendsAfterSaving = true; confirmsSave = true } else { compose() }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!typedIsValid)
            }
            .disabled(saving)
        }
        .interactiveDismissDisabled(saving)
        .padding(24).frame(width: 480)
        .onChange(of: patientID) { _, _ in contactID = ""; typed = ""; keepsInRecord = true; error = nil }
        .onChange(of: channel) { _, _ in contactID = ""; typed = ""; error = nil }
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
            mailService = try DocumentDeliveryView.open(channel, to: destination, files: [file], message: message, subject: "Documento assinado")
            opened = true
        } catch { self.error = error.localizedDescription }
    }

    /// What was typed as the recipient: an e-mail, or a mobile phone with the country code (+55 added to a Brazilian
    /// number with area code). Nil when empty or not valid.
    static func typedDestination(_ text: String, for channel: PatientContactType) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              let option = TelemedicineContactResolver.option(for: PatientContact(type: channel, value: value, authorizedForCare: false))
        else { return nil }
        guard channel == .phone else { return option.destination }
        if option.destination.hasPrefix("+") { return option.destination.dropFirst().first == "0" ? nil : option.destination }
        let digits = option.destination.drop { $0 == "0" }
        return (10...11).contains(digits.count) ? "+55" + digits : nil
    }
}
