// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import PDFKit
import SwiftUI

/// One reviewed document, one explicit certificate operation. The caller archives exact bytes: a document the
/// app prepared, or a loose PDF of the patient that is then imported. Without placement the signature is invisible, as prepared by the PDF renderer; a click on the preview places a
/// visible stamp (with the ICP-Brasil mark when the chain was checked), prepared as in the OpenPEP Assinador.
struct LocalDocumentSigningView: View {
    let title: String
    let pdf: Data
    let onSigned: (Data) async throws -> Void
    let onClose: () -> Void

    init(title: String, pdf: Data, onSigned: @escaping (Data) async throws -> Void, onClose: @escaping () -> Void) {
        self.title = title; self.pdf = pdf; self.onSigned = onSigned; self.onClose = onClose
    }

    /// A document prepared by the app keeps its source text and authorship next to the signed bytes.
    init(document: PreparedClinicalDocument, onSigned: @escaping (PreparedClinicalDocument) async throws -> Void, onClose: @escaping () -> Void) {
        self.init(title: document.title, pdf: document.data, onSigned: { data in
            try await onSigned(PreparedClinicalDocument(title: document.title, data: data, sourceText: document.sourceText,
                professional: document.professional, doctorIdentity: document.doctorIdentity, createdAt: document.createdAt))
        }, onClose: onClose)
    }
    @State private var renderer = CockpitPDFRenderer()
    @State private var pdfView = PlacementView()
    @State private var stampPreparer: PDFPreparer?
    /// The renderer's invisible signature field, kept to go back to it.
    @State private var invisible: LocalPDFSignaturePreparation?
    @State private var preparation: LocalPDFSignaturePreparation?
    @State private var stamped = false
    @State private var placing = false
    @State private var certificates: [DocumentCertificate] = []
    @State private var anchors: ICPBrasil.Anchors?
    @State private var chainNote: String?
    @State private var selected = ""
    @State private var signed: Data?
    @State private var confirming = false
    @State private var busy = false
    @State private var confirmsDiscard = false
    @State private var hint: String?
    @State private var error: String?
    private var choice: DocumentCertificate? { certificates.first { $0.id == selected } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Assinar · " + title).font(.title2); Spacer(); Button("Fechar") { if signed == nil { onClose() } else { confirmsDiscard = true } }.disabled(busy) }
            Text("Ensaio sintético · VIDaaS Connect ou certificado A1 do Keychain").foregroundStyle(.secondary)
            PDFHost(view: pdfView).frame(minHeight: 420)
            Picker("Certificado", selection: $selected) {
                Text("Selecionar certificado").tag("")
                ForEach(certificates) { Text($0.label).tag($0.id) }
            }.disabled(busy || placing || signed != nil)
            if let chainNote { Text(chainNote).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Button("Consultar VIDaaS Connect") { list(.vidaas) }.disabled(busy || placing || signed != nil)
                Button("Usar certificado do Keychain") { list(.keychain) }.disabled(busy || placing || signed != nil)
                Spacer()
                Button(placing ? "Cancelar posicionamento" : "Posicionar assinatura") { togglePlacing() }
                    .disabled(busy || choice == nil || stampPreparer == nil || invisible == nil || signed != nil)
                if stamped { Button("Sem marca visual") { resetStamp() }.disabled(busy || signed != nil) }
            }
            HStack {
                if let hint { Text(hint).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(signed == nil ? "Assinar…" : "Tentar guardar PDF") {
                    if signed == nil { confirming = true } else { save() }
                }.buttonStyle(.borderedProminent).disabled(busy || placing || preparation == nil || selected.isEmpty)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.padding(24).frame(minWidth: 600, idealWidth: 800, minHeight: 700)
        .interactiveDismissDisabled(busy || signed != nil)
        .task {
            pdfView.autoScales = true
            pdfView.displayMode = .singlePageContinuous
            pdfView.document = PDFDocument(data: pdf)
            stampPreparer = try? DocumentStamp.preparer()
            do {
                anchors = try DocumentCertificate.anchors()
                let prepared = try await renderer.prepareSignature(pdf)
                invisible = prepared
                preparation = prepared
                // The preview shows the exact bytes "Assinar" signs: the renderer's copy with the signature field.
                show(prepared.pdf)
                hint = "Sem posicionamento, a assinatura não aparece na página."
                list(.vidaas)
            } catch { self.error = error.localizedDescription }
        }
        .onDisappear { pdfView.stopPlacing(); pdfView.clearPlaced() }
        .confirmationDialog("Fechar sem guardar o PDF assinado?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Descartar esta cópia", role: .destructive, action: onClose)
        } message: { Text("A guarda não foi concluída. Fechar descarta esta cópia da assinatura; você pode continuar e tentar guardar novamente.") }
        .confirmationDialog("Assinar o PDF exibido com o certificado selecionado?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Confirmar assinatura") { sign() }
        } message: { Text("O VIDaaS ou o macOS podem solicitar autorização. A operação não será repetida automaticamente.") }
        .onChange(of: selected) {
            chainNote = note(for: choice)
            // The stamp carries the certificate's name and mark: another certificate needs a new placement.
            if stamped { resetStamp() }
        }
    }
    private func show(_ data: Data) { pdfView.replaceKeepingPosition(PDFDocument(data: data)) }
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
                chainNote = note(for: choice)
            } catch { self.error = error.localizedDescription }
        }
    }
    private func note(for certificate: DocumentCertificate?) -> String? {
        guard let certificate else { return nil }
        return certificate.icp ? "Cadeia ICP-Brasil conferida neste computador, sem consulta de revogação."
            : "A cadeia deste certificado não chegou a uma AC Raiz da ICP-Brasil embutida no OpenPEP."
    }
    // MARK: Visible stamp
    private func togglePlacing() {
        if placing { pdfView.stopPlacing(); placing = false; hint = "Posicionamento cancelado."; return }
        guard let choice else { return }
        resetStamp()
        placing = true; error = nil
        hint = "Leve a caixa até o local da assinatura, rolando o documento se precisar, e clique para fixar. Esc cancela."
        pdfView.startPlacing(size: DocumentStamp.size, name: certificateName(choice.identity.name), brand: DocumentStamp.brand(choice.source),
            time: nil, logo: DocumentStamp.logo(icp: choice.icp), icp: choice.icp,
            onPlace: { place($0) }, onCancel: { placing = false; hint = "Posicionamento cancelado." })
    }
    private func place(_ placement: PlacementView.Placement) {
        placing = false
        guard let choice, let stampPreparer else { return }
        let appearance = PDFPreparer.Appearance(page: placement.page, x: placement.x, y: placement.y, width: placement.width,
            height: placement.height, name: choice.identity.name, icp: choice.icp, brand: DocumentStamp.brand(choice.source))
        busy = true; preparation = nil; hint = "Preparando a prévia…"
        Task { @MainActor in
            defer { busy = false }
            do {
                let prepared = try await stampPreparer.prepare(pdf, appearance: appearance)
                preparation = try LocalPDFSignaturePreparation(pdf: prepared.pdf, byteRange: prepared.range)
                stamped = true
                show(prepared.pdf)
                pdfView.allowDragging(placement, onGrab: { grab() }, onMove: { place($0) })
                hint = "Assinatura posicionada. Para mudar o local, arraste-a."
            } catch {
                self.error = error.localizedDescription
                resetStamp()
            }
        }
    }
    /// The stamp was picked up in the preview: the document without it, in the same spot, until it is dropped.
    private func grab() -> Bool {
        guard !busy, signed == nil else { return false }
        preparation = nil
        show(pdf)
        hint = "Solte a assinatura no novo local."
        return true
    }
    private func resetStamp() {
        if placing { pdfView.stopPlacing(); placing = false }
        pdfView.clearPlaced()
        if stamped || preparation == nil { show(invisible?.pdf ?? pdf) }
        stamped = false
        preparation = invisible
        hint = invisible == nil ? nil : "Sem posicionamento, a assinatura não aparece na página."
    }
    // MARK: Signing
    private func sign() {
        guard let preparation, let choice else { return }
        busy = true; error = nil
        let (id, source) = (choice.id, choice.source)
        Task { @MainActor in
            do {
                // Looked up again right before signing, so a token session that changed since the list is not used.
                let identity = try await Task.detached(priority: .userInitiated) { try LocalPDFSigner.current(id, from: source) }.value
                let data = try await Task.detached(priority: .userInitiated) { try LocalPDFSigner.sign(preparation, with: identity) }.value
                try LocalPDFSigner.verifyPDF(data, certificate: identity.certificate)
                signed = data
                pdfView.clearPlaced()
                show(data)
                hint = nil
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
