// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI

public enum DeliveryChannel: String, Sendable { case email, whatsApp }

/// A recipient from the registry.
public struct DeliveryContact: Identifiable, Equatable, Sendable {
    public let channel: DeliveryChannel, label: String, destination: String
    public var id: String { channel.rawValue + ":" + destination }
    public init(channel: DeliveryChannel, label: String, destination: String) {
        self.channel = channel; self.label = label; self.destination = destination
    }
    /// Nil when what is in the registry is not a valid recipient of the channel.
    public init?(channel: DeliveryChannel, registered value: String) {
        guard let destination = DeliveryChoice.typedDestination(value, for: channel) else { return nil }
        self.init(channel: channel, label: value.trimmingCharacters(in: .whitespacesAndNewlines), destination: destination)
    }
}

/// How and to whom the documents go.
public struct DeliveryChoice: Equatable {
    public var channel = DeliveryChannel.email
    public var contactID = ""
    public var typed = ""
    public var message: String
    public init(message: String) { self.message = message }

    public static func validContactID(_ selected: String, available: [String]) -> String {
        available.contains(selected) ? selected : (available.first ?? "")
    }
    /// The contact chosen when the channel has one; otherwise what was typed.
    public func destination(among contacts: [DeliveryContact]) -> String? {
        let available = contacts.filter { $0.channel == channel }
        guard !available.isEmpty else { return Self.typedDestination(typed, for: channel) }
        let id = Self.validContactID(contactID, available: available.map(\.id))
        return available.first { $0.id == id }?.destination
    }
    /// Without a destination the person picks it in the app that opens, unless a contact of the registry is required.
    public func canOpen(among contacts: [DeliveryContact], requiresContact: Bool) -> Bool {
        if requiresContact { return contacts.contains { $0.channel == channel } }
        return destination(among: contacts) != nil || typed.trimmingCharacters(in: .whitespaces).isEmpty
    }
    /// Exactly one mailbox, or a phone with the country code (+55 added to a Brazilian number with area code).
    public static func typedDestination(_ text: String, for channel: DeliveryChannel) -> String? {
        if channel == .whatsApp { return ContactDestination.whatsApp(text) }
        guard let email = ContactDestination.email(text), !email.contains(where: { ",;<>?&#\"".contains($0) }) else { return nil }
        return email
    }
    public mutating func channelChanged() { contactID = ""; typed = "" }
}

/// Channel, recipient and message.
public struct DeliveryFields: View {
    @Binding var choice: DeliveryChoice
    let contacts: [DeliveryContact]
    let requiresContact: Bool
    let hasPatient: Bool
    public init(choice: Binding<DeliveryChoice>, contacts: [DeliveryContact], requiresContact: Bool, hasPatient: Bool) {
        _choice = choice; self.contacts = contacts; self.requiresContact = requiresContact; self.hasPatient = hasPatient
    }
    private var email: Bool { choice.channel == .email }
    private var available: [DeliveryContact] { contacts.filter { $0.channel == choice.channel } }
    public var body: some View {
        Picker("Enviar por", selection: $choice.channel) {
            Text("E-mail").tag(DeliveryChannel.email)
            Text("WhatsApp").tag(DeliveryChannel.whatsApp)
        }.pickerStyle(.segmented)
        if !available.isEmpty {
            Picker(email ? "E-mail" : "Celular", selection: Binding(
                get: { DeliveryChoice.validContactID(choice.contactID, available: available.map(\.id)) }, set: { choice.contactID = $0 })) {
                ForEach(available) { Text($0.label).tag($0.id) }
            }
        } else if requiresContact {
            Text("Inclua um contato válido no cadastro do paciente.").foregroundStyle(.secondary)
        } else {
            TextField(email ? "E-mail (opcional)" : "Celular com DDD (opcional)", text: $choice.typed).textFieldStyle(.roundedBorder)
            Text(!hasPatient
                ? "Sem destinatário, você escolhe para quem enviar no " + (email ? "e-mail." : "WhatsApp.")
                : (email ? "Sem e-mail válido no cadastro." : "Sem celular válido no cadastro.") + " Digite um ou escolha no " + (email ? "e-mail." : "WhatsApp."))
                .font(.callout).foregroundStyle(choice.canOpen(among: contacts, requiresContact: false) ? .secondary : Color.red)
        }
        TextField("Mensagem", text: $choice.message, axis: .vertical).lineLimit(3...6).textFieldStyle(.roundedBorder)
        if !email {
            Text("O WhatsApp abre com a mensagem. Anexe os arquivos que serão mostrados no Finder.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// "Enviar documentos" in OpenPEP and OpenPEP Rx. Handoff only: the person completes sending in the app that opens.
public struct DocumentDeliverySheet: View {
    private let patientName: String?
    private let documents: String
    private let notice: String?
    private let contacts: [DeliveryContact]
    private let requiresContact: Bool
    private let files: () throws -> [URL]
    private let onClose: () -> Void
    private let onCompleted: (() -> Void)?
    @State private var choice = DeliveryChoice(message: "Olá, seguem os documentos da sua consulta. Em caso de dúvida, entre em contato com o consultório.")
    @State private var opened = false
    @State private var error: String?
    @State private var mailService: NSSharingService?

    /// `requiresContact`: only a contact of the registry can receive them. `files` is called when the app is opened.
    /// With `onCompleted`, the person can say it was sent.
    public init(patientName: String?, documents: String, notice: String? = nil, contacts: [DeliveryContact], requiresContact: Bool,
                files: @escaping () throws -> [URL], onClose: @escaping () -> Void, onCompleted: (() -> Void)? = nil) {
        self.patientName = patientName; self.documents = documents; self.notice = notice; self.contacts = contacts
        self.requiresContact = requiresContact; self.files = files; self.onClose = onClose; self.onCompleted = onCompleted
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Enviar documentos").font(.title2.weight(.semibold))
                Spacer()
                Button("Fechar", systemImage: "xmark", action: onClose).labelStyle(.iconOnly).keyboardShortcut(.cancelAction)
            }
            VStack(alignment: .leading, spacing: 4) {
                if let patientName { Text(patientName).font(.headline) }
                Text(documents).font(.callout).foregroundStyle(.secondary)
            }
            if let notice { Label(notice, systemImage: "testtube.2").foregroundStyle(.orange) }
            DeliveryFields(choice: $choice, contacts: contacts, requiresContact: requiresContact, hasPatient: true)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if opened, let onCompleted { Button("Já enviei", action: onCompleted) }
                Spacer()
                Button(choice.channel == .email ? "Abrir e-mail" : "Abrir WhatsApp") { compose() }
                    .buttonStyle(.borderedProminent).disabled(!choice.canOpen(among: contacts, requiresContact: requiresContact))
            }
        }.padding(24).frame(width: 520)
        .onChange(of: choice.channel) { _, _ in choice.channelChanged(); opened = false; error = nil }
    }
    private func compose() {
        error = nil
        do {
            mailService = try DocumentHandoff.open(choice, among: contacts, files: files(), subject: "Documentos da consulta")
            opened = true
        } catch { self.error = error.localizedDescription }
    }
}
