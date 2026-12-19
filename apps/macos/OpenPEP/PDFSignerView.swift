// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Assinador section: signs any PDF, personal documents included, with no patient. Nothing is written to the
/// record; the signed copy is saved only where the doctor chooses. The limits are those of the OpenPEP Assinador.
struct PDFSignerView: View {
    private struct Chosen: Identifiable {
        let id = UUID()
        let name: String
        let data: Data
    }
    @State private var chosen: Chosen?
    @State private var saved: URL?
    @State private var error: String?
    @State private var dropTargeted = false

    var body: some View {
        if let chosen {
            LocalDocumentSigningView(title: chosen.name, pdf: chosen.data,
                subtitle: "VIDaaS Connect ou certificado A1 do Keychain · nada é gravado no prontuário",
                retryTitle: "Baixar PDF assinado…",
                onSigned: { signed in saved = try Self.download(signed, originalName: chosen.name) },
                onClose: { self.chosen = nil })
            .id(chosen.id)
        } else {
            VStack(alignment: .leading, spacing: 18) {
                Text("Assinador").font(.largeTitle.weight(.semibold))
                Text("Assine qualquer PDF, inclusive documentos pessoais, com VIDaaS Connect ou certificado A1 do Keychain. Nada é ligado a um paciente nem gravado no prontuário: no fim, o PDF assinado é baixado para a pasta que você escolher.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 12) {
                    Image(systemName: "signature").font(.system(size: 40)).foregroundStyle(.secondary)
                    Button("Escolher PDF…", action: choose).buttonStyle(.borderedProminent)
                    Text("ou arraste um PDF para cá · até 20 MB e 50 páginas, sem senha").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
                .background(RoundedRectangle(cornerRadius: 12).strokeBorder(dropTargeted ? Color.accentColor : .secondary.opacity(0.35),
                    style: StrokeStyle(lineWidth: 2, dash: [6])))
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first else { return false }
                    open(url)
                    return true
                } isTargeted: { dropTargeted = $0 }
                if let saved {
                    HStack {
                        Label("PDF assinado salvo: " + saved.lastPathComponent, systemImage: "checkmark.seal")
                        Button("Mostrar no Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
                Spacer()
            }
            .padding(32).frame(maxWidth: 820, alignment: .leading)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Assinar PDF"
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    private func open(_ url: URL) {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= LoosePDFSigning.maximumBytes else { throw LocalSignerError.message("Escolha um PDF de até 20 MB.") }
            let data = try Data(contentsOf: url)
            if let refusal = LoosePDFSigning.refusal(for: data) { throw LocalSignerError.message(refusal) }
            error = nil; saved = nil
            chosen = Chosen(name: url.lastPathComponent, data: data)
        } catch { self.error = error.localizedDescription }
    }

    /// Asks where to save the signed copy, Downloads first. Cancelling keeps the copy in the signing view.
    @MainActor static func download(_ signed: Data, originalName: String) throws -> URL {
        let panel = NSSavePanel()
        panel.title = "Baixar PDF assinado"
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = SignedPDFStaging.signedName(for: originalName)
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { throw LocalSignerError.message("O PDF assinado ainda não foi baixado.") }
        try signed.write(to: url, options: .atomic)
        return url
    }
}
