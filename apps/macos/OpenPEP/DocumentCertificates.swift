// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

// LocalPDFSigner.swift and ICPBrasil.swift come from apps/openpep-rx (local/ and mac/), shared with the
// OpenPEP Assinador; the ICP-Brasil roots and intermediates come from apps/openpep-rx/assets/icp-brasil.

extension LocalSignerError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidPDF: CockpitError.invalidPDF.errorDescription
        case .message(let text): text
        }
    }
}

/// A certificate offered to sign a document, from VIDaaS Connect or from this Mac's keychain (an A1),
/// with the offline ICP-Brasil decision of ICPBrasil.swift: signatures, dates and issuers, no revocation or policy.
struct DocumentCertificate: Identifiable, Sendable {
    let identity: LocalPDFSigner.Identity
    let source: LocalPDFSigner.Source
    let icp: Bool
    var id: String { identity.id }
    var label: String { identity.name + (source == .keychain ? " (Keychain)" : "") }

    static func anchors(bundle: Bundle = .main) throws -> ICPBrasil.Anchors {
        guard let folder = bundle.resourceURL?.appendingPathComponent("icp-brasil", isDirectory: true) else {
            throw LocalSignerError.message("Cadeias ICP-Brasil ausentes do aplicativo.")
        }
        return try ICPBrasil.load(folder: folder)
    }

    /// From the keychain only ICP-Brasil certificates are offered, as in the OpenPEP Assinador; VIDaaS lists all of its own.
    static func list(_ source: LocalPDFSigner.Source, anchors: ICPBrasil.Anchors) async throws -> [DocumentCertificate] {
        try await Task.detached(priority: .userInitiated) {
            try LocalPDFSigner.identities(from: source).map { identity in
                let chain = LocalPDFSigner.chain(of: identity.certificate)
                return DocumentCertificate(identity: identity, source: source,
                    icp: ICPBrasil.chains(identity.certificate, extra: Array(chain.dropFirst()), anchors: anchors))
            }.filter { source == .vidaas || $0.icp }
        }.value
    }

    /// Every certificate with a usable key, VIDaaS first, for screens that only show or pick names.
    static func allIdentities() throws -> [LocalPDFSigner.Identity] {
        try LocalPDFSigner.identities(from: .vidaas) + LocalPDFSigner.identities(from: .keychain)
    }
}
