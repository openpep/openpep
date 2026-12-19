// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// One reviewed document, one explicit certificate operation. The caller archives exact bytes.
struct LocalDocumentSigningView: View {
    let document: PreparedClinicalDocument
    let onSigned: (PreparedClinicalDocument) async throws -> Void
    let onClose: () -> Void
    @State private var renderer = CockpitPDFRenderer()
    @State private var preparation: LocalPDFSignaturePreparation?
    @State private var certificates: [DocumentCertificate] = []
    @State private var anchors: ICPBrasil.Anchors?
    @State private var chainNote: String?
    @State private var selected = ""
    @State private var signed: PreparedClinicalDocument?
    @State private var confirming = false
    @State private var busy = false
    @State private var confirmsDiscard = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Assinar · " + document.title).font(.title2); Spacer(); Button("Fechar") { if signed == nil { onClose() } else { confirmsDiscard = true } }.disabled(busy) }
            Text("Ensaio sintético · VIDaaS Connect ou certificado A1 do Keychain").foregroundStyle(.secondary)
            ClinicalPDFPreview(data: signed?.data ?? preparation?.pdf ?? document.data)
                .id(SNCRRegistry.hash(signed?.data ?? preparation?.pdf ?? document.data)).frame(minHeight: 420)
            Picker("Certificado", selection: $selected) {
                Text("Selecionar certificado").tag("")
                ForEach(certificates) { Text($0.label).tag($0.id) }
            }.disabled(busy || signed != nil)
            if let chainNote { Text(chainNote).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Button("Consultar VIDaaS Connect") { list(.vidaas) }.disabled(busy || signed != nil)
                Button("Usar certificado do Keychain") { list(.keychain) }.disabled(busy || signed != nil)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(signed == nil ? "Assinar…" : "Tentar guardar PDF") {
                    if signed == nil { confirming = true } else { save() }
                }.buttonStyle(.borderedProminent).disabled(busy || preparation == nil || selected.isEmpty)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.padding(24).frame(minWidth: 600, idealWidth: 800, minHeight: 700)
        .interactiveDismissDisabled(busy || signed != nil)
        .task {
            do { anchors = try DocumentCertificate.anchors(); preparation = try await renderer.prepareSignature(document.data); list(.vidaas) }
            catch { self.error = error.localizedDescription }
        }
        .confirmationDialog("Fechar sem guardar o PDF assinado?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Descartar esta cópia", role: .destructive, action: onClose)
        } message: { Text("A guarda não foi concluída. Fechar descarta esta cópia da assinatura; você pode continuar e tentar guardar novamente.") }
        .confirmationDialog("Assinar o PDF exibido com o certificado selecionado?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Confirmar assinatura") { sign() }
        } message: { Text("O VIDaaS ou o macOS podem solicitar autorização. A operação não será repetida automaticamente.") }
        .onChange(of: selected) { chainNote = note(for: certificates.first { $0.id == selected }) }
    }
    /// Lists one source at a time; the other source's certificates stay in the picker.
    private func list(_ source: LocalPDFSigner.Source) {
        guard let anchors, !busy else { return }
        busy = true; error = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let found = try await DocumentCertificate.list(source, anchors: anchors)
                certificates = certificates.filter { $0.source != source } + found
                if let first = found.first { selected = first.id }
                if found.isEmpty {
                    error = source == .vidaas ? "Nenhum certificado VIDaaS disponível. Abra e autentique o VIDaaS Connect."
                        : "Nenhum certificado ICP-Brasil com chave no Keychain deste Mac."
                }
                chainNote = note(for: certificates.first { $0.id == selected })
            } catch { self.error = error.localizedDescription }
        }
    }
    private func note(for certificate: DocumentCertificate?) -> String? {
        guard let certificate else { return nil }
        return certificate.icp ? "Cadeia ICP-Brasil conferida neste computador, sem consulta de revogação."
            : "A cadeia deste certificado não chegou a uma AC Raiz da ICP-Brasil embutida no OpenPEP."
    }
    private func sign() {
        guard let preparation, let choice = certificates.first(where: { $0.id == selected }) else { return }
        busy = true; error = nil
        let (id, source) = (choice.id, choice.source)
        Task { @MainActor in
            do {
                // Looked up again right before signing, so a token session that changed since the list is not used.
                let identity = try await Task.detached(priority: .userInitiated) { try LocalPDFSigner.current(id, from: source) }.value
                let data = try await Task.detached(priority: .userInitiated) { try LocalPDFSigner.sign(preparation, with: identity) }.value
                try LocalPDFSigner.verifyPDF(data, certificate: identity.certificate)
                signed = try PreparedClinicalDocument(title: document.title, data: data, sourceText: document.sourceText,
                    professional: document.professional, doctorIdentity: document.doctorIdentity, createdAt: document.createdAt)
                busy = false; save()
            } catch { self.error = error.localizedDescription; busy = false }
        }
    }
    private func save() {
        guard let signed else { return }
        busy = true; error = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await onSigned(signed); onClose() }
            catch { self.error = "O PDF assinado permanece nesta janela. Tente guardar novamente. " + error.localizedDescription }
        }
    }
}
