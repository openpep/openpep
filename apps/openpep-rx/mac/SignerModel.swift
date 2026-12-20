// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import PDFKit
import UniformTypeIdentifiers

/// One document, one certificate, one signature attempt: Assinar → (certificate, the first time) → click on
/// the page → confirm. The signed PDF goes only where the user saves it, and a signature is never retried on
/// its own. The only thing kept is the default certificate's reference and the stamp size (Preferences),
/// after a successful signature with “usar como padrão” checked.
@MainActor final class SignerModel: ObservableObject {
    struct Choice: Identifiable {
        let identity: LocalPDFSigner.Identity
        let source: LocalPDFSigner.Source
        var id: String { identity.id }
        var name: String { certificateName(identity.name) }
        var brand: String { source == .vidaas ? "VIDaaS · OpenPEP Assinador" : "Certificado A1 · OpenPEP Assinador" }
        var notAfter: Date? { ICPBrasil.Certificate(identity.certificate)?.notAfter }
        var expiryNotice: String? { notAfter.flatMap { DefaultCertificate.expiryNotice($0) } }
        var asDefault: DefaultCertificate { DefaultCertificate(id: id, source: DefaultCertificate.key(source), name: name) }
        /// Issuing CA and validity, to tell apart two certificates of the same holder.
        var detail: String {
            let format = DateFormatter()
            format.locale = Locale(identifier: "pt_BR")
            format.dateFormat = "MM/yyyy"
            return [issuerName(identity.certificate), notAfter.map { "válido até " + format.string(from: $0) }].compactMap { $0 }.joined(separator: " · ")
        }
    }

    @Published private(set) var fileName: String?
    @Published private(set) var choices: [Choice] = []
    @Published private(set) var selectedID = ""
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published private(set) var placing = false
    @Published private(set) var signed: Data?
    @Published private(set) var savedName: String?
    // Certificate sheet.
    @Published var picking = false
    @Published var pickerID: String?
    @Published var rememberAsDefault = true
    @Published private(set) var loadingChoices = false
    @Published private(set) var pickerNote: String?
    // Viewing.
    @Published private(set) var currentPage = 1
    @Published private(set) var pageCount = 0
    @Published private(set) var zoomPercent = 100
    // Confirmation.
    @Published var confirming = false
    @Published private(set) var confirmMessage = ""

    let pdfView = PlacementView()
    let preferences: Preferences
    private var original: Data?
    private var fileURL: URL?
    private var prepared: PDFPreparer.Prepared?
    private var previewShown = false
    private var pickerOpenedForSigning = false
    private var panning: PanByDragging?
    private let resources = Bundle.main.resourceURL!
    private lazy var preparer = PDFPreparer(resources: resources)
    private lazy var anchors = try? ICPBrasil.load(from: resources)

    init(preferences: Preferences = .shared) {
        self.preferences = preferences
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.backgroundColor = NSColor(red: 0.95, green: 0.96, blue: 0.97, alpha: 1)
        panning = PanByDragging(pdfView)
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged, .PDFViewDocumentChanged] {
            NotificationCenter.default.addObserver(forName: name, object: pdfView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateViewing() }
            }
        }
    }

    // MARK: Viewing

    private func updateViewing() {
        pageCount = pdfView.document?.pageCount ?? 0
        currentPage = pdfView.currentPage.flatMap { pdfView.document?.index(for: $0) }.map { $0 + 1 } ?? 1
        zoomPercent = Int((pdfView.scaleFactor * 100).rounded())
    }

    func zoomIn() { PDFNavigation.step(pdfView, up: true) }
    func zoomOut() { PDFNavigation.step(pdfView, up: false) }
    func fitPage() { PDFNavigation.fitPage(pdfView) }
    func previousPage() { if pdfView.canGoToPreviousPage { pdfView.goToPreviousPage(nil) } }
    func nextPage() { if pdfView.canGoToNextPage { pdfView.goToNextPage(nil) } }

    /// Right after opening, the whole first page; the view may still be getting its size from the window.
    private func fitFirstPage(attempt: Int = 0) {
        guard let first = pdfView.document?.page(at: 0) else { return }
        if PDFNavigation.fitPage(pdfView, page: first) || attempt >= 20 { updateViewing(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.fitFirstPage(attempt: attempt + 1) }
    }

    var selected: Choice? { choices.first { $0.id == selectedID } }
    var canSign: Bool { original != nil && signed == nil && !busy && !placing }

    // MARK: Document

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        guard !busy, !picking, !confirming else { return }
        if signed != nil, savedName == nil, !discardUnsaved() { return }
        guard let data = try? Data(contentsOf: url), data.count <= 20 * 1024 * 1024 else { status = "Escolha um PDF de até 20 MB."; return }
        guard let document = PDFDocument(data: data), document.pageCount > 0, document.pageCount <= 50, !document.isEncrypted else {
            status = "PDF não aceito. Use um PDF sem senha, com até 50 páginas."; return
        }
        if placing { pdfView.stopPlacing(); placing = false }
        original = data; fileURL = url; fileName = url.lastPathComponent
        signed = nil; savedName = nil; prepared = nil; previewShown = false
        pdfView.clearPlaced()
        pdfView.document = document
        DispatchQueue.main.async { [weak self] in self?.fitFirstPage() }
        status = ""
        // With a default, only its source is queried, here and not at launch (which would drop a PDF opened from the Finder).
        if selected == nil, let saved = preferences.certificate { Task { await restore(saved) } }
    }

    private func discardUnsaved() -> Bool {
        let alert = NSAlert()
        alert.messageText = "O PDF assinado ainda não foi salvo."
        alert.informativeText = "Se abrir outro PDF agora, a assinatura feita será descartada."
        alert.addButton(withTitle: "Salvar…")
        alert.addButton(withTitle: "Descartar")
        alert.addButton(withTitle: "Cancelar")
        switch alert.runModal() {
        case .alertFirstButtonReturn: save(); return savedName != nil
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    // MARK: Certificates

    /// ICP-Brasil certificates with a private key from one source. Each source is queried on its own,
    /// so a VIDaaS token that stops answering cannot hold up the keychain list.
    private nonisolated static func icpCertificates(from source: LocalPDFSigner.Source, anchors: ICPBrasil.Anchors) throws -> [LocalPDFSigner.Identity] {
        try LocalPDFSigner.identities(from: source).filter { identity in
            ICPBrasil.chains(identity.certificate, extra: Array(LocalPDFSigner.chain(of: identity.certificate).dropFirst()), anchors: anchors)
        }
    }

    private func merge(_ found: [LocalPDFSigner.Identity], from source: LocalPDFSigner.Source) {
        choices = choices.filter { $0.source != source } + found.map { Choice(identity: $0, source: source) }
    }

    /// Queries only the default's source and selects it. Returns false when it is missing.
    @discardableResult private func restore(_ saved: DefaultCertificate) async -> Bool {
        guard let anchors else { status = "Cadeias ICP-Brasil ausentes do aplicativo."; return false }
        let source: LocalPDFSigner.Source = saved.source == "vidaas" ? .vidaas : .keychain
        busy = true
        status = source == .vidaas ? "Procurando o certificado padrão no VIDaaS Connect…" : "Procurando o certificado padrão…"
        defer { busy = false }
        let found = (try? await Task.detached { try Self.icpCertificates(from: source, anchors: anchors) }.value) ?? []
        merge(found, from: source)
        if let id = DefaultCertificate.pick(saved, source: saved.source, listed: found.map(\.id)) {
            selectedID = id
            status = ""
            return true
        }
        // Another holder is never selected in place of the default.
        status = source == .vidaas
            ? "O certificado padrão não apareceu no VIDaaS Connect. Deixe o Connect aberto e autenticado; se já estiver, abra Meus certificados nele, clique em ⋯ e escolha Recarregar certificados. Depois clique em Assinar; se ainda faltar, feche e abra o OpenPEP Assinador."
            : "O certificado padrão não está no Keychain deste Mac. Clique em Assinar para escolher outro."
        return false
    }

    /// After “Esquecer” in Ajustes, the next Assinar asks for the certificate again.
    func defaultChanged() {
        guard preferences.certificate == nil else { return }
        rememberAsDefault = true
        if !busy, !placing, !confirming, !picking { selectedID = "" }
    }

    /// The certificate sheet: every ICP-Brasil certificate on this Mac, keychain first, then VIDaaS.
    /// With a saved default that did not answer, nothing is preselected and “usar como padrão” starts unchecked,
    /// so Return cannot replace the default by accident.
    func choose(forSigning: Bool = false) {
        guard !busy, !placing else { return }
        let defaultMissing = preferences.certificate != nil && selected == nil
        pickerOpenedForSigning = forSigning
        rememberAsDefault = !defaultMissing
        pickerID = selectedID.isEmpty ? nil : selectedID
        picking = true
        reloadChoices()
    }

    /// “Atualizar lista”: reloads without touching the choice or the checkbox.
    func reloadChoices() {
        guard let anchors else { pickerNote = "Cadeias ICP-Brasil ausentes do aplicativo."; return }
        guard !loadingChoices else { return }
        pickerNote = nil
        loadingChoices = true
        Task {
            defer { loadingChoices = false }
            var problems: [String] = []
            for source in [LocalPDFSigner.Source.keychain, .vidaas] {
                do { merge(try await Task.detached { try Self.icpCertificates(from: source, anchors: anchors) }.value, from: source) }
                catch { problems.append(message(error)) }
                if pickerID == nil || !choices.contains(where: { $0.id == pickerID }) {
                    // With a saved default, only the default is ever preselected; without one, the first.
                    pickerID = preferences.certificate.map { saved in choices.first { $0.id == saved.id }?.id } ?? choices.first?.id
                }
            }
            pickerNote = choices.isEmpty
                ? "Nenhum certificado ICP-Brasil encontrado neste Mac. Veja abaixo como incluir o seu; a lista se atualiza quando você volta a esta janela."
                : problems.first
        }
    }

    /// “Importar certificado…”: hands the .pfx or .p12 to Acesso às Chaves, which asks for its password and imports it
    /// into the login keychain, as a double click in the Finder would. The app reads neither the file nor the password;
    /// the sheet reloads the list when the person comes back to it.
    func importCertificate() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pkcs12]
        panel.allowsMultipleSelection = false
        panel.message = "Escolha o arquivo .pfx ou .p12 do seu certificado A1. A senha do arquivo é pedida pelo Acesso às Chaves."
        panel.prompt = "Importar"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let keychainAccess = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.keychainaccess") else {
            pickerNote = "Acesso às Chaves não encontrado. Dê dois cliques no arquivo no Finder para importá-lo."; return
        }
        NSWorkspace.shared.open([url], withApplicationAt: keychainAccess, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            let text = error.localizedDescription
            Task { @MainActor in self.pickerNote = "O Acesso às Chaves não abriu o arquivo: \(text)" }
        }
    }

    func confirmChoice() {
        guard let pickerID, choices.contains(where: { $0.id == pickerID }) else { return }
        selectedID = pickerID
        picking = false
        status = ""
        if pickerOpenedForSigning { startPlacing() }
    }

    func cancelChoice() { picking = false }

    // MARK: Signing flow

    /// The Assinar button: the certificate sheet when there is none, otherwise straight to placing.
    func assinar() {
        guard canSign else { return }
        if selected != nil { startPlacing(); return }
        guard let saved = preferences.certificate else { choose(forSigning: true); return }
        // The default may be back (Connect reopened): look for it again before asking.
        Task { if await restore(saved) { startPlacing() } else { choose(forSigning: true) } }
    }

    private func startPlacing() {
        guard canSign, let selected else { return }
        restoreOriginal()
        let logo = NSImage(contentsOf: resources.appendingPathComponent("assets/icp-brasil/ICP-Brasil_Vertical_Positiva.png"))
        placing = true
        status = ""
        pdfView.startPlacing(size: preferences.size, name: selected.name, brand: selected.brand,
            time: preferences.includeTime ? PDFPreparer.stampTime(Date()) : nil, logo: logo, icp: true,
            onPlace: { [weak self] placement in self?.placed(placement) },
            onCancel: { [weak self] in self?.placing = false })
    }

    func cancelPlacing() {
        pdfView.stopPlacing()
        placing = false
    }

    func withoutMark() {
        pdfView.stopPlacing()
        placing = false
        review(nil)
    }

    private func placed(_ placement: PlacementView.Placement) {
        placing = false
        guard let selected else { return }
        review(PDFPreparer.Appearance(page: placement.page, x: placement.x, y: placement.y, width: placement.width, height: placement.height,
                                      name: selected.identity.name, icp: true, brand: selected.brand))
    }

    /// Whether the PDF being reviewed was prepared with date and time; the signature then carries the signing time too.
    private var preparedDated = false

    /// Prepares the PDF with the stamp, shows it, and asks for the confirmation that authorizes the signature.
    private func review(_ appearance: PDFPreparer.Appearance?) {
        guard let original, let selected else { return }
        busy = true
        status = "Preparando…"
        // One instant for the stamp's date line and the PDF's /M; the CMS signing time is taken when signing.
        let now = Date(), dated = preferences.includeTime
        var appearance = appearance
        if dated { appearance?.time = PDFPreparer.stampTime(now) }
        Task {
            defer { busy = false }
            do {
                let result = try await preparer.prepare(original, appearance: appearance, date: now, dated: dated)
                prepared = result
                preparedDated = dated
                pdfView.replaceKeepingPosition(PDFDocument(data: result.pdf))
                previewShown = true
                status = ""
                confirmMessage = "Como \(selected.name), " + (appearance.map { "com a marca na página \($0.page)." } ?? "sem marca visual.")
                    + " A assinatura não pode ser desfeita."
                confirming = true
            } catch { status = message(error) }
        }
    }

    func changePosition() {
        confirming = false
        prepared = nil
        startPlacing()
    }

    func cancelConfirmation() {
        confirming = false
        prepared = nil
        restoreOriginal()
    }

    private func restoreOriginal() {
        if previewShown, signed == nil, let original { pdfView.replaceKeepingPosition(PDFDocument(data: original)) }
        previewShown = false
    }

    /// Called only by the confirmation's Assinar button: that click is the authorization.
    func confirmAndSign() {
        confirming = false
        guard let prepared, let selected, !busy else { return }
        self.prepared = nil // Consumed before signing: an uncertain signature is never retried.
        busy = true
        status = selected.source == .vidaas ? "Autorize no VIDaaS Connect e aguarde, sem repetir o pedido."
            : "Assinando. Se o macOS pedir, digite a senha para liberar o certificado."
        let (id, source, remember, dated) = (selected.identity.id, selected.source, rememberAsDefault, preparedDated)
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached { () -> Data in
                    let preparation = try LocalPDFSignaturePreparation(pdf: prepared.pdf, byteRange: prepared.range)
                    let identity = try LocalPDFSigner.current(id, from: source)
                    let signed = try LocalPDFSigner.sign(preparation, with: identity, signingTime: dated)
                    try LocalPDFSigner.verifyPDF(signed, certificate: identity.certificate)
                    return signed
                }.value
                let (start, end) = (prepared.range[1], prepared.range[2])
                guard result.count == prepared.pdf.count, result.prefix(start) == prepared.pdf.prefix(start),
                      result.suffix(from: end) == prepared.pdf.suffix(from: end) else {
                    throw LocalSignerError.message("O documento assinado não corresponde à prévia.")
                }
                signed = result
                pdfView.replaceKeepingPosition(PDFDocument(data: result))
                if remember, preferences.certificate?.id != id { preferences.remember(selected.asDefault) }
                rememberAsDefault = false
                status = "Assinado. Integridade e certificado conferidos neste computador."
                save()
            } catch {
                status = message(error) + " Nada foi assinado; clique em Assinar para tentar de novo."
                restoreOriginal()
            }
        }
    }

    func save() {
        guard let signed else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "documento") + "-assinado.pdf"
        if let folder = fileURL?.deletingLastPathComponent() { panel.directoryURL = folder }
        guard panel.runModal() == .OK, let url = panel.url else { status = "Assinado, ainda não salvo."; return }
        do {
            try signed.write(to: url, options: .atomic)
            savedName = url.lastPathComponent
            status = "Assinado e salvo como \(url.lastPathComponent)."
        } catch { status = "Não foi possível salvar o PDF assinado." }
    }

    private func message(_ error: Error) -> String {
        if case LocalSignerError.message(let text) = error { return text }
        return "Não foi possível concluir. Não houve nova tentativa automática."
    }
}

/// The CPF after the colon stays out of the stamp, as in local/appearance.mjs.
func certificateName(_ name: String) -> String {
    name.replacingOccurrences(of: #":\s*\d{11,14}\s*$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
}

/// The issuing CA's common name, as the system reads it.
func issuerName(_ der: Data) -> String? {
    guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
          let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1IssuerName] as CFArray, nil) as? [String: Any],
          let issuer = values[kSecOIDX509V1IssuerName as String] as? [String: Any],
          let parts = issuer[kSecPropertyKeyValue as String] as? [[String: Any]] else { return nil }
    return parts.first { ($0[kSecPropertyKeyLabel as String] as? String) == (kSecOIDCommonName as String) }?[kSecPropertyKeyValue as String] as? String
}
