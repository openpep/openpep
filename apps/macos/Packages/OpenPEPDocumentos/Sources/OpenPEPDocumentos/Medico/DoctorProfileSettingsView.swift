// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import OpenPEPAssinador
import SwiftUI
import UniformTypeIdentifiers

public struct DoctorProfileSettingsView: View {
    private let defaults: UserDefaults
    private let postalCodeSearch: PostalAddressFields.Search?
    private let postalCodeAllowed: Binding<Bool>?
    private let showsStamp: Bool
    private let onSave: () -> Void
    private let draft: Binding<DoctorProfile>?
    @State private var ownDraft: DoctorProfile
    @State private var savedProfile: DoctorProfile
    @State private var error: String?

    private var edited: Binding<DoctorProfile> { draft ?? $ownDraft }
    private var profile: DoctorProfile { get { edited.wrappedValue } nonmutating set { edited.wrappedValue = newValue } }

    /// `draft` keeps the edits outside this view, for a screen that may drop it before they are saved.
    public init(defaults: UserDefaults = .standard, postalCodeSearch: PostalAddressFields.Search? = nil, postalCodeAllowed: Binding<Bool>? = nil, draft: Binding<DoctorProfile>? = nil,
                showsStamp: Bool = true, onSave: @escaping () -> Void = {}) {
        self.draft = draft; self.showsStamp = showsStamp; self.onSave = onSave
        self.postalCodeSearch = postalCodeSearch; self.postalCodeAllowed = postalCodeAllowed
        self.defaults = defaults
        let profile = DoctorProfileStore.load(defaults: defaults)
        _ownDraft = State(initialValue: profile)
        _savedProfile = State(initialValue: profile)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            GroupBox {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Identificação").font(.headline)
                    HStack(alignment: .top, spacing: 16) {
                        DoctorProfileField("Nome completo", text: edited.fullName)
                        DoctorProfileField("Nome preferido", text: edited.preferredName, prompt: "Como deseja aparecer no início")
                    }
                    HStack(alignment: .top, spacing: 16) {
                        DoctorProfileField("Especialidade", text: edited.specialty)
                        let crm = DoctorProfileInput.crmParts(profile.registration)
                        DoctorProfileField("CRM", text: Binding(get: { crm.number }, set: { profile.registration = DoctorProfileInput.crm(number: $0, state: DoctorProfileInput.crmParts(profile.registration).state) }),
                            prompt: "só números", formatter: { String(PatientInputText.asciiDigits($0).prefix(8)) },
                            issue: crm.number.isEmpty && !profile.registration.isEmpty ? "Informe o número." : nil).frame(maxWidth: 120)
                        DoctorProfileField("UF do CRM", text: Binding(get: { crm.state }, set: { profile.registration = DoctorProfileInput.crm(number: DoctorProfileInput.crmParts(profile.registration).number, state: $0) }),
                            prompt: "SP", formatter: DoctorProfileInput.state,
                            issue: crm.state.isEmpty && !profile.registration.isEmpty ? "Informe a UF." : DoctorProfileInput.stateIssue(crm.state)).frame(maxWidth: 90)
                        DoctorProfileField("RQE", text: edited.rqe, formatter: { String(PatientInputText.asciiDigits($0).prefix(8)) })
                    }
                    HStack(alignment: .top, spacing: 16) {
                        DoctorProfileField("CPF", text: edited.cpf, prompt: "000.000.000-00",
                            formatter: PatientInputText.cpf, issue: DoctorProfileInput.cpfIssue(profile.cpf))
                        DoctorProfileField("Telefone", text: edited.phone, prompt: "(00) 00000-0000",
                            formatter: DoctorProfileInput.phone, issue: DoctorProfileInput.phoneIssue(profile.phone))
                        DoctorProfileField("E-mail", text: edited.email, prompt: "nome@exemplo.com",
                            issue: DoctorProfileInput.emailIssue(profile.email))
                    }
                    Toggle("Incluir CPF nos documentos", isOn: edited.printsCPF)
                }.padding(12)
            }
            VStack(alignment: .leading, spacing: 14) {
                Text("Consultórios").font(.headline)
                ForEach(edited.offices) { $office in
                    GroupBox {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack {
                                Text(office.name.isEmpty ? "Consultório" : office.name).font(.headline)
                                Spacer()
                                Button("Remover", systemImage: "minus.circle") {
                                    profile.removeOffice(office.id)
                                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                            DoctorOfficeFields(office: $office, postalCodeSearch: postalCodeSearch, allowed: postalCodeAllowed)
                            let isDefault = profile.defaultOfficeID == office.id || (profile.defaultOfficeID == nil && profile.offices.first?.id == office.id)
                            Button(isDefault ? "Consultório padrão" : "Usar como padrão",
                                systemImage: isDefault ? "checkmark.circle.fill" : "circle") {
                                profile.defaultOfficeID = office.id
                            }.buttonStyle(.borderless)
                        }.padding(12)
                    }
                }
                Button("Adicionar consultório", systemImage: "plus") { profile.offices.append(DoctorOffice()) }
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Assinatura").font(.headline)
                    if let data = profile.signaturePNG, let image = NSImage(data: data) {
                        Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 280, maxHeight: 90)
                            .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel("Imagem da assinatura cadastrada")
                    }
                    HStack {
                        Button(profile.signaturePNG == nil ? "Adicionar imagem…" : "Trocar imagem…", action: chooseSignature)
                        if profile.signaturePNG != nil {
                            Button("Remover imagem") { profile.signaturePNG = nil; profile.appliesSignatureImage = false }
                        }
                    }
                    Toggle("Aplicar imagem da assinatura nos documentos", isOn: edited.appliesSignatureImage)
                        .disabled(profile.signaturePNG == nil)
                    Text("A imagem reproduz sua assinatura manuscrita. Não é uma assinatura digital com certificado.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            PreferredCertificateSettings(showsStamp: showsStamp)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Text(profile == savedProfile ? "Dados salvos" : "Alterações não salvas")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Salvar dados") {
                    do {
                        try DoctorProfileStore.save(profile, defaults: defaults)
                        savedProfile = profile
                        error = nil
                        onSave()
                    } catch { self.error = "Não foi possível salvar os dados do médico." }
                }.buttonStyle(.borderedProminent)
                    .disabled(profile == savedProfile || !DoctorProfileInput.issues(profile).isEmpty)
            }
        }.frame(maxWidth: 1000, alignment: .leading)
    }
    private func chooseSignature() {
        let panel = NSOpenPanel()
        panel.title = "Imagem da assinatura"
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 5_000_000 else { throw DoctorProfileIssue.invalidImage }
            profile.signaturePNG = try DoctorProfileStore.normalizedSignature(Data(contentsOf: url))
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

public struct DoctorProfileField: View {
    public let title: String
    @Binding public var text: String
    public var prompt = ""
    public var formatter: (String) -> String = { $0 }
    public var issue: String? = nil

    public init(_ title: String, text: Binding<String>, prompt: String = "", formatter: @escaping (String) -> String = { $0 }, issue: String? = nil) {
        self.title = title; _text = text; self.prompt = prompt; self.formatter = formatter; self.issue = issue
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout.weight(.medium))
            TextField(prompt, text: Binding(get: { text }, set: { text = formatter($0) }))
                .textFieldStyle(.roundedBorder).accessibilityLabel(title)
            if let issue { Text(issue).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DoctorOfficeFields: View {
    @Binding var office: DoctorOffice
    let postalCodeSearch: PostalAddressFields.Search?
    let allowed: Binding<Bool>?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                DoctorProfileField("Nome do consultório", text: $office.name)
                DoctorProfileField("Telefone", text: $office.phone, formatter: DoctorProfileInput.phone,
                    issue: DoctorProfileInput.phoneIssue(office.phone)).frame(maxWidth: 220)
            }
            PostalAddressFields(address: $office.postal, search: postalCodeSearch, allowed: allowed)
        }
    }
}

public enum DoctorProfileInput {
    public static let states = Set("AC AL AP AM BA CE DF ES GO MA MT MS MG PA PB PR PE PI RJ RN RS RO RR SC SP SE TO".split(separator: " ").map(String.init))
    public static func cep(_ value: String) -> String {
        let digits = String(PatientInputText.asciiDigits(value).prefix(8))
        return digits.count > 5 ? String(digits.prefix(5)) + "-" + digits.dropFirst(5) : digits
    }
    public static func phone(_ value: String) -> String {
        if value.hasPrefix("+"), !value.hasPrefix("+55") { return value }
        let digits = value.hasPrefix("+55") ? String(PatientInputText.asciiDigits(value).dropFirst(2)) : value
        return PatientInputText.brazilianPhone(digits)
    }
    public static func crm(_ value: String) -> String {
        let upper = value.uppercased()
        let parts = upper.replacingOccurrences(of: "CRM", with: "").split(whereSeparator: { $0 == "/" || $0.isWhitespace }).map(String.init)
        guard parts.count == 2, parts[0].allSatisfy(\.isNumber), states.contains(parts[1]) else { return upper }
        return "CRM \(parts[0]) / \(parts[1])"
    }
    /// Number and UF of a registration written in any order. Text that has neither gives empty parts.
    public static func crmParts(_ value: String) -> (number: String, state: String) {
        let parts = value.uppercased().replacingOccurrences(of: "CRM", with: "").replacingOccurrences(of: ".", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return (parts.first { $0.allSatisfy { $0.isASCII && $0.isNumber } } ?? "", parts.first { $0.count <= 2 && $0.allSatisfy(\.isLetter) } ?? "")
    }
    public static func crm(number: String, state: String) -> String {
        number.isEmpty && state.isEmpty ? "" : "CRM " + [number, state].filter { !$0.isEmpty }.joined(separator: " / ")
    }
    public static func state(_ value: String) -> String { String(value.uppercased().filter(\.isLetter).prefix(2)) }
    public static func stateIssue(_ value: String) -> String? { value.isEmpty || states.contains(value) ? nil : "UF inválida" }
    public static func cpfIssue(_ value: String) -> String? {
        value.isEmpty || PatientCPF.isStructurallyValid(value) ? nil : "Confira os 11 dígitos do CPF."
    }
    public static func crmIssue(_ value: String) -> String? {
        guard !value.isEmpty else { return nil }
        let parts = crmParts(value)
        return (1...8).contains(parts.number.count) && states.contains(parts.state) ? nil : "Informe número e UF, como 12345 / SP."
    }
    public static func phoneIssue(_ value: String) -> String? {
        guard !value.isEmpty else { return nil }
        let digits = PatientInputText.asciiDigits(value)
        let validCount = value.hasPrefix("+") ? (8...15).contains(digits.count) : (10...11).contains(digits.count)
        return validCount && ContactDestination.phone(value) != nil ? nil : "Confira o telefone e o DDD."
    }
    public static func emailIssue(_ value: String) -> String? {
        guard !value.isEmpty else { return nil }
        let valid = value.range(of: #"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+$"#, options: .regularExpression) != nil
        return valid && !value.contains("..") && !value.hasPrefix(".") && !value.contains(".@") ? nil : "Informe um e-mail válido."
    }
    public static func cepIssue(_ value: String) -> String? {
        value.isEmpty || PatientInputText.asciiDigits(value).count == 8 ? nil : "O CEP deve ter 8 dígitos."
    }
    public static func issues(_ profile: DoctorProfile) -> [String] {
        [cpfIssue(profile.cpf), crmIssue(profile.registration), phoneIssue(profile.phone), emailIssue(profile.email)].compactMap { $0 }
        + profile.offices.flatMap { office in
            [cepIssue(office.postalCode), phoneIssue(office.phone), stateIssue(office.state)].compactMap { $0 }
        }
    }
}
