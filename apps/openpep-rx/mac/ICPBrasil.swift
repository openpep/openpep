// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Security

/// Same decision as local/icp-brasil.mjs: the ICP-Brasil mark goes into the stamp only when the signer
/// certificate, not itself a CA, chains offline to one of the embedded AC Raiz on the given date.
/// No revocation or policy check. tests/mac-app.test.js compares both implementations.
enum ICPBrasil {
    struct Anchors: @unchecked Sendable {
        let roots: [SecCertificate]
        let intermediates: [SecCertificate]
    }

    static func certificates(pem: String) -> [SecCertificate] {
        pem.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().compactMap { block in
            guard let body = block.components(separatedBy: "-----END CERTIFICATE-----").first,
                  let der = Data(base64Encoded: body.filter { !$0.isWhitespace }) else { return nil }
            return SecCertificateCreateWithData(nil, der as CFData)
        }
    }

    /// The roots in assets/icp-brasil/ac-raiz and the intermediates of ac-intermediarias.crt, copied into the app.
    static func load(from resources: URL) throws -> Anchors {
        let folder = resources.appendingPathComponent("assets/icp-brasil")
        let rootFiles = try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("ac-raiz"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "crt" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let roots = try rootFiles.flatMap { certificates(pem: try String(contentsOf: $0, encoding: .utf8)) }
        let intermediates = certificates(pem: try String(contentsOf: folder.appendingPathComponent("ac-intermediarias.crt"), encoding: .utf8))
        guard !roots.isEmpty, !intermediates.isEmpty else { throw LocalSignerError.message("Cadeias ICP-Brasil ausentes do aplicativo.") }
        return Anchors(roots: roots, intermediates: intermediates)
    }

    static func isCA(_ certificate: SecCertificate) -> Bool {
        let key = kSecOIDBasicConstraints as String
        guard let values = SecCertificateCopyValues(certificate, [key] as CFArray, nil) as? [String: Any],
              let entry = values[key] as? [String: Any], let fields = entry[kSecPropertyKeyValue as String] as? [[String: Any]] else { return false }
        return fields.contains { ($0[kSecPropertyKeyLabel as String] as? String) == "Certificate Authority" && ($0[kSecPropertyKeyValue as String] as? String) == "Yes" }
    }

    /// `extra` are certificates found next to the signer (the keychain chain); the embedded intermediates complete it.
    static func chains(_ leaf: Data, extra: [Data] = [], anchors: Anchors, at date: Date = Date()) -> Bool {
        guard let certificate = SecCertificateCreateWithData(nil, leaf as CFData), !isCA(certificate) else { return false }
        let pool = [certificate] + extra.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) } + anchors.intermediates
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(pool as CFArray, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let trust,
              SecTrustSetAnchorCertificates(trust, anchors.roots as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustSetVerifyDate(trust, date as CFDate) == errSecSuccess else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }
}
