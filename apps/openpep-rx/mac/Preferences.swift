// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import SwiftUI

/// The certificate chosen as default on this Mac: its SHA-256 (the same id the signer lists), where it
/// lives and the holder's name without the CPF. Never a key, a password or a PDF.
struct DefaultCertificate: Codable, Equatable, Sendable {
    let id: String
    let source: String
    let name: String

    static func key(_ source: LocalPDFSigner.Source) -> String { source == .vidaas ? "vidaas" : "keychain" }
    static func label(_ source: String) -> String { source == "vidaas" ? "VIDaaS Connect" : "Keychain deste Mac" }

    /// Which listed certificate to select after querying `source`. With a default from that source, only the
    /// default, and nothing if it is missing: another holder is never selected in its place. Otherwise the first.
    static func pick(_ saved: DefaultCertificate?, source: String, listed: [String]) -> String? {
        if let saved, saved.source == source { return listed.contains(saved.id) ? saved.id : nil }
        return listed.first
    }

    /// A warning for a certificate that has expired or expires within 30 days.
    static func expiryNotice(_ notAfter: Date, now: Date = Date()) -> String? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "pt_BR")
        format.dateFormat = "dd/MM/yyyy"
        let date = format.string(from: notAfter)
        if notAfter < now { return "Este certificado venceu em \(date). Renove-o com a sua autoridade certificadora." }
        let days = Int((notAfter.timeIntervalSince(now) / 86_400).rounded(.up))
        guard days <= 30 else { return nil }
        return "Este certificado vence em \(days) \(days == 1 ? "dia" : "dias"), em \(date)."
    }
}

/// Defaults kept in the app's preferences on this Mac (UserDefaults); nothing leaves the computer.
@MainActor final class Preferences: ObservableObject {
    static let shared = Preferences(.standard)
    static let sizes: [(String, Double)] = [("Pequena", 140), ("Média", 180), ("Grande", 230)]
    private enum Keys { static let certificate = "certificadoPadrao", size = "tamanhoPadrao", time = "dataHoraNaAssinatura" }
    private let store: UserDefaults

    @Published private(set) var certificate: DefaultCertificate?
    @Published var size: Double { didSet { store.set(size, forKey: Keys.size) } }
    /// Date and time of this Mac in the signature (CMS signing time and the PDF's /M) and on the stamp. On by default.
    @Published var includeTime: Bool { didSet { store.set(includeTime, forKey: Keys.time) } }

    init(_ store: UserDefaults) {
        self.store = store
        certificate = store.data(forKey: Keys.certificate).flatMap { try? JSONDecoder().decode(DefaultCertificate.self, from: $0) }
        let saved = store.double(forKey: Keys.size)
        size = Self.sizes.contains { $0.1 == saved } ? saved : 140
        includeTime = store.object(forKey: Keys.time) as? Bool ?? true
    }

    func remember(_ certificate: DefaultCertificate) {
        self.certificate = certificate
        store.set(try? JSONEncoder().encode(certificate), forKey: Keys.certificate)
    }

    func forget() {
        certificate = nil
        store.removeObject(forKey: Keys.certificate)
    }
}

/// ⌘, : the default certificate, stamp size and date (the window itself has no size choice). Choosing another certificate happens in the main window.
struct SettingsView: View {
    @ObservedObject var preferences = Preferences.shared

    var body: some View {
        Form {
            Section("Certificado padrão") {
                if let saved = preferences.certificate {
                    LabeledContent("Titular", value: saved.name)
                    LabeledContent("Origem", value: DefaultCertificate.label(saved.source))
                    Button("Esquecer certificado padrão", role: .destructive) { preferences.forget() }
                } else {
                    Text("Nenhum. Na próxima assinatura, o app pede o certificado e oferece guardá-lo como padrão.")
                        .foregroundStyle(.secondary)
                }
                Text("Para trocar, clique em “trocar” ao lado do certificado, na janela principal. "
                     + "Fica guardado só neste Mac: o nome do titular, a origem e a impressão digital do certificado; nunca a chave ou a senha.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Assinatura visível") {
                Picker("Tamanho padrão", selection: $preferences.size) {
                    ForEach(Preferences.sizes, id: \.1) { Text($0.0).tag($0.1) }
                }
                .pickerStyle(.segmented)
            }
            Section("Data e hora") {
                Toggle("Incluir data e hora na assinatura", isOn: $preferences.includeTime)
                Text("Usa o relógio deste Mac: fica gravada na assinatura e aparece no selo, como “em 16/12/2026 às 09:00 (UTC-3)”. "
                     + "É a hora declarada por quem assina, não um carimbo do tempo de uma autoridade certificadora.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
