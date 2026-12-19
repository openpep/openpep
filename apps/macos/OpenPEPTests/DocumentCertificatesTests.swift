// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Security
import Testing
@testable import OpenPEP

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

    /// The test host is the sandboxed app, so this reads the keychain under the same entitlements. Only listing:
    /// signing with a real A1 is left to a manual test.
    @Test func theKeychainCanBeListedInsideTheSandboxAndOffersOnlyICPBrasil() async throws {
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
}
