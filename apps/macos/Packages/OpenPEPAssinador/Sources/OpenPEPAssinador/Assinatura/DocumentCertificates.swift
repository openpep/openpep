// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Security

// LocalPDFSigner.swift and ICPBrasil.swift come from apps/openpep-rx (local/ and mac/), shared with the
// OpenPEP Assinador; the ICP-Brasil roots and intermediates come from apps/openpep-rx/assets/icp-brasil.

extension LocalSignerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidPDF: "Não foi possível preparar ou verificar o PDF. O documento não foi emitido."
        case .message(let text): text
        }
    }
}

/// A certificate offered to sign a document, from VIDaaS Connect or from this Mac's keychain (an A1),
/// with the offline ICP-Brasil decision of ICPBrasil.swift: signatures, dates and issuers, no revocation or policy.
public struct DocumentCertificate: Identifiable, Sendable {
    public let identity: LocalPDFSigner.Identity
    public let source: LocalPDFSigner.Source
    public let icp: Bool
    public var id: String { identity.id }

    public init(identity: LocalPDFSigner.Identity, source: LocalPDFSigner.Source, icp: Bool) { self.identity = identity; self.source = source; self.icp = icp }

    public static func anchors(bundle: Bundle = AssinadorResources.bundle) throws -> ICPBrasil.Anchors {
        guard let folder = bundle.resourceURL?.appendingPathComponent("icp-brasil", isDirectory: true) else {
            throw LocalSignerError.message("Cadeias ICP-Brasil ausentes do aplicativo.")
        }
        return try ICPBrasil.load(folder: folder)
    }

    /// From the keychain only ICP-Brasil certificates are offered, as in the OpenPEP Assinador; VIDaaS lists all of its own
    /// in OpenPEP and OpenPEP Rx, and only ICP-Brasil ones in the OpenPEP Assinador.
    public static func list(_ source: LocalPDFSigner.Source, anchors: ICPBrasil.Anchors) async throws -> [DocumentCertificate] {
        try await Task.detached(priority: .userInitiated) { try listNow(source, anchors: anchors) }.value
    }

    private static func listNow(_ source: LocalPDFSigner.Source, anchors: ICPBrasil.Anchors) throws -> [DocumentCertificate] {
        try LocalPDFSigner.identities(from: source).map { identity in
            let chain = LocalPDFSigner.chain(of: identity.certificate)
            return DocumentCertificate(identity: identity, source: source,
                icp: ICPBrasil.chains(identity.certificate, extra: Array(chain.dropFirst()), anchors: anchors))
        }.filter { source == .vidaas && !AssinadorResources.standalone || $0.icp }
    }

    /// The certificates of both sources, for screens that only show or pick names, read away from the main thread and
    /// the keychain first: it answers at once, while a VIDaaS Connect that is open but not answering can hold the token
    /// query for half a minute. `update` gets what was found so far after each source. Each source is read on its own:
    /// a keychain that cannot be read never hides VIDaaS, and the VIDaaS error is thrown only when nothing at all is found.
    @MainActor public static func allIdentities(bundle: Bundle = AssinadorResources.bundle, update: ([LocalPDFSigner.Identity]) -> Void) async throws {
        let anchors = Result { try anchors(bundle: bundle) }
        var found: [LocalPDFSigner.Identity] = []
        var vidaasError: Error?
        for source in [LocalPDFSigner.Source.keychain, .vidaas] {
            do {
                found += try await Task.detached(priority: .userInitiated) {
                    source == .vidaas ? try LocalPDFSigner.identities(from: .vidaas)
                        : try listNow(.keychain, anchors: anchors.get()).map(\.identity)
                }.value
                update(found)
            } catch {
                if source == .vidaas { vidaasError = error }
            }
        }
        if found.isEmpty, let vidaasError { throw vidaasError }
    }
}

extension DocumentCertificate {
    private var notAfter: Date? { ICPBrasil.Certificate(identity.certificate)?.notAfter }
    /// Issuing CA and validity, to tell apart two certificates of the same holder.
    public var detail: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "pt_BR")
        format.dateFormat = "MM/yyyy"
        return [issuer, notAfter.map { "válido até " + format.string(from: $0) }].compactMap { $0 }.joined(separator: " · ")
    }
    public var expiryNotice: String? { notAfter.flatMap { Self.expiryNotice($0) } }
    /// The issuing CA's common name, as the system reads it.
    private var issuer: String? {
        guard let certificate = SecCertificateCreateWithData(nil, identity.certificate as CFData),
              let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1IssuerName] as CFArray, nil) as? [String: Any],
              let issuer = values[kSecOIDX509V1IssuerName as String] as? [String: Any],
              let parts = issuer[kSecPropertyKeyValue as String] as? [[String: Any]] else { return nil }
        return parts.first { ($0[kSecPropertyKeyLabel as String] as? String) == (kSecOIDCommonName as String) }?[kSecPropertyKeyValue as String] as? String
    }
    /// A warning for a certificate that has expired or expires within 30 days.
    public static func expiryNotice(_ notAfter: Date, now: Date = Date()) -> String? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "pt_BR")
        format.dateFormat = "dd/MM/yyyy"
        let date = format.string(from: notAfter)
        if notAfter < now { return "Este certificado venceu em \(date). Renove-o com a sua autoridade certificadora." }
        let days = Int((notAfter.timeIntervalSince(now) / 86_400).rounded(.up))
        guard days <= 30 else { return nil }
        return "Este certificado vence em \(days) \(days == 1 ? "dia" : "dias"), em \(date)."
    }
}

/// The visible signature of apps/openpep-rx (PDFPreparer.swift, PlacementView.swift and the bundle written by
/// apps/openpep-rx/scripts/build-openpep-prepare.mjs), with this module's resources.
public enum DocumentStamp {
    public static let size: CGFloat = 160
    public static let files = ["assets/fonts/pdf/inter-400-latin.ttf": "inter-400-latin.ttf", "assets/fonts/pdf/inter-500-latin.ttf": "inter-500-latin.ttf",
                        "assets/icp-brasil/ICP-Brasil_Vertical_Positiva.png": "icp-brasil/ICP-Brasil_Vertical_Positiva.png",
                        "assets/openpep-mark.png": "openpep-mark.png"]

    @MainActor public static func preparer(bundle: Bundle = AssinadorResources.bundle) throws -> PDFPreparer {
        guard let resources = bundle.resourceURL,
              FileManager.default.fileExists(atPath: resources.appendingPathComponent("AssinaturaPDF/assinatura-pdf.js").path) else {
            throw LocalSignerError.message("A assinatura visível está ausente do aplicativo.")
        }
        return PDFPreparer(script: resources.appendingPathComponent("AssinaturaPDF/assinatura-pdf.js"),
                           assets: files.mapValues { resources.appendingPathComponent($0) })
    }

    /// The bytes to sign, with or without a stamp. With `dated`, as in the OpenPEP Assinador, one instant goes to the stamp's
    /// date line and the PDF's /M; the signature then also gets the CMS signing time (LocalPDFSigner.sign(signingTime:)).
    @MainActor public static func prepare(_ pdf: Data, appearance: PDFPreparer.Appearance?, dated: Bool, with preparer: PDFPreparer,
                                   now: Date = Date(), profile: SignatureProfile? = nil) async throws -> LocalPDFSignaturePreparation {
        var appearance = appearance
        if dated { appearance?.time = PDFPreparer.stampTime(now) }
        let prepared = if let profile { try await preparer.prepare(pdf, options: profile.options(appearance: appearance, date: now, dated: dated)) }
            else { try await preparer.prepare(pdf, appearance: appearance, date: now, dated: dated) }
        return try LocalPDFSignaturePreparation(pdf: prepared.pdf, byteRange: prepared.range)
    }

    /// The ICP-Brasil mark only when the chain was checked; otherwise the OpenPEP mark.
    public static func logo(icp: Bool, bundle: Bundle = AssinadorResources.bundle) -> NSImage? {
        bundle.resourceURL.flatMap { NSImage(contentsOf: $0.appendingPathComponent(icp ? "icp-brasil/ICP-Brasil_Vertical_Positiva.png" : "openpep-mark.png")) }
    }

    public static func brand(_ source: LocalPDFSigner.Source) -> String {
        (source == .vidaas ? "VIDaaS" : "Certificado A1") + (AssinadorResources.standalone ? " · OpenPEP Assinador" : " · OpenPEP")
    }
}
