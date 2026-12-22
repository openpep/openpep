// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import PDFKit
import SwiftUI

/// One reviewed document, one explicit certificate operation. The caller archives exact bytes: a document the
/// app prepared, or a loose PDF of the patient that is then imported. Without placement the signature is invisible, as prepared by the PDF renderer; a click on the preview places a
/// visible stamp (with the ICP-Brasil mark when the chain was checked), prepared as in the OpenPEP Assinador.
/// The certificate is the session's or the preferred one (SigningCertificateMemory), asked only when there is none
/// or it stopped answering; it can be changed here, and a placed stamp is prepared again for it in the same spot.
public struct LocalDocumentSigningView: View {
    public let title: String
    public let pdf: Data
    public var subtitle = "Ensaio sintético · VIDaaS Connect ou certificado A1 do Keychain"
    /// The button that tries again to keep the signed copy when the first attempt failed or was cancelled.
    public var retryTitle = "Tentar guardar PDF"
    public let onSigned: (Data) async throws -> Void
    public let onClose: () -> Void
    /// A sheet over the record, or the Assinador's workspace: the document fills the area, as in the OpenPEP Assinador.
    public enum Layout: Sendable { case sheet, workspace }
    public var layout = Layout.sheet
    /// Workspace only: opens another PDF in place of this one.
    public var onAnother: (() -> Void)?

    public init(title: String, pdf: Data, subtitle: String? = nil, retryTitle: String? = nil, layout: Layout = .sheet,
         prepareInvisible: @escaping @MainActor (Data) async throws -> LocalPDFSignaturePreparation,
         onSigned: @escaping (Data) async throws -> Void, onClose: @escaping () -> Void, onAnother: (() -> Void)? = nil) {
        self.title = title; self.pdf = pdf; self.onSigned = onSigned; self.onClose = onClose
        self.layout = layout; self.onAnother = onAnother; self.prepareInvisible = prepareInvisible
        if let subtitle { self.subtitle = subtitle }
        if let retryTitle { self.retryTitle = retryTitle }
    }

    /// Prepares the signature without a stamp; each app keeps its own preparation of its documents.
    private let prepareInvisible: @MainActor (Data) async throws -> LocalPDFSignaturePreparation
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
    /// Workspace: the stamp (or no mark) is prepared and waits for the confirmation that authorizes the signature.
    @State private var reviewing = false
    /// Width the stamp was placed with; the confirmation can change it in place.
    @State private var placedSize: CGFloat = 140
    /// Workspace: the signed copy was saved at least once.
    @State private var saved = false
    @State private var currentPage = 1
    @State private var pageCount = 1
    @State private var zoomPercent = 100
    /// Whether the bytes awaiting the signature were prepared with date and time; the CMS then carries the signing time too.
    @State private var preparedDated = false
    @State private var panning: PanByDragging?
    /// A PDF dropped over the open one, waiting for the answer about the unsaved signed copy.
    @State private var pendingDrop: URL?
    @State private var dropping = false
    private enum PendingAction { case place, sign }
    /// The session's and preferred certificate; tests pass an empty one.
    public var memory = SigningCertificateMemory.shared
    /// Workspace: a PDF dropped over the document opens in its place.
    public var onOpen: ((URL) -> Void)?
    /// Workspace: a PDF the system asked the app to open, taken as a dropped one.
    public var requested: Binding<URL?> = .constant(nil)
    /// Runs once the certificate answered and right before its key is used. When it throws, nothing is signed.
    public var onWillSign: ((DocumentCertificate) throws -> Void)?
    /// Health document marks, certification and format; the signature is then always dated.
    public var profile: SignatureProfile?
    /// Workspace: "Enviar…" for the saved signed copy.
    public var onSend: (() -> Void)?

    public var body: some View {
        Group {
            switch layout {
            case .sheet: sheet
            case .workspace: workspace
            }
        }
        .task {
            pdfView.autoScales = true
            pdfView.displayMode = .singlePageContinuous
            pdfView.document = PDFDocument(data: pdf)
            if layout == .workspace {
                // The whole page first; the view may still have no size right after appearing.
                var tries = 0
                while !fitPage(), tries < 20 { tries += 1; try? await Task.sleep(for: .milliseconds(50)) }
                // Dragging the document moves it, as in the OpenPEP Assinador.
                panning = PanByDragging(pdfView)
            }
            stampPreparer = try? DocumentStamp.preparer()
            do {
                anchors = try DocumentCertificate.anchors()
                let prepared: LocalPDFSignaturePreparation
                if let profile, let stampPreparer {
                    prepared = try await DocumentStamp.prepare(pdf, appearance: nil, dated: true, with: stampPreparer, profile: profile)
                    preparedDated = true
                } else { prepared = try await prepareInvisible(pdf) }
                invisible = prepared
                preparation = prepared
                // The preview shows the exact bytes "Assinar" signs: the renderer's copy with the signature field.
                show(prepared.pdf)
                // Fitted again: the area may have settled to its final size meanwhile.
                if layout == .workspace { fitPage() }
                hint = layout == .sheet ? "Sem posicionamento, a assinatura não aparece na página." : nil
                await useRemembered()
            } catch { self.error = error.localizedDescription }
        }
        .onDisappear { pdfView.stopPlacing(); pdfView.clearPlaced(); panning?.stop(); panning = nil }
        .sheet(isPresented: $picking, onDismiss: afterPicker) {
            SigningCertificatePicker(onChoose: { chosen, asPreferred in
                use(chosen, asPreferred: asPreferred)
                picking = false
            }, onCancel: { picking = false; afterPicking = nil; changed = false })
        }
        .confirmationDialog(layout == .sheet ? "Fechar sem guardar o PDF assinado?" : "Abrir outro PDF sem salvar este?",
                            isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Descartar esta cópia", role: .destructive) {
                if layout == .sheet { onClose() }
                else if let url = pendingDrop { pendingDrop = nil; onOpen?(url) }
                else { onAnother?() }
            }
        } message: {
            Text(layout == .sheet
                ? "A guarda não foi concluída. Fechar descarta esta cópia da assinatura; você pode continuar e tentar guardar novamente."
                : "O PDF assinado ainda não foi salvo. Abrir outro descarta esta cópia.")
        }
        .confirmationDialog("Assinar o PDF exibido com " + (certificate.map { certificateName($0.identity.name) } ?? "o certificado") + "?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Confirmar assinatura") { sign() }
        } message: { Text("O VIDaaS ou o macOS podem solicitar autorização. A operação não será repetida automaticamente.") }
    }

    /// The stamp placed again at another width, around the same centre, and prepared again behind the confirmation.
    private func resize(to size: CGFloat) {
        guard let placement, size != placedSize, !busy else { return }
        let resized = Self.resized(placement, by: Double(size / placedSize))
        memory.stampSize = size
        placedSize = size
        self.placement = resized
        Task { @MainActor in _ = await prepareStamp(at: resized) }
    }
    /// Scales a placement around its centre, kept inside the page.
    public static func resized(_ p: PlacementView.Placement, by factor: Double) -> PlacementView.Placement {
        let w = min(p.width * factor, 1), h = min(p.height * factor, 1)
        let x = min(max(0, p.x + (p.width - w) / 2), 1 - w), y = min(max(0, p.y + (p.height - h) / 2), 1 - h)
        return .init(page: p.page, x: x, y: y, width: w, height: h)
    }

    /// The sheet over the record: title, preview, certificate, placement and Assinar.
    private var sheet: some View {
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
            if let notice = certificate?.expiryNotice { Text(notice).font(.callout).foregroundStyle(.orange) }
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
    }

    /// The Assinador: the document fills the area, one bar below with the certificate (discreet) and Assinar.
    /// Assinar asks where the stamp goes; the confirmation shows it and offers to move it, as in the OpenPEP Assinador.
    private var workspace: some View {
        VStack(spacing: 0) {
            // Above the document, not over it: while placing, every click inside the PDF places the stamp.
            if placing {
                HStack(spacing: 14) {
                    Label("Clique onde a assinatura deve ficar", systemImage: "cursorarrow.click")
                    Button("Assinar sem marca visual") { withoutMark() }.buttonStyle(.link)
                    Button("Cancelar") { pdfView.stopPlacing(); placing = false; hint = nil }.keyboardShortcut(.cancelAction)
                }
                .font(.callout).frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(Color.accentColor.opacity(0.1))
                Divider()
            }
            PDFHost(view: pdfView).frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Button { pick(then: nil) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.seal")
                            Text(certificate.map { SigningCertificateChoice($0).label } ?? "Nenhum certificado escolhido")
                                .lineLimit(1).truncationMode(.middle)
                            Text(certificate == nil ? "· escolher" : "· trocar").foregroundStyle(Color.accentColor)
                        }
                    }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                    .disabled(busy || placing || signed != nil)
                    .help("Escolher outro certificado")
                    if let notice = certificate?.expiryNotice { Text(notice).font(.caption).foregroundStyle(.orange) }
                    if let hint { Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    if let error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(3) }
                }
                // In a narrow window the certificate line truncates first, then zoom and pages step aside.
                .frame(minWidth: 140, alignment: .leading).layoutPriority(-1)
                Spacer(minLength: 8)
                ViewThatFits(in: .horizontal) {
                    viewingControls(zoom: true)
                    viewingControls(zoom: false)
                    Color.clear.frame(width: 0, height: 0)
                }
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) }
                if signed != nil, !saved {
                    Button("Salvar PDF assinado…") { save() }.buttonStyle(.borderedProminent).controlSize(.large).disabled(busy)
                } else if signed != nil {
                    Button("Salvar de novo…") { save() }.disabled(busy)
                    Button("Assinar outro PDF…") { onAnother?() }.buttonStyle(.borderedProminent).controlSize(.large).disabled(busy)
                } else {
                    Button { assinar() } label: { Text("Assinar").frame(minWidth: 110) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy || placing || invisible == nil || stampPreparer == nil)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .navigationTitle(title)
        .toolbar {
            if let onSend {
                ToolbarItem {
                    Button("Enviar…", systemImage: "paperplane") { onSend() }
                        .labelStyle(.titleAndIcon)
                        .disabled(busy || signed == nil || !saved)
                        .help("Enviar o PDF assinado por e-mail ou WhatsApp e, se quiser, guardá-lo no prontuário de um paciente")
                }
            }
            ToolbarItem {
                Button("Abrir outro PDF…") { if signed != nil && !saved { confirmsDiscard = true } else { onAnother?() } }
                    .disabled(busy || placing)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: pdfView)) { _ in updatePosition() }
        .onReceive(NotificationCenter.default.publisher(for: .PDFViewDocumentChanged, object: pdfView)) { _ in updatePosition() }
        .onReceive(NotificationCenter.default.publisher(for: .PDFViewScaleChanged, object: pdfView)) { _ in updatePosition() }
        .onChange(of: confirmsDiscard) { _, shown in if !shown { pendingDrop = nil } }
        .onChange(of: requested.wrappedValue) { _, url in
            guard let url else { return }
            requested.wrappedValue = nil
            _ = drop([url])
        }
        .dropDestination(for: URL.self) { urls, _ in drop(urls) } isTargeted: { dropping = $0 }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false) } }
        .background { shortcuts }
        .sheet(isPresented: $reviewing) {
            SigningReviewSheet(title: title, message: reviewMessage,
                size: stamped ? Binding(get: { placedSize }, set: { resize(to: $0) }) : nil,
                canSign: !busy && preparation != nil,
                onSign: { reviewing = false; sign() },
                onAdjust: { reviewing = false; startPlacing() },
                onCancel: { reviewing = false; resetStamp() })
        }
    }

    /// Page and zoom keys, as in the OpenPEP Assinador. Kept apart from the bar, so they work while a narrow bar hides zoom.
    private var shortcuts: some View {
        ZStack {
            Button("") { pdfView.goToPreviousPage(nil) }.keyboardShortcut(.upArrow, modifiers: .option)
            Button("") { pdfView.goToNextPage(nil) }.keyboardShortcut(.downArrow, modifiers: .option)
            Button("") { zoom(up: false) }.keyboardShortcut("-", modifiers: .command)
            Button("") { zoom(up: true) }.keyboardShortcut("+", modifiers: .command)
            Button("") { zoom(up: true) }.keyboardShortcut("=", modifiers: .command)
            Button("") { fitPage() }.keyboardShortcut("0", modifiers: .command)
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
    /// A PDF dropped over the open one replaces it, after the same question as "Abrir outro PDF…" when the signed copy was not saved.
    private func drop(_ urls: [URL]) -> Bool {
        guard let onOpen, let url = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }),
              !busy, !placing, !reviewing else { return false }
        if signed != nil && !saved { pendingDrop = url; confirmsDiscard = true } else { onOpen(url) }
        return true
    }

    /// Pages and zoom, in the middle of the bottom bar.
    private func viewingControls(zoom showsZoom: Bool) -> some View {
        HStack(spacing: 4) {
            Button { pdfView.goToPreviousPage(nil) } label: { Image(systemName: "chevron.up").accessibilityLabel("Página anterior") }
                .help("Página anterior (⌥↑)").disabled(currentPage <= 1)
            Text("\(currentPage) de \(pageCount)").monospacedDigit().frame(minWidth: 52)
            Button { pdfView.goToNextPage(nil) } label: { Image(systemName: "chevron.down").accessibilityLabel("Próxima página") }
                .help("Próxima página (⌥↓)").disabled(currentPage >= pageCount)
            if showsZoom {
                Divider().frame(height: 16).padding(.horizontal, 6)
                Button { zoom(up: false) } label: { Image(systemName: "minus.magnifyingglass").accessibilityLabel("Reduzir") }
                    .help("Reduzir (⌘−)")
                Text("\(zoomPercent)%").monospacedDigit().frame(minWidth: 44)
                Button { zoom(up: true) } label: { Image(systemName: "plus.magnifyingglass").accessibilityLabel("Ampliar") }
                    .help("Ampliar (⌘+)")
                Button { fitPage() } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").accessibilityLabel("Página inteira")
                }.help("Página inteira (⌘0)")
            }
        }
        .buttonStyle(.borderless).font(.callout).foregroundStyle(.secondary).fixedSize()
    }
    /// The whole current page in view, as the OpenPEP Assinador opens it.
    @discardableResult private func fitPage() -> Bool { PDFNavigation.fitPage(pdfView) }
    private func zoom(up: Bool) { PDFNavigation.step(pdfView, up: up) }
    private func updatePosition() {
        guard let document = pdfView.document else { return }
        pageCount = max(document.pageCount, 1)
        if let page = pdfView.currentPage { currentPage = document.index(for: page) + 1 }
        zoomPercent = Int((pdfView.scaleFactor * 100).rounded())
    }
    private var reviewMessage: String {
        let name = certificate.map { certificateName($0.identity.name) } ?? "o certificado escolhido"
        return "Como \(name), " + (stamped ? "com a marca na página \(placement.map { "\($0.page)" } ?? "escolhida")." : "sem marca visual.")
            + " O VIDaaS ou o macOS podem pedir autorização. A assinatura não pode ser desfeita."
    }
    /// Workspace: Assinar first asks where the stamp goes, after the certificate when there is none yet.
    private func assinar() {
        if certificate == nil { pick(then: .place) } else { startPlacing() }
    }
    private func withoutMark() {
        resetStamp()
        guard memory.includesTime, let stampPreparer else { reviewing = true; return }
        // With the date, the unmarked signature is prepared again, so the PDF's /M is set as in the OpenPEP Assinador.
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let prepared = try await DocumentStamp.prepare(pdf, appearance: nil, dated: true, with: stampPreparer)
                preparation = prepared; preparedDated = true
                show(prepared.pdf)
                reviewing = true
            } catch { self.error = error.localizedDescription }
        }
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
            case .sign: if layout == .workspace { reviewing = true } else { confirming = true }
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
        // The workspace says it in the banner above the document.
        hint = layout == .workspace ? nil : "Leve a caixa até o local da assinatura, rolando o documento se precisar, e clique para fixar. Esc cancela."
        placedSize = layout == .workspace ? memory.stampSize : DocumentStamp.size
        pdfView.startPlacing(size: placedSize, name: certificateName(certificate.identity.name), brand: DocumentStamp.brand(certificate.source),
            time: profile != nil || layout == .workspace && memory.includesTime ? PDFPreparer.stampTime(Date()) : nil,
            logo: DocumentStamp.logo(icp: certificate.icp), icp: certificate.icp,
            onPlace: { place($0) }, onCancel: { placing = false; hint = "Posicionamento cancelado." })
    }
    private func place(_ placement: PlacementView.Placement) {
        placing = false
        self.placement = placement
        Task { @MainActor in
            // The Assinador asks for the confirmation as soon as the stamp is shown.
            if await prepareStamp(at: placement), layout == .workspace { reviewing = true }
        }
    }
    /// Prepares the stamp of the current certificate at this placement and shows the bytes that will be signed.
    private func prepareStamp(at placement: PlacementView.Placement) async -> Bool {
        guard let certificate, let stampPreparer else { return false }
        let appearance = PDFPreparer.Appearance(page: placement.page, x: placement.x, y: placement.y, width: placement.width,
            height: placement.height, name: certificate.identity.name, icp: certificate.icp, brand: DocumentStamp.brand(certificate.source))
        busy = true; preparation = nil; hint = "Preparando a prévia…"
        defer { busy = false }
        do {
            // Only the Assinador dates its signatures; the record's documents are signed as before.
            let dated = profile != nil || layout == .workspace && memory.includesTime
            let prepared = try await DocumentStamp.prepare(pdf, appearance: appearance, dated: dated, with: stampPreparer, profile: profile)
            preparation = prepared; preparedDated = dated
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
        preparedDated = profile != nil
        hint = invisible == nil || layout == .workspace ? nil : "Sem posicionamento, a assinatura não aparece na página."
    }

    // MARK: Signing
    private func requestSignature() {
        if certificate == nil { pick(then: .sign) } else { confirming = true }
    }
    private func sign() {
        guard let preparation, let certificate else { return }
        busy = true; error = nil
        let choice = SigningCertificateChoice(certificate), dated = preparedDated, profile = profile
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
                try onWillSign?(DocumentCertificate(identity: identity, source: certificate.source, icp: certificate.icp))
                let data = try await Task.detached(priority: .userInitiated) {
                    if profile?.format == .pades { try PAdESSigner.sign(preparation, with: identity) }
                    else { try LocalPDFSigner.sign(preparation, with: identity, signingTime: dated) }
                }.value
                try LocalPDFSigner.verifyPDF(data, certificate: identity.certificate)
                // Outside the signature itself, the signed PDF is the one that was shown for review.
                let (start, end) = (preparation.byteRange[1], preparation.byteRange[2])
                guard data.count == preparation.pdf.count, data.prefix(start) == preparation.pdf.prefix(start),
                      data.suffix(from: end) == preparation.pdf.suffix(from: end) else { throw LocalSignerError.invalidPDF }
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
            if layout == .workspace {
                // The Assinador keeps the signed document on screen, to save it again or sign another.
                do { try await onSigned(signed); saved = true; hint = onSend == nil ? "Assinado e salvo." : "Assinado e salvo. Para enviar, use Enviar… na barra de cima." }
                catch { hint = "Assinado, ainda não salvo. " + error.localizedDescription }
                return
            }
            do { try await onSigned(signed); onClose() }
            catch { self.error = "O PDF assinado permanece nesta janela. Tente guardar novamente. " + error.localizedDescription }
        }
    }
}

/// The Assinador's confirmation: what will be signed, a discreet stamp size, and Assinar, Ajustar posição or Cancelar.
public struct SigningReviewSheet: View {
    public let title: String
    public let message: String
    /// The stamp's width, when there is a stamp to resize.
    public let size: Binding<CGFloat>?
    public let canSign: Bool
    public let onSign: () -> Void
    public let onAdjust: () -> Void
    public let onCancel: () -> Void

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Assinar \(title)?").font(.headline)
            Text(message).font(.callout).foregroundStyle(.secondary)
            if let size {
                HStack(spacing: 8) {
                    Text("Tamanho da assinatura").font(.caption).foregroundStyle(.secondary)
                    Picker("Tamanho da assinatura", selection: size) {
                        ForEach(SigningCertificateMemory.stampSizes, id: \.1) { Text($0.0).tag($0.1) }
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                    .disabled(!canSign)
                }
            }
            HStack {
                Button("Cancelar", action: onCancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Ajustar posição", action: onAdjust)
                Button("Assinar", action: onSign).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(!canSign)
            }
            .padding(.top, 4)
        }
        .padding(20).frame(width: 380)
    }

    public init(
        title: String,
        message: String,
        size: Binding<CGFloat>?,
        canSign: Bool,
        onSign: @escaping () -> Void,
        onAdjust: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.message = message
        self.size = size
        self.canSign = canSign
        self.onSign = onSign
        self.onAdjust = onAdjust
        self.onCancel = onCancel
    }
}
