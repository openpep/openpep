// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import CryptoKit
import Foundation
import Security

/// How a health document is signed, following the ITI's guide for developers
/// (https://validar.iti.gov.br/guia-desenvolvedor.html): the OIDs of the document and of the prescriber's
/// registration in the PDF's metadata, and a DocMDP signature that allows no later change.
/// Conformity is only shown by the VALIDAR service accepting a file signed with a real certificate.
public struct SignatureProfile: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case prescription = "2.16.76.1.12.1.1", certificate = "2.16.76.1.12.1.2", exams = "2.16.76.1.12.1.3"
        var name: String {
            switch self {
            case .prescription: "Prescrição de medicamento"
            case .certificate: "Atestado médico"
            case .exams: "Solicitação de exame"
            }
        }
    }
    /// CMS is accepted by VALIDAR; PAdES, with the ICP-Brasil AD-RB policy, is what the guide prefers.
    public enum Format: String, CaseIterable, Sendable { case cms, pades }
    public var kind: Kind?
    public var crm: String
    public var uf: String
    public var specialty: String
    public var format: Format

    public init(kind: Kind?, crm: String, uf: String, specialty: String, format: Format = .cms) {
        self.kind = kind; self.crm = crm; self.uf = uf; self.specialty = specialty; self.format = format
    }
    public var metadata: [String: String] {
        guard let kind else { return [:] }
        var result = [kind.rawValue: kind.name, "2.16.76.1.4.2.2.1": crm, "2.16.76.1.4.2.2.2": uf]
        if !specialty.isEmpty { result["2.16.76.1.4.2.2.3"] = specialty }
        return result
    }
    func options(appearance: PDFPreparer.Appearance?, date: Date, dated: Bool) throws -> String {
        var options: [String: Any] = ["format": format == .pades ? "cades" : "pkcs7", "date": ISO8601DateFormatter().string(from: date),
                                      "signingTime": dated, "certify": true, "info": metadata]
        if let appearance { options["appearance"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(appearance)) }
        return String(decoding: try JSONSerialization.data(withJSONObject: options), as: UTF8.self)
    }
}

/// The CMS of apps/openpep-rx/local/cades.mjs, with the key kept by the keychain or the token: contentType,
/// messageDigest, signing-certificate-v2 and the identifier of the ICP-Brasil PAdES AD-RB v1.3 policy.
public enum PAdESSigner {
    // As in cades.mjs, which records where the policy and its internal hash come from.
    static let policy = (oid: "2.16.76.1.7.1.11.1.3", uri: "http://politicas.icpbrasil.gov.br/PA_PAdES_AD_RB_v1_3.der",
                         sha256: "23e4be4b9b362172e4ebb0e72b86a133ece5aad843d8651c6e38a0ba3f08fc60")

    public static func sign(_ prepared: LocalPDFSignaturePreparation, with identity: LocalPDFSigner.Identity) throws -> Data {
        var key: SecKey?
        guard SecIdentityCopyPrivateKey(identity.reference, &key) == errSecSuccess, let key,
              let certificate = SecCertificateCreateWithData(nil, identity.certificate as CFData), let publicKey = SecCertificateCopyKey(certificate),
              let attributes = SecKeyCopyAttributes(publicKey) as? [String: Any], attributes[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeRSA as String,
              attributes[kSecAttrKeySizeInBits as String] as? Int ?? 0 >= 2048 else {
            throw LocalSignerError.message("A política ICP-Brasil exige um certificado com chave RSA de pelo menos 2048 bits.")
        }
        let content = prepared.content
        let signed = try signedAttributes(content: content, certificate: identity.certificate)
        var issue: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, &issue) as Data? else {
            throw LocalSignerError.message((issue?.takeRetainedValue()).map { "O certificado não assinou: " + (CFErrorCopyDescription($0) as String) } ?? "O certificado não assinou.")
        }
        guard SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil) else { throw LocalSignerError.invalidPDF }
        let id = try DER.issuerAndSerial(identity.certificate)
        let signer = DER.sequence(DER.integer(1), DER.sequence(id.issuer, id.serial), DER.sha256,
            Data([0xa0]) + signed.dropFirst(), DER.sequence(DER.oid("1.2.840.113549.1.1.11"), Data([5, 0])), DER.octets(signature))
        let chain = LocalPDFSigner.chain(of: identity.certificate).reduce(Data(), +)
        let data = DER.sequence(DER.integer(1), DER.tlv(0x31, DER.sha256), DER.sequence(DER.oid("1.2.840.113549.1.7.1")), DER.tlv(0xa0, chain), DER.tlv(0x31, signer))
        let cms = DER.sequence(DER.oid("1.2.840.113549.1.7.2"), DER.tlv(0xa0, data))
        try LocalPDFSigner.verify(cms: cms, content: content, certificate: identity.certificate)
        return try prepared.inserting(cms)
    }

    static func signedAttributes(content: Data, certificate: Data) throws -> Data {
        let id = try DER.issuerAndSerial(certificate)
        func attribute(_ type: String, _ value: Data) -> Data { DER.sequence(DER.oid(type), DER.tlv(0x31, value)) }
        let essID = DER.sequence(DER.octets(Data(SHA256.hash(data: certificate))), DER.sequence(DER.sequence(DER.tlv(0xa4, id.issuer)), id.serial))
        let hash = Data(stride(from: 0, to: 64, by: 2).map { UInt8(policy.sha256.dropFirst($0).prefix(2), radix: 16)! })
        let policyID = DER.sequence(DER.oid(policy.oid), DER.sequence(DER.sha256, DER.octets(hash)),
            DER.sequence(DER.sequence(DER.oid("1.2.840.113549.1.9.16.5.1"), DER.tlv(0x16, Data(policy.uri.utf8)))))
        // DER orders the members of a SET by their encoding.
        return DER.tlv(0x31, [attribute("1.2.840.113549.1.9.3", DER.oid("1.2.840.113549.1.7.1")),
            attribute("1.2.840.113549.1.9.4", DER.octets(Data(SHA256.hash(data: content)))),
            attribute("1.2.840.113549.1.9.16.2.47", DER.sequence(DER.sequence(essID))),
            attribute("1.2.840.113549.1.9.16.2.15", policyID)].sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(), +))
    }
}

/// Just enough DER to write one CMS and read a certificate's issuer and serial.
enum DER {
    static let sha256 = sequence(oid("2.16.840.1.101.3.4.2.1"))
    static func tlv(_ tag: UInt8, _ value: Data) -> Data {
        if value.count < 128 { return Data([tag, UInt8(value.count)]) + value }
        var bytes: [UInt8] = [], length = value.count
        while length > 0 { bytes.insert(UInt8(length & 255), at: 0); length >>= 8 }
        return Data([tag, 0x80 | UInt8(bytes.count)]) + Data(bytes) + value
    }
    static func sequence(_ parts: Data...) -> Data { tlv(0x30, parts.reduce(Data(), +)) }
    static func octets(_ value: Data) -> Data { tlv(4, value) }
    static func integer(_ value: UInt8) -> Data { tlv(2, Data([value])) }
    static func oid(_ text: String) -> Data {
        let parts = text.split(separator: ".").map { Int($0)! }
        return tlv(6, Data(([parts[0] * 40 + parts[1]] + parts.dropFirst(2)).flatMap { value -> [UInt8] in
            var bytes = [UInt8(value & 127)], rest = value >> 7
            while rest > 0 { bytes.insert(UInt8(rest & 127) | 128, at: 0); rest >>= 7 }
            return bytes
        }))
    }
    /// The element at `start`: its tag, where its value begins and where it ends.
    private static func element(_ bytes: [UInt8], _ start: Int) throws -> (tag: UInt8, value: Int, end: Int) {
        guard start + 1 < bytes.count else { throw LocalSignerError.invalidPDF }
        var length = Int(bytes[start + 1]), at = start + 2
        if length >= 128 {
            let count = length & 127
            guard (1...3).contains(count), at + count <= bytes.count else { throw LocalSignerError.invalidPDF }
            length = bytes[at..<(at + count)].reduce(0) { $0 << 8 | Int($1) }; at += count
        }
        guard at + length <= bytes.count else { throw LocalSignerError.invalidPDF }
        return (bytes[start], at, at + length)
    }
    /// Certificate ::= SEQUENCE { tbs SEQUENCE { [0] version?, serial, algorithm, issuer, … } … }
    static func issuerAndSerial(_ certificate: Data) throws -> (issuer: Data, serial: Data) {
        let bytes = [UInt8](certificate)
        let tbs = try element(bytes, element(bytes, 0).value)
        var at = tbs.value, first = try element(bytes, at)
        if first.tag == 0xa0 { at = first.end; first = try element(bytes, at) }
        let algorithm = try element(bytes, first.end), issuer = try element(bytes, algorithm.end)
        guard first.tag == 2, issuer.tag == 0x30, issuer.end <= tbs.end else { throw LocalSignerError.invalidPDF }
        return (Data(bytes[algorithm.end..<issuer.end]), Data(bytes[at..<first.end]))
    }
}
