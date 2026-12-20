// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The certificate that signs documents, named by the SHA-256 of the certificate and its source. Neither the key
/// nor the certificate is kept: the key stays with VIDaaS Connect or the keychain, and every signature is confirmed.
struct SigningCertificateChoice: Codable, Equatable, Sendable {
    let id: String
    let vidaas: Bool
    let name: String
    var source: LocalPDFSigner.Source { vidaas ? .vidaas : .keychain }
    var label: String { certificateName(name) + (vidaas ? " · VIDaaS" : " · A1 do Keychain") }

    init(id: String, vidaas: Bool, name: String) { self.id = id; self.vidaas = vidaas; self.name = name }
    init(_ certificate: DocumentCertificate) {
        // ICP-Brasil names end with the CPF: only the name is kept.
        self.init(id: certificate.id, vidaas: certificate.source == .vidaas, name: certificateName(certificate.identity.name))
    }
}

/// The certificate is asked at the first signature and kept for the session: until the app quits, or the screen
/// locks or the Mac sleeps, as the app's authentication session. It can also be kept in Ajustes as the preferred
/// one. One that stops answering, such as an ended VIDaaS session or a removed or expired A1, is asked again.
@MainActor final class SigningCertificateMemory {
    static let shared = SigningCertificateMemory()
    static let preferredKey = "documentSigning.preferredCertificate"
    private let defaults: UserDefaults
    private(set) var session: SigningCertificateChoice?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var preferred: SigningCertificateChoice? {
        get { defaults.data(forKey: Self.preferredKey).flatMap { try? JSONDecoder().decode(SigningCertificateChoice.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Self.preferredKey) }
            else { defaults.removeObject(forKey: Self.preferredKey) }
        }
    }
    static let includesTimeKey = "documentSigning.assinadorIncludesTime"
    /// The Assinador's signatures carry this Mac's date and time (CMS signing time, the PDF's /M and the stamp line). On by default,
    /// as in the OpenPEP Assinador; the record's documents are signed without it.
    var includesTime: Bool {
        get { defaults.object(forKey: Self.includesTimeKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.includesTimeKey) }
    }
    /// The session's choice first, then the preferred one.
    var current: SigningCertificateChoice? { session ?? preferred }

    func use(_ choice: SigningCertificateChoice, asPreferred: Bool = false) {
        session = choice
        if asPreferred { preferred = choice }
    }
    func endSession() { session = nil }
    /// The certificate did not answer: the session forgets it. A preferred one stays in Ajustes and is tried
    /// again next time, for instance once VIDaaS Connect is authenticated again.
    func didNotAnswer(_ choice: SigningCertificateChoice) {
        if session == choice { session = nil }
    }
}

extension DocumentCertificate {
    /// The remembered certificate, looked up again in its source, with the ICP-Brasil chain checked again. A keychain
    /// certificate whose chain no longer checks, such as an expired A1, is not used.
    static func resolve(_ choice: SigningCertificateChoice, anchors: ICPBrasil.Anchors) async throws -> DocumentCertificate {
        try await Task.detached(priority: .userInitiated) {
            let identity = try LocalPDFSigner.current(choice.id, from: choice.source)
            let chain = LocalPDFSigner.chain(of: identity.certificate)
            let certificate = DocumentCertificate(identity: identity, source: choice.source,
                icp: ICPBrasil.chains(identity.certificate, extra: Array(chain.dropFirst()), anchors: anchors))
            guard certificate.source == .vidaas || certificate.icp else {
                throw LocalSignerError.message("O certificado A1 escolhido não passa mais na conferência ICP-Brasil, por exemplo por ter vencido.")
            }
            return certificate
        }.value
    }

    var chainNote: String {
        icp ? "Cadeia ICP-Brasil conferida neste computador, sem consulta de revogação."
            : "A cadeia deste certificado não chegou a uma AC Raiz da ICP-Brasil embutida no OpenPEP."
    }
}

/// Lists the certificates of VIDaaS Connect and of this Mac's keychain and returns the one chosen.
struct SigningCertificatePicker: View {
    /// From Ajustes the choice is always the preferred one.
    var settingPreferred = false
    let onChoose: (DocumentCertificate, Bool) -> Void
    let onCancel: () -> Void
    @State private var certificates: [DocumentCertificate] = []
    @State private var selected = ""
    @State private var asPreferred = false
    @State private var loading = false
    @State private var notes: [String] = []

    private var choice: DocumentCertificate? { certificates.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(settingPreferred ? "Certificado preferido" : "Certificado para assinar").font(.title2)
            Text(settingPreferred ? "Usado sem perguntar a cada sessão; na hora de assinar ainda dá para trocar."
                : "VIDaaS Connect ou certificado A1 do Keychain. A escolha vale até fechar o OpenPEP ou bloquear a tela.")
                .foregroundStyle(.secondary)
            if loading { ProgressView("Consultando os certificados…").controlSize(.small) }
            Picker("Certificado", selection: $selected) {
                ForEach(certificates) { certificate in
                    Text(SigningCertificateChoice(certificate).label).tag(certificate.id)
                }
            }
            .pickerStyle(.radioGroup).labelsHidden()
            .disabled(loading)
            if let choice { Text(choice.chainNote).font(.callout).foregroundStyle(.secondary) }
            ForEach(notes, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
            if !settingPreferred {
                Toggle("Usar sempre este certificado (fica em Ajustes › Dados do médico)", isOn: $asPreferred)
            }
            HStack {
                Button("Consultar de novo") { load() }.disabled(loading)
                Spacer()
                Button("Cancelar", action: onCancel).keyboardShortcut(.cancelAction)
                Button(settingPreferred ? "Usar como preferido" : "Usar este certificado") {
                    if let choice { onChoose(choice, settingPreferred || asPreferred) }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(loading || choice == nil)
            }
        }
        .padding(24).frame(width: 520)
        .task { load() }
    }

    /// Each source is read on its own, so a keychain that cannot be read never hides VIDaaS.
    private func load() {
        guard !loading else { return }
        loading = true
        Task { @MainActor in
            defer { loading = false }
            var found: [DocumentCertificate] = []
            var notes: [String] = []
            do {
                let anchors = try DocumentCertificate.anchors()
                for source in [LocalPDFSigner.Source.vidaas, .keychain] {
                    do {
                        let listed = try await DocumentCertificate.list(source, anchors: anchors)
                        if listed.isEmpty {
                            notes.append(source == .vidaas ? "Nenhum certificado VIDaaS disponível. Abra e autentique o VIDaaS Connect e consulte de novo."
                                : "Nenhum certificado ICP-Brasil com chave no Keychain deste Mac.")
                        }
                        found += listed
                    } catch { notes.append(error.localizedDescription) }
                }
            } catch { notes.append(error.localizedDescription) }
            certificates = found
            self.notes = notes
            let remembered = SigningCertificateMemory.shared.current?.id
            selected = found.first { $0.id == remembered }?.id ?? found.first?.id ?? ""
        }
    }
}

/// Ajustes › Dados do médico: the certificate used without asking, until it stops answering.
struct PreferredCertificateSettings: View {
    @State private var preferred = SigningCertificateMemory.shared.preferred
    @State private var picking = false
    @State private var includesTime = SigningCertificateMemory.shared.includesTime

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                Text("Certificado digital").font(.headline)
                Text(preferred.map { "Preferido: " + $0.label } ?? "Nenhum preferido: o certificado é pedido na primeira assinatura de cada sessão.")
                HStack {
                    Button(preferred == nil ? "Escolher preferido…" : "Trocar preferido…") { picking = true }
                    if preferred != nil {
                        Button("Esquecer preferido") {
                            SigningCertificateMemory.shared.preferred = nil
                            preferred = nil
                        }
                    }
                }
                Text("Fica guardada neste Mac só a identificação do certificado. Cada assinatura continua sendo confirmada, e o VIDaaS ou o macOS podem pedir autorização.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Toggle("Incluir data e hora nas assinaturas do Assinador", isOn: $includesTime)
                    .onChange(of: includesTime) { _, on in SigningCertificateMemory.shared.includesTime = on }
                Text("Usa o relógio deste Mac: fica gravada na assinatura e aparece no selo, como “em 16/12/2026 às 09:00 (UTC-3)”. "
                     + "É a hora declarada por quem assina, não um carimbo do tempo de uma autoridade certificadora. "
                     + "Vale para o Assinador da barra lateral; os documentos do prontuário seguem como antes.")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .sheet(isPresented: $picking) {
            SigningCertificatePicker(settingPreferred: true, onChoose: { chosen, _ in
                SigningCertificateMemory.shared.use(SigningCertificateChoice(chosen), asPreferred: true)
                preferred = SigningCertificateMemory.shared.preferred
                picking = false
            }, onCancel: { picking = false })
        }
    }
}
