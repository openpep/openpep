// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import OpenPEPAssinador

/// A PDF from outside the record waiting to be signed for a patient ("Assinar PDF e importar…").
struct LoosePDFSigning: Identifiable {
    let id = UUID()
    let patient: PatientSummary
    let encounterID: String?
    let name: String
    let data: Data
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
        let file = folder.appending(path: LoosePDF.signedName(for: originalName))
        do { try signed.write(to: file, options: [.withoutOverwriting]) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
        return file
    }

    static func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
}
