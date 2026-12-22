// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import PDFKit

/// A PDF that came from outside the app, to be signed.
public enum LoosePDF {
    public static let maximumBytes = 20 * 1_024 * 1_024
    public static let maximumPages = 50

    /// The limits of the OpenPEP Assinador. A PDF that already carries a signature is refused: preparing it would
    /// rewrite the file and break that signature.
    public static func refusal(for data: Data) -> String? {
        guard data.count <= maximumBytes, data.starts(with: Data("%PDF-".utf8)) else { return "Escolha um PDF de até 20 MB." }
        guard let document = PDFDocument(data: data), !document.isEncrypted,
              (1...maximumPages).contains(document.pageCount) else { return "PDF não aceito. Use um PDF sem senha, com até 50 páginas." }
        if data.range(of: Data("/ByteRange".utf8)) != nil { return "Este PDF já tem assinatura digital e não pode ser assinado de novo aqui." }
        return nil
    }

    /// "exame.pdf" becomes "exame-assinado.pdf".
    public static func signedName(for originalName: String) -> String {
        let base = (originalName as NSString).deletingPathExtension
        return (base.isEmpty ? "documento" : base) + "-assinado.pdf"
    }
}
