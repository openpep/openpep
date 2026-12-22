// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI
import OpenPEPDocumentos

struct DocumentDelivery: Identifiable {
    let id = UUID()
    let files: [URL]
}

/// Handoff only: the user completes sending in their chosen app.
struct DocumentDeliveryView: View {
    let files: [URL]
    let patient: PatientSummary?
    let onClose: () -> Void
    let onCompleted: () -> Void
    @State private var message = "Olá, seguem os documentos da sua consulta. Em caso de dúvida, entre em contato com o consultório."
    @State private var channel = PatientContactType.email
    @State private var contactID = ""
    @State private var opened = false
    @State private var error: String?
    @State private var mailService: NSSharingService?

    private var contacts: [TelemedicineContactOption] {
        guard let patient else { return [] }
        return channel == .email ? ConsultationInvitation.emailContacts(for: patient) : WhatsAppShare.contacts(for: patient)
    }
    static func validContactID(_ selected: String, available: [String]) -> String {
        available.contains(selected) ? selected : (available.first ?? "")
    }
    /// Pass the archived PDFs themselves to the sharing service, without rendering a second copy.
    static func attachmentItems(files: [URL], message: String) throws -> [Any] {
        try DocumentHandoff.attachmentItems(files: files, message: message)
    }
    private var effectiveContactID: String { Self.validContactID(contactID, available: contacts.map(\.id)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Enviar documentos").font(.title2.weight(.semibold))
                Spacer()
                Button("Fechar", systemImage: "xmark", action: onClose).labelStyle(.iconOnly).keyboardShortcut(.cancelAction)
            }
            if let patient { Text(patient.displayName).font(.headline) }
            Picker("Enviar por", selection: $channel) {
                Text("E-mail").tag(PatientContactType.email)
                Text("WhatsApp").tag(PatientContactType.phone)
            }.pickerStyle(.segmented)
            Picker(channel == .email ? "E-mail" : "Telefone", selection: Binding(get: { effectiveContactID }, set: { contactID = $0 })) {
                Text("Selecionar contato").tag("")
                ForEach(contacts) { Text($0.displayValue).tag($0.id) }
            }
            if contacts.isEmpty { Text("Inclua um contato válido no cadastro do paciente.").foregroundStyle(.secondary) }
            TextField("Mensagem", text: $message, axis: .vertical).lineLimit(3...6).textFieldStyle(.roundedBorder)
            Text("\(files.count) arquivo(s)").font(.callout).foregroundStyle(.secondary)
            if channel == .phone {
                Text("O WhatsApp abre com a mensagem. Anexe os arquivos que serão mostrados no Finder.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if opened { Button("Já enviei", action: onCompleted) }
                Spacer()
                Button(channel == .email ? "Abrir e-mail" : "Abrir WhatsApp") { compose() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!contacts.contains { $0.id == effectiveContactID } || files.isEmpty)
            }
        }.padding(24).frame(width: 520)
        .onAppear { contactID = contacts.first?.id ?? "" }
        .onChange(of: channel) { _, _ in contactID = contacts.first?.id ?? ""; opened = false; error = nil }
    }
    private func compose() {
        guard let contact = contacts.first(where: { $0.id == effectiveContactID }) else { return }
        error = nil
        do {
            mailService = try Self.open(channel, to: contact.destination, files: files, message: message, subject: "Documentos da consulta")
            opened = true
        } catch { self.error = error.localizedDescription }
    }

    /// Opens the e-mail with the files attached, or WhatsApp with the message and the files shown in the Finder to attach.
    /// Nothing is sent here: the person sends it in that app. Without a destination, the person picks the recipient there.
    /// The returned mail service must be kept until the compose window opened.
    static func open(_ channel: PatientContactType, to destination: String?, files: [URL], message: String,
                     subject: String) throws -> NSSharingService? {
        if channel == .email { return try DocumentHandoff.email(to: destination, files: files, message: message, subject: subject) }
        try DocumentHandoff.whatsApp(to: destination, files: files, message: message)
        return nil
    }

    /// WhatsApp Web on the phone's chat with the message; without a phone, wa.me lets the person choose the chat.
    static func whatsAppURL(to destination: String?, message: String) -> URL? {
        DocumentHandoff.whatsAppURL(to: destination, message: message)
    }
}
