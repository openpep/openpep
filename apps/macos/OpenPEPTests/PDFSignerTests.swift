// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
@testable import OpenPEPAssinador
import AppKit
import PDFKit
import SwiftUI
import Testing
@testable import OpenPEP
@testable import OpenPEPDocumentos

/// The Assinador section offers the signed copy under the name the patient import also uses.
@MainActor
struct PDFSignerTests {
    @Test func theSignedCopyKeepsTheOriginalNameWithASuffix() {
        #expect(SignedPDFStaging.signedName(for: "declaracao.pdf") == "declaracao-assinado.pdf")
        #expect(SignedPDFStaging.signedName(for: "exame.2026.pdf") == "exame.2026-assinado.pdf")
    }

    /// The date option, as in the OpenPEP Assinador: on until turned off, and kept.
    @Test func theDateOptionStartsOnAndIsKept() throws {
        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(SigningCertificateMemory(defaults: defaults).includesTime)
        SigningCertificateMemory(defaults: defaults).includesTime = false
        #expect(!SigningCertificateMemory(defaults: defaults).includesTime)
    }

    /// The stamp sizes of the OpenPEP Assinador: Pequena until another is chosen, kept, and never an unknown width.
    @Test func theStampSizeStartsSmallAndIsKept() throws {
        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(SigningCertificateMemory.stampSizes.map(\.1) == [140, 180, 230])
        #expect(SigningCertificateMemory(defaults: defaults).stampSize == 140)
        SigningCertificateMemory(defaults: defaults).stampSize = 230
        #expect(SigningCertificateMemory(defaults: defaults).stampSize == 230)
        defaults.set(999.0, forKey: SigningCertificateMemory.stampSizeKey)
        #expect(SigningCertificateMemory(defaults: defaults).stampSize == 140)
    }

    /// Another size in the confirmation keeps the stamp's centre, and never lets it leave the page.
    @Test func resizingKeepsTheCentreInsideThePage() {
        let placed = PlacementView.Placement(page: 2, x: 0.4, y: 0.5, width: 0.2, height: 0.05)
        let larger = LocalDocumentSigningView.resized(placed, by: 1.5)
        #expect(larger.page == 2)
        #expect(abs(larger.width - 0.3) < 1e-9 && abs(larger.height - 0.075) < 1e-9)
        #expect(abs((larger.x + larger.width / 2) - 0.5) < 1e-9 && abs((larger.y + larger.height / 2) - 0.525) < 1e-9)
        let corner = LocalDocumentSigningView.resized(.init(page: 1, x: 0.8, y: 0.95, width: 0.2, height: 0.05), by: 1.6)
        #expect(corner.x >= 0 && corner.x + corner.width <= 1 + 1e-9 && corner.y + corner.height <= 1 + 1e-9)
    }

    /// The confirmation draws its question, the discreet size choice when there is a stamp, and its three buttons.
    @Test(arguments: [true, false])
    func theConfirmationOffersTheSizeOnlyWithAStamp(stamped: Bool) async throws {
        var size: CGFloat = 140
        let sheet = SigningReviewSheet(title: "declaracao-sintetica.pdf",
            message: "Como MEDICA SINTETICA, com a marca na página 1. O VIDaaS ou o macOS podem pedir autorização. A assinatura não pode ser desfeita.",
            size: stamped ? Binding(get: { size }, set: { size = $0 }) : nil, canSign: true,
            onSign: {}, onAdjust: {}, onCancel: {})
        let host = NSHostingView(rootView: sheet)
        #expect(host.fittingSize.width <= 380)
        let (view, window) = Self.host(AnyView(sheet), width: 380, height: host.fittingSize.height)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        _ = try Self.snapshot(view, name: "confirmacao-" + (stamped ? "com-selo" : "sem-selo"))
        // The size row adds height only when there is a stamp to resize.
        let plain = NSHostingView(rootView: SigningReviewSheet(title: sheet.title, message: sheet.message, size: nil,
            canSign: true, onSign: {}, onAdjust: {}, onCancel: {}))
        #expect((host.fittingSize.height > plain.fittingSize.height) == stamped)
    }

    /// The certificate help fits the picker's width and draws both parts, A1 and VIDaaS. Drawn alone: the picker
    /// itself would consult this Mac's real certificates.
    @Test func theCertificateHelpFitsThePicker() async throws {
        let help = CertificateHelp().frame(width: 472, alignment: .leading)
        let (view, window) = Self.host(AnyView(help), width: 472, height: 420)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.fittingSize.width <= 472)
        let bitmap = try Self.snapshot(view, name: "ajuda-certificado")
        #expect(Self.ink(in: bitmap, from: 0, to: 0.9, rows: 0.05...0.45) > 0.01)
        #expect(Self.ink(in: bitmap, from: 0, to: 0.9, rows: 0.5...0.95) > 0.01)
    }

    /// With the date, the stamp's line, the PDF's /M and the CMS signing time are all there; without it, none of them.
    /// Signed with a synthetic certificate made for the test and kept in memory.
    @Test(arguments: [true, false])
    func theSignatureIsDatedOnlyWithTheOption(dated: Bool) async throws {
        let pdf = Self.syntheticPDF()
        let page = try #require(PDFDocument(data: pdf)?.page(at: 0)?.bounds(for: .cropBox))
        let appearance = PDFPreparer.Appearance(page: 1, x: 0.5, y: 0.7, width: DocumentStamp.size / page.width,
            height: DocumentStamp.size * 52 / 200 / page.height, name: "Médica Sintética", icp: false, brand: DocumentStamp.brand(.keychain))
        let now = Date(timeIntervalSince1970: 1_797_400_800)
        for stamp in [appearance, nil] {
            let prepared = try await DocumentStamp.prepare(pdf, appearance: stamp, dated: dated, with: try DocumentStamp.preparer(), now: now)
            let identity = try DocumentCertificatesTests.syntheticIdentity()
            let signed = try LocalPDFSigner.sign(prepared, with: identity, signingTime: dated)
            try LocalPDFSigner.verifyPDF(signed, certificate: identity.certificate)

            let text = try #require(String(data: signed, encoding: .isoLatin1))
            #expect((text.range(of: #"/M \(D:\d{14}"#, options: .regularExpression) != nil) == dated, "/M com a data: \(dated)")
            // The CMS is the hex between < and > in /Contents, outside the signed byte range.
            let hex = Array(signed[(prepared.byteRange[1] + 1)..<(prepared.byteRange[2] - 1)])
            let cms = Data(stride(from: 0, to: hex.count - 1, by: 2).compactMap { i in
                UInt8(String(decoding: hex[i...i + 1], as: UTF8.self), radix: 16) })
            let signingTimeOID = Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x05])
            #expect((cms.range(of: signingTimeOID) != nil) == dated, "signing time com a data: \(dated)")
            if stamp != nil {
                let shown = PDFDocument(data: signed)?.page(at: 0)?.string ?? ""
                #expect(shown.contains("Assinado digitalmente por"))
                #expect(shown.contains(PDFPreparer.stampTime(now)) == dated, "linha da data: \(dated)")
            }
        }
    }

    /// Selecting the section once left the whole window blank, sidebar included. The window must keep drawing
    /// both the sidebar and the section, with or without a record, before and after a PDF is opened.
    @Test(arguments: [("with-record", 1280.0), ("without-record", 1280.0), ("open-pdf", 1280.0), ("open-pdf", 820.0)])
    func theWindowStillDrawsTheAssinador(host: String, width: Double) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "openpep-signer-view-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (defaults, defaultsName) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: defaultsName) }

        let vault = try VaultReader().open(try VaultCreator().create(
            in: directory,
            identity: VaultCreationIdentity(vaultID: "vlt_0198f5c0-7f36-7b65-9f31-11a0d536a21f",
                                            deviceID: "dev_0198f5c1-0d8f-7f8f-82a2-0e4390d41a22"),
            createdAt: ISO8601DateFormatter().date(from: "2026-09-05T12:00:00Z")!).url)
        let root: ContentView
        switch host {
        case "with-record": root = ContentView(previewVault: vault, previewSelection: .signer)
        case "without-record": root = ContentView(previewVault: nil, previewSelection: .signer)
        default:
            // An empty certificate memory: the test never reads the doctor's session or preferred certificate.
            root = ContentView(previewVault: vault, previewSigner: PDFSignerView(previewName: "declaracao-sintetica.pdf",
                previewPDF: Self.syntheticPDF(), memory: SigningCertificateMemory(defaults: defaults)))
        }
        let (view, window) = Self.host(root.defaultAppStorage(defaults), width: width, height: 850)
        defer { window.orderOut(nil) }
        // Long enough for the signature field to be prepared, which may show an error in the bar.
        try await Task.sleep(for: .milliseconds(host == "open-pdf" ? 4000 : 400))
        #expect(view.fittingSize.width <= width, "\(host) \(width): fitting \(view.fittingSize.width)")
        let bitmap = try Self.snapshot(view, name: "assinador-\(host)-\(Int(width))")
        // Sidebar on the left, the section in the middle; both must hold drawn text or shapes, and no error in red.
        let sidebar = Self.ink(in: bitmap, from: 0.02, to: 0.14)
        let section = Self.ink(in: bitmap, from: 0.36, to: 0.90)
        #expect(sidebar > 0.002, "\(host) \(width): sidebar \(sidebar)")
        #expect(section > 0.002, "\(host) \(width): section \(section)")
        #expect(Self.red(in: bitmap) < 0.0005, "\(host) \(width): red \(Self.red(in: bitmap))")
    }

    /// The sheet used for documents and for the loose PDF of a patient keeps its own layout and prepares the
    /// signature: the hint below the certificate appears only once the signature field is ready.
    @Test func theSigningSheetStillPreparesTheSignature() async throws {
        let (defaults, defaultsName) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let pdf = Self.syntheticPDF()
        #expect(PDFDocument(data: pdf)?.string?.contains("Declaração sintética") == true)
        var sheet = LocalDocumentSigningView(title: "declaracao-sintetica.pdf", pdf: pdf, onSigned: { _ in }, onClose: {})
        sheet.memory = SigningCertificateMemory(defaults: defaults)
        let (view, window) = Self.host(sheet, width: 800, height: 760)
        defer { window.orderOut(nil) }
        var bitmap = try Self.snapshot(view, name: "assinatura-folha")
        let deadline = Date().addingTimeInterval(20)
        // The hint's row: left half, just above the bottom padding.
        while Self.ink(in: bitmap, from: 0.03, to: 0.5, rows: 0.92...0.97) < 0.01, Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
            bitmap = try Self.snapshot(view, name: "assinatura-folha")
        }
        #expect(Self.ink(in: bitmap, from: 0.03, to: 0.5, rows: 0.92...0.97) >= 0.01, "the signature field was never prepared")
        #expect(Self.red(in: bitmap) < 0.0005, "red \(Self.red(in: bitmap))")
    }

    /// The sheet used for documents and for the loose PDF of a patient keeps its own layout and becomes signable.
    // MARK: Helpers

    private static func defaults() throws -> (UserDefaults, String) {
        let name = "openpep-signer-view-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.set(false, forKey: AITextSettings.enabledKey)
        return (defaults, name)
    }

    private static func host(_ content: some View, width: Double, height: Double) -> (NSHostingView<AnyView>, NSWindow) {
        let view = NSHostingView(rootView: AnyView(content
            .frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor))))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        view.layoutSubtreeIfNeeded()
        return (view, window)
    }

    private static func snapshot(_ view: NSView, name: String) throws -> NSBitmapImageRep {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let path = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] {
            let folder = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: name + ".png"))
        }
        return bitmap
    }

    /// Share of pixels, in a band, that differ clearly from the band's middle-left pixel (the background).
    private static func ink(in bitmap: NSBitmapImageRep, from start: Double, to end: Double,
                            rows: ClosedRange<Double> = 0...1) -> Double {
        let (width, height) = (bitmap.pixelsWide, bitmap.pixelsHigh)
        let x0 = Int(Double(width) * start), x1 = Int(Double(width) * end)
        let y0 = Int(Double(height) * rows.lowerBound), y1 = Int(Double(height) * rows.upperBound)
        guard let background = bitmap.colorAt(x: x0, y: (y0 + y1) / 2)?.usingColorSpace(.deviceRGB) else { return 0 }
        var inked = 0, total = 0
        for y in stride(from: y0, to: y1, by: 3) {
            for x in stride(from: x0, to: x1, by: 3) {
                total += 1
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let difference = abs(color.redComponent - background.redComponent)
                    + abs(color.greenComponent - background.greenComponent) + abs(color.blueComponent - background.blueComponent)
                if difference > 0.25 { inked += 1 }
            }
        }
        return total == 0 ? 0 : Double(inked) / Double(total)
    }

    /// Share of clearly red pixels, as an error message is drawn.
    private static func red(in bitmap: NSBitmapImageRep) -> Double {
        var reds = 0, total = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                total += 1
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.redComponent > 0.6, color.greenComponent < 0.4, color.blueComponent < 0.4 { reds += 1 }
            }
        }
        return total == 0 ? 0 : Double(reds) / Double(total)
    }

    /// One A4 page with synthetic text, drawn as text.
    private static func syntheticPDF() -> Data {
        let page = NSRect(x: 0, y: 0, width: 595, height: 842)
        let text = NSTextView(frame: page)
        text.textContainerInset = NSSize(width: 60, height: 60)
        text.backgroundColor = .white
        text.textStorage?.setAttributedString(NSAttributedString(
            string: "Declaração sintética\n\nDocumento de teste do Assinador, sem dados reais.",
            attributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.black]))
        return text.dataWithPDF(inside: page)
    }
}
