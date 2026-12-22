// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import OpenPEPAssinador
import AppKit
import CoreText
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import OpenPEPDocumentos

struct PreparedClinicalDocument: Identifiable, Codable {
    let id: UUID
    let title: String
    let data: Data
    let sourceText: String
    let professional: String
    let doctorIdentity: DoctorDocumentIdentity?
    let createdAt: Date
    let pdfIdentity: RawAssetCreationIdentity
    let sourceIdentity: RawAssetCreationIdentity

    init(title: String, data: Data, sourceText: String = "", professional: String = "", doctorIdentity: DoctorDocumentIdentity? = nil, createdAt: Date = Date()) throws {
        self.id = UUID()
        self.title = title
        self.data = data
        self.sourceText = sourceText
        self.professional = professional
        self.doctorIdentity = doctorIdentity
        self.createdAt = createdAt
        pdfIdentity = try .generate(at: createdAt)
        sourceIdentity = try .generate(at: createdAt)
    }
}

struct PreparedDocumentView: View {
    let document: PreparedClinicalDocument
    var isArchived = false
    let onClose: () -> Void
    @State private var message: String?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(document.title).font(.title2)
                    Text("Confira todas as páginas antes de imprimir.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Fechar", action: onClose).keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            ClinicalPDFPreview(data: document.data)
                .accessibilityLabel("Prévia paginada do documento")
            Divider()
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).padding(8) }
            if let message { Text(message).foregroundStyle(.secondary).padding(8) }
            HStack {
                if isArchived {
                    Label("Guardado no Histórico", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                Button("Exportar PDF…", action: export)
                Spacer()
                Button("Imprimir…", systemImage: "printer", action: printDocument)
                    .keyboardShortcut("p")
                    .buttonStyle(.borderedProminent)
            }.padding(18)
        }
        .frame(minWidth: 560, idealWidth: 800, minHeight: 600, idealHeight: 800)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = document.title + ".pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try document.data.write(to: url, options: .atomic)
            error = nil
            message = "PDF exportado."
        } catch { self.error = error.localizedDescription }
    }

    private func printDocument() {
        guard let pdf = PDFDocument(data: document.data),
              let operation = pdf.printOperation(for: NSPrintInfo.shared, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
            error = "Não foi possível preparar a impressão do PDF."
            return
        }
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        if operation.run() {
            message = "Trabalho encaminhado ao sistema de impressão."
        }
    }
}

extension LocalDocumentSigningView {
    /// A document prepared by the app keeps its source text and authorship next to the signed bytes.
    init(document: PreparedClinicalDocument, onSigned: @escaping (PreparedClinicalDocument) async throws -> Void, onClose: @escaping () -> Void) {
        self.init(title: document.title, pdf: document.data, onSigned: { data in
            try await onSigned(PreparedClinicalDocument(title: document.title, data: data, sourceText: document.sourceText,
                professional: document.professional, doctorIdentity: document.doctorIdentity, createdAt: document.createdAt))
        }, onClose: onClose)
    }
}
