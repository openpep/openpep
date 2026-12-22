// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import CoreText
import PDFKit
import SwiftUI

/// Typesets the full text into A4 pages. The same bytes drive preview, archival and printing.
public enum ClinicalDocumentPDF {
    public static let trialFooter = "OpenPEP · ensaio sintético · conferir assinatura no arquivo"
    public static func make(title: String, patientName: String, professional: String, body: String, doctorIdentity: DoctorDocumentIdentity? = nil, date: Date = Date(), footer: String = trialFooter) throws -> Data {
        guard !body.contains(PrescriptionDraftMarker.text) else { throw CockpitError.message("Revise esta receita na lista de medicamentos para gerar os formulários correspondentes.") }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ConsultationFieldsError.emptyDocument }
        guard body.utf8.count <= 300_000, title.count <= 300, patientName.count <= 500,
              professional.count <= 500 else { throw ConsultationFieldsError.tooLarge }
        let parts = DocumentPages.split(body).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if parts.count > 1 {
            let combined = PDFDocument()
            for part in parts {
                let data = try make(title: title, patientName: patientName, professional: professional,
                                    body: part, doctorIdentity: doctorIdentity, date: date, footer: footer)
                guard let pdf = PDFDocument(data: data) else { throw ConsultationFieldsError.emptyDocument }
                for index in 0..<pdf.pageCount { if let page = pdf.page(at: index) { combined.insert(page, at: combined.pageCount) } }
                guard combined.pageCount <= 250 else { throw ConsultationFieldsError.tooLarge }
            }
            guard let result = combined.dataRepresentation() else { throw ConsultationFieldsError.emptyDocument }
            return result
        }
        var body = parts.first ?? ""
        var title = title
        if title == "Receituário" || title == "Receituário Especial" {
            let prescription = PrescriptionPage(text: body)
            if !prescription.legacy {
                title = prescription.special ? "Receituário Especial" : "Receituário"
                body = body.components(separatedBy: "\n\n").dropFirst().joined(separator: "\n\n")
            }
        }
        guard !body.isEmpty else { throw ConsultationFieldsError.emptyDocument }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 8
        let text = NSMutableAttributedString(string: title + "\n", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 19), .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph,
        ])
        text.append(NSAttributedString(string: "Paciente: \(patientName)\nData: \(date.formatted(date: .numeric, time: .shortened))\n"
                                       + "\n",
                                       attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black,
                                                    .paragraphStyle: paragraph]))
        text.append(formattedBody(body, paragraph: paragraph))
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { throw ConsultationFieldsError.emptyDocument }
        var offset = 0
        var frames: [CTFrame] = []
        let expandedFooter = doctorIdentity.map { !$0.contactText.isEmpty || $0.signaturePNG != nil } ?? false
        let footerHeight: CGFloat = expandedFooter ? 230 : 148
        let path = CGPath(rect: CGRect(x: 48, y: footerHeight, width: page.width - 96, height: page.height - footerHeight - 48), transform: nil)
        while offset < text.length {
            guard frames.count < 250 else { throw ConsultationFieldsError.tooLarge }
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else { throw ConsultationFieldsError.tooLarge }
            frames.append(frame)
            offset += visible.length
        }
        for (index, frame) in frames.enumerated() {
            context.beginPDFPage(nil)
            CTFrameDraw(frame, context)
            if index == frames.count - 1 {
                let lineY: CGFloat = expandedFooter ? 146 : 106
                if let data = doctorIdentity?.signaturePNG, let image = NSImage(data: data),
                   let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let scale = min(190 / CGFloat(cgImage.width), 58 / CGFloat(cgImage.height))
                    let size = CGSize(width: CGFloat(cgImage.width) * scale, height: CGFloat(cgImage.height) * scale)
                    context.draw(cgImage, in: CGRect(x: (page.width - size.width) / 2, y: lineY + 8, width: size.width, height: size.height))
                }
                context.setStrokeColor(NSColor.black.cgColor)
                context.setLineWidth(0.5)
                context.move(to: CGPoint(x: 148, y: lineY))
                context.addLine(to: CGPoint(x: page.width - 148, y: lineY))
                context.strokePath()
                let signature = NSAttributedString(
                    string: professional.isEmpty ? "Nome do médico e assinatura" : professional,
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black])
                let signaturePath = CGPath(rect: CGRect(x: 48, y: lineY - 51, width: page.width - 96, height: 43), transform: nil)
                let centered = NSMutableAttributedString(attributedString: signature)
                let alignment = NSMutableParagraphStyle()
                alignment.alignment = .center
                centered.addAttribute(.paragraphStyle, value: alignment, range: NSRange(location: 0, length: centered.length))
                CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(centered), CFRange(location: 0, length: 0), signaturePath, nil), context)
                if let contact = doctorIdentity?.contactText, !contact.isEmpty {
                    let value = NSAttributedString(string: contact, attributes: [
                        .font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.black, .paragraphStyle: alignment])
                    let path = CGPath(rect: CGRect(x: 48, y: 35, width: page.width - 96, height: 60), transform: nil)
                    CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(value), CFRange(location: 0, length: 0), path, nil), context)
                }
            }
            let footer = NSAttributedString(string: "\(footer) · página \(index + 1) de \(frames.count)",
                                            attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.black])
            context.textPosition = CGPoint(x: 48, y: expandedFooter ? 18 : 32)
            CTLineDraw(CTLineCreateWithAttributedString(footer), context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// Ordinary text stays ordinary. A small Markdown subset adds headings, emphasis and lists without HTML or remote resources.
    private static func formattedBody(_ body: String, paragraph: NSParagraphStyle) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        for line in body.components(separatedBy: "\n") {
            if MedicationCatalogMetadata.read(line) != nil { continue }
            var content = line
            var heading = false
            for prefix in ["### ", "## ", "# "] where content.hasPrefix(prefix) {
                content = String(content.dropFirst(prefix.count))
                heading = true
                break
            }
            if content.hasPrefix("- ") { content = "• " + content.dropFirst(2) }
            let parsed = (try? AttributedString(markdown: content,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(content)
            for run in parsed.runs {
                let value = String(parsed[run.range].characters) + (run.link.map { " (" + $0.absoluteString + ")" } ?? "")
                let strong = heading || run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
                let italic = run.inlinePresentationIntent?.contains(.emphasized) == true
                var font = strong ? NSFont.boldSystemFont(ofSize: heading ? 14 : 12) : NSFont.systemFont(ofSize: 12)
                if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                result.append(NSAttributedString(string: value, attributes: [
                    .font: font, .foregroundColor: NSColor.black, .paragraphStyle: paragraph,
                ]))
            }
            result.append(NSAttributedString(string: "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 12), .paragraphStyle: paragraph,
            ]))
        }
        return result
    }

}

public struct ClinicalPDFPreview: NSViewRepresentable {
    public let data: Data

    public init(data: Data) { self.data = data }
    public func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.document = PDFDocument(data: data)
        return view
    }
    public func updateNSView(_ view: PDFView, context: Context) {
        // The sheet owns an immutable snapshot; never regenerate a PDF during printing.
    }
}
