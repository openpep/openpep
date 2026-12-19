// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import PDFKit
import UniformTypeIdentifiers

/// One document, one certificate, one signature attempt. The signed PDF goes only where the user saves
/// it, and a signature is never retried on its own. The only thing kept is the default certificate's
/// reference and the stamp size (Preferences), after a successful signature with the box checked.
@MainActor final class SignerModel: ObservableObject {
    struct Choice: Identifiable {
        let identity: LocalPDFSigner.Identity
        let source: LocalPDFSigner.Source
        let icp: Bool
        var id: String { identity.id }
        var label: String { identity.name + (source == .keychain ? " (Keychain)" : "") }
        var brand: String { source == .vidaas ? "VIDaaS · OpenPEP Assinador" : "Certificado A1 · OpenPEP Assinador" }
        var expiryNotice: String? { ICPBrasil.Certificate(identity.certificate).flatMap { DefaultCertificate.expiryNotice($0.notAfter) } }
        var asDefault: DefaultCertificate { DefaultCertificate(id: id, source: DefaultCertificate.key(source), name: certificateName(identity.name)) }
    }
    static let sizes = Preferences.sizes

    @Published private(set) var fileName: String?
    @Published private(set) var choices: [Choice] = []
    @Published var selectedID = "" { didSet { if selectedID != oldValue { resetReview(); rememberAsDefault = preferences.certificate == nil } } }
    @Published var size: Double { didSet { if size != oldValue { resetReview() } } }
    /// Saved as default only once a signature with it succeeds.
    @Published var rememberAsDefault: Bool
    /// The default certificate is shown in one line until the user asks to change it, for this document.
    @Published var choosing = false
    @Published var authorized = false
    static let initialStatus = "Abra um PDF para começar."
    @Published private(set) var status = SignerModel.initialStatus
    @Published private(set) var busy = false
    @Published private(set) var placing = false
    @Published private(set) var prepared: PDFPreparer.Prepared?
    @Published private(set) var signed: Data?

    let pdfView = PlacementView()
    let preferences: Preferences
    private var original: Data?
    private var fileURL: URL?
    private let resources = Bundle.main.resourceURL!
    private lazy var preparer = PDFPreparer(resources: resources)
    private lazy var anchors = try? ICPBrasil.load(from: resources)

    init(preferences: Preferences = .shared) {
        self.preferences = preferences
        size = preferences.size
        rememberAsDefault = preferences.certificate == nil
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.backgroundColor = NSColor(red: 0.95, green: 0.96, blue: 0.97, alpha: 1)
    }

    var selected: Choice? { choices.first { $0.id == selectedID } }
    var selectedIsDefault: Bool { selected != nil && selected?.id == preferences.certificate?.id }
    var canPlace: Bool { original != nil && selected != nil && !busy && signed == nil }
    var canSign: Bool { prepared != nil && authorized && selected != nil && !busy }

    // MARK: Document

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        guard !busy else { return }
        guard let data = try? Data(contentsOf: url), data.count <= 20 * 1024 * 1024 else { status = "Escolha um PDF de até 20 MB."; return }
        guard let document = PDFDocument(data: data), document.pageCount > 0, document.pageCount <= 50, !document.isEncrypted else {
            status = "PDF não aceito. Use um PDF sem senha, com até 50 páginas."; return
        }
        original = data; fileURL = url; fileName = url.lastPathComponent
        signed = nil
        size = preferences.size
        choosing = false
        resetReview()
        pdfView.document = document
        status = selected == nil ? "Escolha o certificado." : "Posicione a assinatura no documento."
        // With a default, its source is queried here (not at launch, which would drop a PDF opened from the Finder).
        if selected == nil, let saved = preferences.certificate { list(saved.source == "vidaas" ? .vidaas : .keychain) }
    }

    // MARK: Certificates

    func listVIDaaS() { list(.vidaas) }
    func listKeychain() { list(.keychain) }
    func listAgain() { if let selected { list(selected.source) } }

    /// After “Esquecer” in Ajustes, the next signature offers to save a default again.
    func defaultChanged() {
        choosing = false
        if preferences.certificate == nil { rememberAsDefault = true }
    }

    private func list(_ source: LocalPDFSigner.Source) {
        guard !busy, let anchors else { if anchors == nil { status = "Cadeias ICP-Brasil ausentes do aplicativo." }; return }
        busy = true
        status = source == .vidaas ? "Consultando o VIDaaS Connect…" : "Consultando o Keychain deste Mac…"
        Task {
            defer { busy = false }
            do {
                let found = try await Task.detached { () -> [(LocalPDFSigner.Identity, Bool)] in
                    try LocalPDFSigner.identities(from: source).map { identity in
                        let chain = LocalPDFSigner.chain(of: identity.certificate)
                        return (identity, ICPBrasil.chains(identity.certificate, extra: Array(chain.dropFirst()), anchors: anchors))
                    }
                }.value
                // From the keychain, only ICP-Brasil certificates are offered.
                let listed = found.filter { source == .vidaas || $0.1 }.map { Choice(identity: $0.0, source: source, icp: $0.1) }
                choices = choices.filter { $0.source != source } + listed
                let saved = preferences.certificate.flatMap { $0.source == DefaultCertificate.key(source) ? $0 : nil }
                // A missing default clears the selection; an empty query of another source keeps the current one.
                let picked = DefaultCertificate.pick(preferences.certificate, source: DefaultCertificate.key(source), listed: listed.map(\.id))
                if saved != nil || picked != nil { selectedID = picked ?? "" }
                if let saved, selected == nil {
                    status = source == .vidaas
                        ? "O certificado padrão (\(saved.name)) não apareceu no VIDaaS Connect. Abra e autentique o Connect; se ele já estiver aberto, reinicie os certificados no Connect e consulte de novo."
                        : "O certificado padrão (\(saved.name)) não está no Keychain deste Mac."
                    if !listed.isEmpty { status += " Para assinar com outro, escolha na lista." }
                } else if listed.isEmpty {
                    status = source == .vidaas ? "Nenhum certificado VIDaaS disponível. Abra e autentique o VIDaaS Connect; se ele já estiver aberto, reinicie os certificados no Connect."
                        : "Nenhum certificado ICP-Brasil com chave no Keychain deste Mac."
                } else {
                    status = (selected?.icp == true ? "Cadeia ICP-Brasil conferida neste computador, sem consulta de revogação. " : "")
                        + (original == nil ? "Abra um PDF." : "Posicione a assinatura no documento.")
                }
            } catch { status = message(error) }
        }
    }

    // MARK: Placement and review

    func togglePlacing() {
        if placing { pdfView.stopPlacing(); placing = false; status = "Posicionamento cancelado."; return }
        guard canPlace, let selected, let original else { return }
        resetReview()
        let logo = NSImage(contentsOf: resources.appendingPathComponent(selected.icp ? "assets/icp-brasil/ICP-Brasil_Vertical_Positiva.png" : "assets/openpep-mark.png"))
        placing = true
        status = "Leve a caixa até o local da assinatura, rolando o documento se precisar, e clique para fixar. Esc cancela."
        pdfView.startPlacing(size: size, name: certificateName(selected.identity.name), brand: selected.brand, logo: logo, icp: selected.icp,
            onPlace: { [weak self] placement in self?.place(placement) },
            onCancel: { [weak self] in self?.placing = false; self?.status = "Posicionamento cancelado." })
    }

    func withoutMark() {
        guard canPlace else { return }
        review(nil)
    }

    private func place(_ placement: PlacementView.Placement) {
        placing = false
        guard let selected else { return }
        review(PDFPreparer.Appearance(page: placement.page, x: placement.x, y: placement.y, width: placement.width, height: placement.height,
                                      name: selected.identity.name, icp: selected.icp, brand: selected.brand))
    }

    private func review(_ appearance: PDFPreparer.Appearance?) {
        guard let original else { return }
        busy = true
        status = "Preparando a prévia…"
        Task {
            defer { busy = false }
            do {
                let result = try await preparer.prepare(original, appearance: appearance)
                prepared = result
                pdfView.replaceKeepingPosition(PDFDocument(data: result.pdf))
                previewShown = true
                authorized = false
                if let a = appearance {
                    pdfView.allowDragging(.init(page: a.page, x: a.x, y: a.y, width: a.width, height: a.height),
                        onGrab: { [weak self] in self?.grab() ?? false },
                        onMove: { [weak self] placement in self?.place(placement) })
                }
                status = (appearance == nil ? "Assinatura sem marca visual. " : "Assinatura posicionada. Para mudar o local, arraste-a. ")
                    + "Confira a prévia, marque a autorização e clique em Assinar."
            } catch { status = message(error) }
        }
    }

    /// The prepared preview, not the original, is on screen.
    private var previewShown = false

    /// The stamp was picked up in the preview: back to the original, in the same spot, until it is dropped.
    private func grab() -> Bool {
        guard !busy, signed == nil, let original else { return false }
        prepared = nil
        authorized = false
        if previewShown { pdfView.replaceKeepingPosition(PDFDocument(data: original)) }
        previewShown = false
        status = "Solte a assinatura no novo local."
        return true
    }

    private func resetReview() {
        if placing { pdfView.stopPlacing(); placing = false }
        pdfView.clearPlaced()
        prepared = nil
        authorized = false
        if signed == nil, previewShown, let original { pdfView.replaceKeepingPosition(PDFDocument(data: original)) }
        previewShown = false
    }

    // MARK: Signing

    func sign() {
        guard canSign, let prepared, let selected else { return }
        self.prepared = nil // Consumed before signing: an uncertain signature is never retried.
        pdfView.clearPlaced()
        authorized = false
        busy = true
        status = selected.source == .vidaas ? "Autorize a assinatura no VIDaaS Connect. Aguarde a conclusão sem repetir o pedido."
            : "Assinando com o certificado do Keychain. Se o macOS pedir, autorize o uso da chave."
        let (id, source) = (selected.identity.id, selected.source)
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached { () -> Data in
                    let preparation = try LocalPDFSignaturePreparation(pdf: prepared.pdf, byteRange: prepared.range)
                    let identity = try LocalPDFSigner.current(id, from: source)
                    let signed = try LocalPDFSigner.sign(preparation, with: identity)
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
                status = "PDF assinado. Integridade e certificado signatário conferidos neste computador."
                if rememberAsDefault, !selectedIsDefault { preferences.remember(selected.asDefault); rememberAsDefault = false }
                save()
            } catch {
                status = message(error) + " Para tentar de novo, posicione a assinatura outra vez."
                if let original { pdfView.replaceKeepingPosition(PDFDocument(data: original)) }
                previewShown = false
            }
        }
    }

    func save() {
        guard let signed else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "documento") + "-assinado.pdf"
        if let folder = fileURL?.deletingLastPathComponent() { panel.directoryURL = folder }
        guard panel.runModal() == .OK, let url = panel.url else { status = "PDF assinado, ainda não salvo. Use Salvar PDF assinado."; return }
        do {
            try signed.write(to: url, options: .atomic)
            status = "PDF assinado salvo em \(url.lastPathComponent)."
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
