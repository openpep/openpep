// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
@testable import OpenPEPAssinador
import Foundation
import PDFKit
import Security
import Testing
@testable import OpenPEP
@testable import OpenPEPDocumentos

/// The tests run inside the app, so Bundle.main is OpenPEP.app.
/// The signer and the ICP-Brasil check shared with the OpenPEP Assinador (apps/openpep-rx), as built into this app.
/// The ICP-Brasil decision itself is compared with the Node helper in apps/openpep-rx/tests/mac-app.test.js.
struct DocumentCertificatesTests {
    @Test func theAppCarriesTheICPBrasilRootsAndIntermediates() throws {
        let anchors = try DocumentCertificate.anchors()
        #expect(anchors.roots.count == 5)
        #expect(anchors.intermediates.count == 170)
    }

    @Test func aSelfSignedCertificateIsNotICPBrasil() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "openpep-icp-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-outform", "DER", "-out", "cert.der", "-days", "1", "-subj", "/CN=OpenPEP Synthetic Certificate"]
        process.currentDirectoryURL = root
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let der = try Data(contentsOf: root.appending(path: "cert.der"))
        let anchors = try DocumentCertificate.anchors()
        #expect(!ICPBrasil.chains(der, extra: [], anchors: anchors))
    }

    /// Run signed (with the development team), the test host is the sandboxed app and this reads the keychain under
    /// its entitlements; the unsigned gate runs it without the sandbox. Signing with a real A1 is a manual test.
    @Test func listingTheKeychainDoesNotFailAndOffersOnlyICPBrasil() async throws {
        let certificates = try await DocumentCertificate.list(.keychain, anchors: DocumentCertificate.anchors())
        #expect(certificates.allSatisfy { $0.icp && $0.source == .keychain })
    }

    @Test func sourcesKeepVIDaaSAndKeychainKeysApart() {
        #expect(LocalPDFSigner.acceptsToken("br.com.valid.vidaas.connect.vidaasConnectToken"))
        #expect(LocalPDFSigner.acceptsToken("br.com.valid.vidaas.connect.vidaasConnectToken:session"))
        #expect(!LocalPDFSigner.acceptsToken("com.apple.setoken"))
        #expect(LocalPDFSigner.isKeychainKey([:]))
        #expect(!LocalPDFSigner.isKeychainKey([kSecAttrTokenID as String: "com.apple.setoken"]))
    }

    @Test func sharedSignerErrorsReadAsMessages() {
        #expect(LocalSignerError.invalidPDF.localizedDescription == CockpitError.invalidPDF.errorDescription)
        #expect(LocalSignerError.message("Texto sintético.").localizedDescription == "Texto sintético.")
    }

    /// A document made by the app gets a visible stamp from the bundled assinatura-pdf.js in the app's WebKit,
    /// and is signed and verified with a synthetic certificate held only in memory.
    @MainActor @Test func aClinicalDocumentGetsAVisibleStampAndASignature() async throws {
        let text = "Texto sintético de documento.\n\nSem recomendação clínica."
        let pdf = try ClinicalDocumentPDF.make(title: "Atestado sintético", patientName: "Paciente Sintético", professional: "", body: text, date: Date())
        let preparer = try DocumentStamp.preparer()
        // The stamp keeps local/appearance.mjs's 200 × 52 proportion, at the size the signing view places it.
        let page = try #require(PDFDocument(data: pdf)?.page(at: 0)?.bounds(for: .cropBox))
        let (width, height) = (DocumentStamp.size / page.width, DocumentStamp.size * 52 / 200 / page.height)
        let appearance = PDFPreparer.Appearance(page: 1, x: 0.55, y: 0.75, width: width, height: height,
            name: "Médico Sintético:52998224725", icp: true, brand: DocumentStamp.brand(.keychain))
        let prepared = try await preparer.prepare(pdf, appearance: appearance)
        let preparation = try LocalPDFSignaturePreparation(pdf: prepared.pdf, byteRange: prepared.range)
        let stamped = try #require(PDFDocument(data: prepared.pdf))
        #expect(stamped.pageCount == PDFDocument(data: pdf)?.pageCount)
        #expect(stamped.page(at: 0)?.annotations.contains { $0.fieldName != nil || $0.widgetFieldType == .signature } == true)

        let identity = try Self.syntheticIdentity()
        let signed = try LocalPDFSigner.sign(preparation, with: identity)
        try LocalPDFSigner.verifyPDF(signed, certificate: identity.certificate)
        let (start, end) = (prepared.range[1], prepared.range[2])
        #expect(signed.count == prepared.pdf.count)
        #expect(signed.prefix(start) == prepared.pdf.prefix(start) && signed.suffix(from: end) == prepared.pdf.suffix(from: end))
        #expect(DocumentStamp.logo(icp: true) != nil && DocumentStamp.logo(icp: false) != nil)

        // The stamp is drawn on the page itself, and the review shows the signed pages once the signature is kept.
        let stampText = "Assinado digitalmente por"
        #expect(PDFDocument(data: signed)?.page(at: 0)?.string?.contains(stampText) == true)
        let prepared0 = try PreparedClinicalDocument(title: "Atestado sintético", data: pdf, sourceText: text,
            professional: "", doctorIdentity: nil, createdAt: Date())
        let unsigned = ConsultationDocumentPreview(section: .certificate, title: "Atestado sintético", data: pdf,
            sourceText: text, fingerprint: "sintetico", prepared: prepared0)
        let review = ConsultationReviewPDFModel(documents: [unsigned])
        #expect(review.pdf.page(at: 0)?.string?.contains(stampText) == false)
        review.show([ConsultationDocumentPreview(section: .certificate, title: unsigned.title, data: signed,
            sourceText: text, fingerprint: unsigned.fingerprint, prepared: prepared0)])
        #expect(review.pages.count == 1 && review.pdf.page(at: 0)?.string?.contains(stampText) == true)
        // Printing combines the signed pages; sending writes the signed bytes themselves.
        let signedPreview = ConsultationDocumentPreview(section: .certificate, title: unsigned.title, data: signed,
            sourceText: text, fingerprint: unsigned.fingerprint, prepared: prepared0)
        let printed = try #require(ConsultationDocumentReviewView.combinedPDF([signedPreview]))
        #expect(PDFDocument(data: printed)?.page(at: 0)?.string?.contains(stampText) == true)
        // Reopened for the same content, the review starts from the signed document.
        let reopened = ConsultationDocumentReviewView.reviewed([unsigned], signed: [unsigned.fingerprint: signedPreview])
        #expect(reopened.map(\.data) == [signed])
    }

    static func syntheticIdentity() throws -> LocalPDFSigner.Identity {
        let root = FileManager.default.temporaryDirectory.appending(path: "openpep-stamp-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        for arguments in [["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "cert.pem", "-days", "1", "-subj", "/CN=OpenPEP Synthetic Certificate"],
                          ["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "synthetic.p12", "-passout", "pass:synthetic-test-only"]] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = arguments
            process.currentDirectoryURL = root
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run(); process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        var items: CFArray?
        #expect(SecPKCS12Import(try Data(contentsOf: root.appending(path: "synthetic.p12")) as CFData,
            [kSecImportExportPassphrase: "synthetic-test-only", kSecImportToMemoryOnly: true] as CFDictionary, &items) == errSecSuccess)
        let imported = try #require((items as? [[String: Any]])?.first)
        let identity = try #require(imported[kSecImportItemIdentity as String]) as! SecIdentity
        var certificate: SecCertificate?
        #expect(SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess)
        return .init(reference: identity, certificate: SecCertificateCopyData(try #require(certificate)) as Data, name: "Synthetic")
    }
}
