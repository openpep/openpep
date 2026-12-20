// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import PDFKit
import SwiftUI
import Testing
@testable import OpenPEP

/// The Assinador section offers the signed copy under the name the patient import also uses.
@MainActor
struct PDFSignerTests {
    @Test func theSignedCopyKeepsTheOriginalNameWithASuffix() {
        #expect(SignedPDFStaging.signedName(for: "declaracao.pdf") == "declaracao-assinado.pdf")
        #expect(SignedPDFStaging.signedName(for: "exame.2026.pdf") == "exame.2026-assinado.pdf")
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
