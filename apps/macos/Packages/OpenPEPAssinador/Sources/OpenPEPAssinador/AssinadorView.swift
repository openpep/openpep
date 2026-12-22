// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// The Assinador section: signs any PDF, personal documents included. The whole area takes a dropped PDF, then the
/// document fills it with one bar below. The signed copy is saved only where the person chooses; what else an app does
/// with it, such as sending, is that app's.
public struct AssinadorView: View {
    private struct Chosen: Identifiable {
        let id = UUID()
        let name: String
        let data: Data
        let folder: URL?
    }
    /// The signed copy saved last.
    public struct Saved {
        public let file: URL, name: String, data: Data
    }
    @State private var chosen: Chosen?
    @State private var error: String?
    @State private var dropping = false
    @State private var saved: Saved?
    private let note: String
    private let onOpened: () -> Void
    private let onSend: ((Saved) -> Void)?
    private let incoming: Binding<URL?>
    /// An incoming PDF for the document on screen, which asks first about an unsaved signed copy.
    @State private var requested: URL?
    private var memory = SigningCertificateMemory.shared

    /// `incoming`: a PDF the system asked the app to open. `onOpened`: another PDF took the place of the one on screen. Without `onSend` there is no "Enviar…".
    public init(note: String, incoming: Binding<URL?> = .constant(nil), onOpened: @escaping () -> Void = {}, onSend: ((Saved) -> Void)? = nil) {
        self.note = note; self.incoming = incoming; self.onOpened = onOpened; self.onSend = onSend
    }
    /// Starts with a PDF open, as if it had been dropped, with its own certificate memory: for hosting tests.
    public init(note: String, previewName: String, previewPDF: Data, memory: SigningCertificateMemory, onSend: ((Saved) -> Void)? = nil) {
        self.init(note: note, onSend: onSend)
        _chosen = State(initialValue: Chosen(name: previewName, data: previewPDF, folder: nil))
        self.memory = memory
    }

    public var body: some View {
        Group {
            if let chosen { workspace(chosen).id(chosen.id) } else { welcome }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: chosen?.id) { _, _ in saved = nil; onOpened() }
        .onChange(of: incoming.wrappedValue, initial: true) { _, url in
            guard let url else { return }
            incoming.wrappedValue = nil
            if chosen == nil { open(url) } else { requested = url }
        }
    }

    private func workspace(_ chosen: Chosen) -> LocalDocumentSigningView {
        var view = LocalDocumentSigningView(title: chosen.name, pdf: chosen.data, layout: .workspace,
            prepareInvisible: { try await DocumentStamp.prepare($0, appearance: nil, dated: false, with: DocumentStamp.preparer()) },
            onSigned: { saved = Saved(file: try Self.download($0, originalName: chosen.name, folder: chosen.folder), name: chosen.name, data: $0) },
            onClose: { self.chosen = nil }, onAnother: choose)
        view.memory = memory
        view.onOpen = open
        view.requested = $requested
        if let onSend { view.onSend = { if let saved { onSend(saved) } } }
        return view
    }

    /// The whole area is the drop target; the steps appear once a PDF is open.
    private var welcome: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.badge.arrow.up").font(.system(size: 52, weight: .light)).foregroundStyle(.secondary)
            Text("Arraste um PDF para cá").font(.title2.weight(.semibold))
            Text(note)
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button("Escolher arquivo…", action: choose).controlSize(.large).padding(.top, 4)
            Text("Até 20 MB e 50 páginas, sem senha. PDFs já assinados não são aceitos.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380).padding(.top, 6)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(dropping ? Color.accentColor : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .background(RoundedRectangle(cornerRadius: 18).fill(dropping ? Color.accentColor.opacity(0.08) : .clear))
                .padding(24)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.pathExtension.lowercased() == "pdf" else { return false }
            open(url)
            return true
        } isTargeted: { dropping = $0 }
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
            guard size <= LoosePDF.maximumBytes else { throw LocalSignerError.message("Escolha um PDF de até 20 MB.") }
            let data = try Data(contentsOf: url)
            if let refusal = LoosePDF.refusal(for: data) { throw LocalSignerError.message(refusal) }
            error = nil
            chosen = Chosen(name: url.lastPathComponent, data: data, folder: AssinadorResources.standalone ? url.deletingLastPathComponent() : nil)
        } catch {
            // A refused file replaces nothing: the open document, if any, stays.
            if chosen == nil { self.error = error.localizedDescription }
            else { NSAlert(error: error).runModal() }
        }
    }

    /// Asks where to save the signed copy: Downloads first or, in the OpenPEP Assinador, beside the original. Cancelling keeps the copy on screen to save later.
    @MainActor static func download(_ signed: Data, originalName: String, folder: URL?) throws -> URL {
        let panel = NSSavePanel()
        panel.title = "Salvar PDF assinado"
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = LoosePDF.signedName(for: originalName)
        panel.directoryURL = folder ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { throw LocalSignerError.message("Salve quando quiser.") }
        try signed.write(to: url, options: .atomic)
        return url
    }
}
