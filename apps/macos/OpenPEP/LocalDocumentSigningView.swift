// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import PDFKit
import SwiftUI

/// One reviewed document, one explicit certificate operation. The caller archives exact bytes: a document the
/// app prepared, or a loose PDF of the patient that is then imported. Without placement the signature is invisible, as prepared by the PDF renderer; a click on the preview places a
/// visible stamp (with the ICP-Brasil mark when the chain was checked), prepared as in the OpenPEP Assinador.
/// The certificate is the session's or the preferred one (SigningCertificateMemory), asked only when there is none
/// or it stopped answering; it can be changed here, and a placed stamp is prepared again for it in the same spot.
struct LocalDocumentSigningView: View {
    let title: String
    let pdf: Data
    var subtitle = "Ensaio sintético · VIDaaS Connect ou certificado A1 do Keychain"
    /// The button that tries again to keep the signed copy when the first attempt failed or was cancelled.
    var retryTitle = "Tentar guardar PDF"
    let onSigned: (Data) async throws -> Void
    let onClose: () -> Void

    init(title: String, pdf: Data, subtitle: String? = nil, retryTitle: String? = nil,
         onSigned: @escaping (Data) async throws -> Void, onClose: @escaping () -> Void) {
        self.title = title; self.pdf = pdf; self.onSigned = onSigned; self.onClose = onClose
        if let subtitle { self.subtitle = subtitle }
        if let retryTitle { self.retryTitle = retryTitle }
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
    /// Where the stamp is, kept to prepare it again for another certificate.
    @State private var placement: PlacementView.Placement?
    @State private var anchors: ICPBrasil.Anchors?
    @State private var certificate: DocumentCertificate?
    @State private var picking = false
    @State private var afterPicking: PendingAction?
    /// A certificate was chosen in the picker: its stamp and pending action run once the picker is gone.
    @State private var changed = false
    @State private var signed: Data?
    @State private var confirming = false
    @State private var busy = false
    @State private var confirmsDiscard = false
    @State private var hint: String?
    @State private var error: String?
    private enum PendingAction { case place, sign }
    private var memory: SigningCertificateMemory { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Assinar · " + title).font(.title2); Spacer(); Button("Fechar") { if signed == nil { onClose() } else { confirmsDiscard = true } }.disabled(busy) }
            Text(subtitle).foregroundStyle(.secondary)
            PDFHost(view: pdfView).frame(minHeight: 420)
            HStack {
                Label(certificate.map { SigningCertificateChoice($0).label } ?? "Certificado escolhido ao assinar", systemImage: "person.text.rectangle")
                    .lineLimit(1).truncationMode(.middle)
                Button(certificate == nil ? "Escolher…" : "Trocar…") { pick(then: nil) }.disabled(busy || placing || signed != nil)
                Spacer()
                Button(placing ? "Cancelar posicionamento" : "Posicionar assinatura") { togglePlacing() }
                    .disabled(busy || stampPreparer == nil || invisible == nil || signed != nil)
                if stamped { Button("Sem marca visual") { resetStamp() }.disabled(busy || signed != nil) }
            }
            if let certificate { Text(certificate.chainNote).font(.callout).foregroundStyle(.secondary) }
            HStack {
                if let hint { Text(hint).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(signed == nil ? "Assinar…" : retryTitle) {
                    if signed == nil { requestSignature() } else { save() }
                }.buttonStyle(.borderedProminent).disabled(busy || placing || preparation == nil)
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
                await useRemembered()
            } catch { self.error = error.localizedDescription }
        }
        .onDisappear { pdfView.stopPlacing(); pdfView.clearPlaced() }
        .sheet(isPresented: $picking, onDismiss: afterPicker) {
            SigningCertificatePicker(onChoose: { chosen, asPreferred in
                use(chosen, asPreferred: asPreferred)
                picking = false
            }, onCancel: { picking = false; afterPicking = nil; changed = false })
        }
        .confirmationDialog("Fechar sem guardar o PDF assinado?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Descartar esta cópia", role: .destructive, action: onClose)
        } message: { Text("A guarda não foi concluída. Fechar descarta esta cópia da assinatura; você pode continuar e tentar guardar novamente.") }
        .confirmationDialog("Assinar o PDF exibido com " + (certificate.map { certificateName($0.identity.name) } ?? "o certificado") + "?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Confirmar assinatura") { sign() }
        } message: { Text("O VIDaaS ou o macOS podem solicitar autorização. A operação não será repetida automaticamente.") }
    }
    private func show(_ data: Data) { pdfView.replaceKeepingPosition(PDFDocument(data: data)) }

    // MARK: Certificate
    /// The session's or the preferred certificate, if it still answers; otherwise it is asked when needed.
    private func useRemembered() async {
        guard let anchors, let remembered = memory.current else { return }
        busy = true
        defer { busy = false }
        do { certificate = try await DocumentCertificate.resolve(remembered, anchors: anchors) }
        catch {
            memory.didNotAnswer(remembered)
            hint = "O certificado \(certificateName(remembered.name)) não respondeu. Ele será pedido ao assinar."
        }
    }
    private func pick(then action: PendingAction?) {
        afterPicking = action
        picking = true
    }
    private func use(_ chosen: DocumentCertificate, asPreferred: Bool) {
        memory.use(SigningCertificateChoice(chosen), asPreferred: asPreferred)
        certificate = chosen
        error = nil
        changed = true
    }
    /// Runs from the picker's dismissal: a dialog presented while a sheet closes can be lost.
    private func afterPicker() {
        let action = afterPicking
        afterPicking = nil
        guard changed, let chosen = certificate else { return }
        changed = false
        Task { @MainActor in
            // The stamp carries the certificate's name and mark: prepared again in the same spot.
            if let placement {
                pdfView.restyle(name: certificateName(chosen.identity.name), brand: DocumentStamp.brand(chosen.source),
                    logo: DocumentStamp.logo(icp: chosen.icp), icp: chosen.icp)
                guard await prepareStamp(at: placement) else { return }
            }
            switch action {
            case .place: startPlacing()
            case .sign: confirming = true
            case nil: break
            }
        }
    }

    // MARK: Visible stamp
    private func togglePlacing() {
        if placing { pdfView.stopPlacing(); placing = false; hint = "Posicionamento cancelado."; return }
        if certificate == nil { pick(then: .place) } else { startPlacing() }
    }
    private func startPlacing() {
        guard let certificate else { return }
        resetStamp()
        placing = true; error = nil
        hint = "Leve a caixa até o local da assinatura, rolando o documento se precisar, e clique para fixar. Esc cancela."
        pdfView.startPlacing(size: DocumentStamp.size, name: certificateName(certificate.identity.name), brand: DocumentStamp.brand(certificate.source),
            logo: DocumentStamp.logo(icp: certificate.icp), icp: certificate.icp,
            onPlace: { place($0) }, onCancel: { placing = false; hint = "Posicionamento cancelado." })
    }
    private func place(_ placement: PlacementView.Placement) {
        placing = false
        self.placement = placement
        Task { @MainActor in _ = await prepareStamp(at: placement) }
    }
    /// Prepares the stamp of the current certificate at this placement and shows the bytes that will be signed.
    private func prepareStamp(at placement: PlacementView.Placement) async -> Bool {
        guard let certificate, let stampPreparer else { return false }
        let appearance = PDFPreparer.Appearance(page: placement.page, x: placement.x, y: placement.y, width: placement.width,
            height: placement.height, name: certificate.identity.name, icp: certificate.icp, brand: DocumentStamp.brand(certificate.source))
        busy = true; preparation = nil; hint = "Preparando a prévia…"
        defer { busy = false }
        do {
            let prepared = try await stampPreparer.prepare(pdf, appearance: appearance)
            preparation = try LocalPDFSignaturePreparation(pdf: prepared.pdf, byteRange: prepared.range)
            stamped = true
            show(prepared.pdf)
            pdfView.allowDragging(placement, onGrab: { grab() }, onMove: { place($0) })
            hint = "Assinatura posicionada. Para mudar o local, arraste-a."
            return true
        } catch {
            self.error = error.localizedDescription
            resetStamp()
            return false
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
        placement = nil
        preparation = invisible
        hint = invisible == nil ? nil : "Sem posicionamento, a assinatura não aparece na página."
    }

    // MARK: Signing
    private func requestSignature() {
        if certificate == nil { pick(then: .sign) } else { confirming = true }
    }
    private func sign() {
        guard let preparation, let certificate else { return }
        busy = true; error = nil
        let choice = SigningCertificateChoice(certificate)
        Task { @MainActor in
            // Looked up again right before signing, so a token session that changed since is not used.
            let identity: LocalPDFSigner.Identity
            do {
                identity = try await Task.detached(priority: .userInitiated) { try LocalPDFSigner.current(choice.id, from: choice.source) }.value
            } catch {
                // An ended VIDaaS session or a removed A1: the certificate is asked again.
                memory.didNotAnswer(choice)
                self.certificate = nil
                busy = false
                self.error = error.localizedDescription
                pick(then: .sign)
                return
            }
            do {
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
