// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import PDFKit

/// A PDF from outside the record waiting to be signed for a patient ("Assinar PDF e importar…").
struct LoosePDFSigning: Identifiable {
    let id = UUID()
    let patient: PatientSummary
    let encounterID: String?
    let name: String
    let data: Data

    static let maximumBytes = 20 * 1_024 * 1_024
    static let maximumPages = 50

    /// The limits of the OpenPEP Assinador. A PDF that already carries a signature is refused: preparing it would
    /// rewrite the file and break that signature.
    static func refusal(for data: Data) -> String? {
        guard data.count <= maximumBytes, data.starts(with: Data("%PDF-".utf8)) else { return "Escolha um PDF de até 20 MB." }
        guard let document = PDFDocument(data: data), !document.isEncrypted,
              (1...maximumPages).contains(document.pageCount) else { return "PDF não aceito. Use um PDF sem senha, com até 50 páginas." }
        if data.range(of: Data("/ByteRange".utf8)) != nil { return "Este PDF já tem assinatura digital e não pode ser assinado de novo aqui." }
        return nil
    }
}

/// The signed copy of a loose PDF, imported once the signing sheet closes.
struct SignedPDFImport {
    let file: URL
    let patient: PatientSummary
    let encounterID: String?
}

/// The signed copy waits for the import in a private temporary folder, removed once the import ends, succeeds or
/// is abandoned; the original chosen file is never written.
enum SignedPDFStaging {
    static func stage(_ signed: Data, originalName: String, in parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let folder = parent.appending(path: "openpep-assinado-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = folder.appending(path: signedName(for: originalName))
        do { try signed.write(to: file, options: [.withoutOverwriting]) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
        return file
    }

    /// "exame.pdf" becomes "exame-assinado.pdf".
    static func signedName(for originalName: String) -> String {
        let base = (originalName as NSString).deletingPathExtension
        return (base.isEmpty ? "documento" : base) + "-assinado.pdf"
    }

    static func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
}
