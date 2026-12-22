// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// The certificate that signs documents, named by the SHA-256 of the certificate and its source. Neither the key
/// nor the certificate is kept: the key stays with VIDaaS Connect or the keychain, and every signature is confirmed.
public struct SigningCertificateChoice: Codable, Equatable, Sendable {
    public let id: String
    public let vidaas: Bool
    public let name: String
    public var source: LocalPDFSigner.Source { vidaas ? .vidaas : .keychain }
    public var label: String { certificateName(name) + (vidaas ? " · VIDaaS" : " · A1 do Keychain") }

    public init(id: String, vidaas: Bool, name: String) { self.id = id; self.vidaas = vidaas; self.name = name }
    public init(_ certificate: DocumentCertificate) {
        // ICP-Brasil names end with the CPF: only the name is kept.
        self.init(id: certificate.id, vidaas: certificate.source == .vidaas, name: certificateName(certificate.identity.name))
    }
}

/// The certificate is asked at the first signature and kept for the session: until the app quits, or the screen
/// locks or the Mac sleeps, as the app's authentication session. It can also be kept in Ajustes as the preferred
/// one. One that stops answering, such as an ended VIDaaS session or a removed or expired A1, is asked again.
@MainActor public final class SigningCertificateMemory {
    public static let shared: SigningCertificateMemory = {
        let memory = SigningCertificateMemory()
        if AssinadorResources.standalone { memory.importEarlierPreferences() }
        memory.endWithTheMacSession()
        return memory
    }()
    public static let preferredKey = "documentSigning.preferredCertificate"
    private let defaults: UserDefaults
    public private(set) var session: SigningCertificateChoice?

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var preferred: SigningCertificateChoice? {
        get { defaults.data(forKey: Self.preferredKey).flatMap { try? JSONDecoder().decode(SigningCertificateChoice.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Self.preferredKey) }
            else { defaults.removeObject(forKey: Self.preferredKey) }
        }
    }
    public static let includesTimeKey = "documentSigning.assinadorIncludesTime"
    public static let stampSizeKey = "documentSigning.assinadorStampSize"
    /// The OpenPEP Assinador's stamp widths, in points.
    public static let stampSizes: [(String, CGFloat)] = [("Pequena", 140), ("Média", 180), ("Grande", 230)]
    /// Width of the Assinador's stamp; Pequena, as in the OpenPEP Assinador, until another is chosen.
    public var stampSize: CGFloat {
        get {
            let saved = CGFloat(defaults.double(forKey: Self.stampSizeKey))
            return Self.stampSizes.contains { $0.1 == saved } ? saved : 140
        }
        set { defaults.set(Double(newValue), forKey: Self.stampSizeKey) }
    }
    /// The Assinador's signatures carry this Mac's date and time (CMS signing time, the PDF's /M and the stamp line). On by default,
    /// as in the OpenPEP Assinador; the record's documents are signed without it.
    public var includesTime: Bool {
        get { defaults.object(forKey: Self.includesTimeKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.includesTimeKey) }
    }
    /// The session's choice first, then the preferred one.
    public var current: SigningCertificateChoice? { session ?? preferred }

    public func use(_ choice: SigningCertificateChoice, asPreferred: Bool = false) {
        session = choice
        if asPreferred { preferred = choice }
    }
    public func endSession() { session = nil }
    private func endWithTheMacSession() {
        let workspace = NSWorkspace.shared.notificationCenter, system = DistributedNotificationCenter.default()
        for (center, name) in [(workspace, NSWorkspace.sessionDidResignActiveNotification), (workspace, NSWorkspace.willSleepNotification),
                               (system, Notification.Name("com.apple.screenIsLocked")), (system, Notification.Name("com.apple.screensaver.didstart"))] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.endSession() } }
        }
    }
    /// What the OpenPEP Assinador up to 0.1.1 kept, read once. The old values stay, for whoever goes back to it.
    public func importEarlierPreferences() {
        struct Earlier: Decodable { let id: String, source: String, name: String }
        func take(_ old: String, _ new: String, _ value: (Any) -> Any?) {
            guard defaults.object(forKey: new) == nil, let found = defaults.object(forKey: old).flatMap(value) else { return }
            defaults.set(found, forKey: new)
        }
        let done = "documentSigning.importedEarlierPreferences"
        guard !defaults.bool(forKey: done) else { return }
        take("certificadoPadrao", Self.preferredKey) { value in
            (value as? Data).flatMap { try? JSONDecoder().decode(Earlier.self, from: $0) }
                .flatMap { try? JSONEncoder().encode(SigningCertificateChoice(id: $0.id, vidaas: $0.source == "vidaas", name: $0.name)) }
        }
        take("tamanhoPadrao", Self.stampSizeKey) { $0 as? Double }
        take("dataHoraNaAssinatura", Self.includesTimeKey) { $0 as? Bool }
        defaults.set(true, forKey: done)
    }
    /// Which listed certificate starts selected: the remembered one or, when it is missing, none, so another holder is
    /// never selected in its place. Without a remembered one, the first.
    public nonisolated static func preselected(remembered: String?, listed: [String]) -> String? {
        if let remembered { return listed.contains(remembered) ? remembered : nil }
        return listed.first
    }
    /// The certificate did not answer: the session forgets it. A preferred one stays in Ajustes and is tried
    /// again next time, for instance once VIDaaS Connect is authenticated again.
    public func didNotAnswer(_ choice: SigningCertificateChoice) {
        if session == choice { session = nil }
    }
}

extension DocumentCertificate {
    /// The remembered certificate, looked up again in its source, with the ICP-Brasil chain checked again. A keychain
    /// certificate whose chain no longer checks, such as an expired A1, is not used.
    public static func resolve(_ choice: SigningCertificateChoice, anchors: ICPBrasil.Anchors) async throws -> DocumentCertificate {
        try await Task.detached(priority: .userInitiated) {
            let identity = try LocalPDFSigner.current(choice.id, from: choice.source)
            let chain = LocalPDFSigner.chain(of: identity.certificate)
            let certificate = DocumentCertificate(identity: identity, source: choice.source,
                icp: ICPBrasil.chains(identity.certificate, extra: Array(chain.dropFirst()), anchors: anchors))
            guard certificate.source == .vidaas && !AssinadorResources.standalone || certificate.icp else {
                throw LocalSignerError.message("O certificado " + (certificate.source == .vidaas ? "" : "A1 ") + "escolhido não passa mais na conferência ICP-Brasil, por exemplo por ter vencido.")
            }
            return certificate
        }.value
    }

    public var chainNote: String {
        icp ? "Cadeia ICP-Brasil conferida neste computador, sem consulta de revogação."
            : "A cadeia deste certificado não chegou a uma AC Raiz da ICP-Brasil embutida no \(AssinadorResources.appName)."
    }
}

/// Lists the certificates of VIDaaS Connect and of this Mac's keychain and returns the one chosen.
/// As in the OpenPEP Assinador, each source shows up as soon as it answers, the keychain first: the keychain answers
/// at once, while asking the tokens waits on VIDaaS Connect, which can hold it for half a minute when open but not answering.
public struct SigningCertificatePicker: View {
    /// From Ajustes the choice is always the preferred one.
    public var settingPreferred = false
    public let onChoose: (DocumentCertificate, Bool) -> Void
    public let onCancel: () -> Void
    @State private var found: [LocalPDFSigner.Source: [DocumentCertificate]] = [:]
    @State private var notes: [LocalPDFSigner.Source: String] = [:]
    @State private var pending: Set<LocalPDFSigner.Source> = []
    @State private var anchorsIssue: String?
    @State private var selected = ""
    /// A certificate clicked on the list stays chosen when another source answers later.
    @State private var picked = false
    @State private var asPreferred = AssinadorResources.standalone && SigningCertificateMemory.shared.preferred == nil
    /// Open on first use (no preferred certificate yet), and whenever the list comes back empty.
    @State private var showHelp = SigningCertificateMemory.shared.preferred == nil

    private static let order: [LocalPDFSigner.Source] = [.keychain, .vidaas]
    private var certificates: [DocumentCertificate] { Self.order.flatMap { found[$0] ?? [] } }
    private var choice: DocumentCertificate? { certificates.first { $0.id == selected } }
    private var shownNotes: [String] {
        Self.order.filter { !pending.contains($0) }.compactMap { notes[$0] } + [anchorsIssue].compactMap { $0 }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(settingPreferred ? "Certificado preferido" : "Certificado para assinar").font(.title2)
            Text(settingPreferred ? "Usado sem perguntar a cada sessão; na hora de assinar ainda dá para trocar."
                : "VIDaaS Connect ou certificado A1 do Keychain. A escolha vale até fechar o \(AssinadorResources.appName) ou bloquear a tela.")
                .foregroundStyle(.secondary)
            if !certificates.isEmpty {
                Picker("Certificado", selection: Binding(get: { selected }, set: { selected = $0; picked = true })) {
                    ForEach(certificates) { certificate in
                        Text("\(SigningCertificateChoice(certificate).label)\n\(Text(certificate.detail).font(.caption).foregroundStyle(.secondary))").tag(certificate.id)
                    }
                }
                .pickerStyle(.radioGroup).labelsHidden()
            }
            if let choice {
                Text(choice.chainNote).font(.callout).foregroundStyle(.secondary)
                if let notice = choice.expiryNotice { Text(notice).font(.callout).foregroundStyle(.orange) }
            }
            if !pending.isEmpty {
                ProgressView(pending == [.vidaas] ? "Consultando o VIDaaS Connect…" : "Consultando os certificados…")
                    .controlSize(.small)
            }
            ForEach(shownNotes, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
            DisclosureGroup("Não encontrou o seu certificado?", isExpanded: $showHelp) { CertificateHelp().padding(.top, 6) }
                .font(.callout)
            if !settingPreferred {
                Toggle(AssinadorResources.standalone ? "Usar como padrão (não perguntar de novo)" : "Usar sempre este certificado (fica em Ajustes › Dados do médico)", isOn: $asPreferred)
            }
            HStack {
                Button("Consultar de novo") { load(Self.order) }.disabled(!pending.isEmpty)
                Spacer()
                Button("Cancelar", action: onCancel).keyboardShortcut(.cancelAction)
                Button(settingPreferred ? "Usar como preferido" : "Usar este certificado") {
                    if let choice { onChoose(choice, settingPreferred || asPreferred) }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(choice == nil)
            }
        }
        .padding(24).frame(width: 520)
        .task { load(Self.order) }
        // Back from Acesso às Chaves the list shows what was imported meanwhile. Only the keychain is read again, as it
        // answers at once; VIDaaS is asked when the sheet opens and on Consultar de novo, as the help says.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in load([.keychain]) }
    }

    public init(settingPreferred: Bool = false, onChoose: @escaping (DocumentCertificate, Bool) -> Void, onCancel: @escaping () -> Void) {
        self.settingPreferred = settingPreferred
        self.onChoose = onChoose
        self.onCancel = onCancel
    }

    /// Each source is read on its own, so a keychain that cannot be read never hides VIDaaS, and a VIDaaS Connect
    /// that does not answer never holds up the keychain.
    private func load(_ sources: [LocalPDFSigner.Source]) {
        let anchors: ICPBrasil.Anchors
        do { anchors = try DocumentCertificate.anchors(); anchorsIssue = nil }
        catch { anchorsIssue = error.localizedDescription; showHelp = true; return }
        for source in sources where !pending.contains(source) {
            pending.insert(source)
            Task { @MainActor in
                do {
                    let listed = try await DocumentCertificate.list(source, anchors: anchors)
                    found[source] = listed
                    notes[source] = listed.isEmpty
                        ? (source == .vidaas ? "Nenhum certificado VIDaaS disponível. Abra e autentique o VIDaaS Connect e consulte de novo."
                            : "Nenhum certificado ICP-Brasil com chave no Keychain deste Mac.")
                        : nil
                } catch {
                    found[source] = []
                    notes[source] = error.localizedDescription
                }
                pending.remove(source)
                select()
                if pending.isEmpty, certificates.isEmpty { showHelp = true }
            }
        }
    }

    /// A certificate clicked on the list stays chosen while it is listed; until then the remembered one is preselected
    /// as soon as its source answers; without one, the first.
    private func select() {
        let ids = Set(certificates.map(\.id))
        if picked, ids.contains(selected) { return }
        picked = false
        let first = SigningCertificateMemory.preselected(remembered: SigningCertificateMemory.shared.current?.id, listed: certificates.map(\.id))
        if let first, SigningCertificateMemory.shared.current != nil || !ids.contains(selected) { selected = first }
        else if first == nil { selected = "" }
    }
}

/// How to get a certificate onto the list, as in the OpenPEP Assinador: an A1 file goes into Acesso às Chaves;
/// VIDaaS needs the Connect open.
public struct CertificateHelp: View {
    public static let vidaasConnect = URL(string: "https://validcertificadora.com.br/pages/o-que-e-o-vidaas-connect")!
    @State private var note: String?

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Certificado A1 (arquivo .pfx ou .p12)").fontWeight(.semibold)
                Text("Importe o arquivo uma vez. O Acesso às Chaves pede a senha do arquivo e guarda o certificado neste Mac.")
                    .foregroundStyle(.secondary)
                Button("Importar certificado…") { importCertificate() }
                    .help("Abre o arquivo no Acesso às Chaves, que pede a senha e o importa para este Mac")
                if let note { Text(note).foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Certificado em nuvem VIDaaS").fontWeight(.semibold)
                Text("""
                1. Instale o VIDaaS Connect para Mac, da Valid, e entre nele com o app VIDaaS do celular.
                2. Deixe o Connect aberto enquanto assina: é por ele que o \(AssinadorResources.appName) encontra o certificado.
                3. Se o certificado não aparecer: no Connect, abra Meus certificados, clique em ⋯ no canto superior direito e escolha Recarregar certificados. Depois clique em Consultar de novo; se ainda faltar, feche e abra o OpenPEP.
                """).foregroundStyle(.secondary)
                Link("Baixar o VIDaaS Connect (site da Valid)", destination: Self.vidaasConnect)
            }
        }
        .font(.callout)
    }

    public init() {}

    /// Hands the .pfx or .p12 to Acesso às Chaves, which asks for its password and imports it into the login keychain,
    /// as a double click in the Finder would. OpenPEP reads neither the file nor the password; the list is consulted
    /// again when the person comes back.
    private func importCertificate() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pkcs12]
        panel.allowsMultipleSelection = false
        panel.message = "Escolha o arquivo .pfx ou .p12 do seu certificado A1. A senha do arquivo é pedida pelo Acesso às Chaves."
        panel.prompt = "Importar"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let keychainAccess = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.keychainaccess") else {
            note = "Acesso às Chaves não encontrado. Dê dois cliques no arquivo no Finder para importá-lo."; return
        }
        NSWorkspace.shared.open([url], withApplicationAt: keychainAccess, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            let text = error.localizedDescription
            Task { @MainActor in note = "O Acesso às Chaves não abriu o arquivo: \(text)" }
        }
    }
}

/// Ajustes › Dados do médico: the certificate used without asking, until it stops answering.
public struct PreferredCertificateSettings: View {
    @State private var preferred = SigningCertificateMemory.shared.preferred
    @State private var picking = false
    @State private var includesTime = SigningCertificateMemory.shared.includesTime
    @State private var stampSize = SigningCertificateMemory.shared.stampSize

    private var standalone: Bool { AssinadorResources.standalone }

    public var body: some View {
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
                Picker(standalone ? "Tamanho do selo" : "Tamanho do selo no Assinador", selection: $stampSize) {
                    ForEach(SigningCertificateMemory.stampSizes, id: \.1) { Text($0.0).tag($0.1) }
                }
                .pickerStyle(.segmented)
                .onChange(of: stampSize) { _, size in SigningCertificateMemory.shared.stampSize = size }
                Toggle(standalone ? "Incluir data e hora na assinatura" : "Incluir data e hora nas assinaturas do Assinador", isOn: $includesTime)
                    .onChange(of: includesTime) { _, on in SigningCertificateMemory.shared.includesTime = on }
                Text("Usa o relógio deste Mac: fica gravada na assinatura e aparece no selo, como “em 16/12/2026 às 09:00 (UTC-3)”. "
                     + "É a hora declarada por quem assina, não um carimbo do tempo de uma autoridade certificadora. "
                     + (standalone ? "" : "Vale para o Assinador da barra lateral; os outros documentos seguem como antes."))
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .onAppear { preferred = SigningCertificateMemory.shared.preferred; stampSize = SigningCertificateMemory.shared.stampSize }
        .sheet(isPresented: $picking) {
            SigningCertificatePicker(settingPreferred: true, onChoose: { chosen, _ in
                SigningCertificateMemory.shared.use(SigningCertificateChoice(chosen), asPreferred: true)
                preferred = SigningCertificateMemory.shared.preferred
                picking = false
            }, onCancel: { picking = false })
        }
    }

    public init() {}
}
