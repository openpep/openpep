// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Security

/// Same decision as local/icp-brasil.mjs: the ICP-Brasil mark goes into the stamp only when the signer
/// certificate, not itself a CA, chains offline to one of the embedded AC Raiz on the given date.
/// No revocation or policy check. tests/mac-app.test.js compares both implementations. Also compiled into the OpenPEP app (apps/macos).
///
/// The chain is walked here, link by link as in Node (issuer is a CA, names match, signature verifies, dates
/// hold), rather than with SecTrust: SecTrust compares issuer names without folding PrintableString and
/// UTF8String together, and the real hierarchy has a CA (AC SAFEWEB CD V12) whose link only matches that way.
/// Ed448 is not verified (the Security framework lacks it); in ICP-Brasil it is used only by the metrology
/// branch under AC Raiz v6, which certifies measuring instruments, so such chains come out false here.
public enum ICPBrasil {
    public struct Anchors: @unchecked Sendable {
        let roots: [Certificate]
        let intermediates: [Certificate]
        public init(roots: [Data], intermediates: [Data]) {
            self.roots = roots.compactMap(Certificate.init)
            self.intermediates = intermediates.compactMap(Certificate.init)
        }
    }

    public static func certificates(pem: String) -> [Data] {
        pem.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().compactMap { block in
            guard let body = block.components(separatedBy: "-----END CERTIFICATE-----").first else { return nil }
            return Data(base64Encoded: body.filter { !$0.isWhitespace })
        }
    }

    /// The roots in assets/icp-brasil/ac-raiz and the intermediates of ac-intermediarias.crt, copied into the app.
    public static func load(from resources: URL) throws -> Anchors {
        try load(folder: resources.appendingPathComponent("assets/icp-brasil"))
    }

    /// The same files read from an `icp-brasil` folder, as the OpenPEP app (apps/macos) copies it.
    public static func load(folder: URL) throws -> Anchors {
        let rootFiles = try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("ac-raiz"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "crt" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let roots = try rootFiles.flatMap { certificates(pem: try String(contentsOf: $0, encoding: .utf8)) }
        let intermediates = certificates(pem: try String(contentsOf: folder.appendingPathComponent("ac-intermediarias.crt"), encoding: .utf8))
        let anchors = Anchors(roots: roots, intermediates: intermediates)
        guard !anchors.roots.isEmpty, !anchors.intermediates.isEmpty else { throw LocalSignerError.message("Cadeias ICP-Brasil ausentes do aplicativo.") }
        return anchors
    }

    private static let maxDepth = 6

    /// `extra` are certificates found next to the signer (the keychain chain); the embedded intermediates complete it.
    /// `allowCA` exists only for the self-check that runs the embedded CAs themselves as if they were signers.
    public static func chains(_ leaf: Data, extra: [Data] = [], anchors: Anchors, at date: Date = Date(), allowCA: Bool = false) -> Bool {
        guard let signer = Certificate(leaf), allowCA || !signer.isCA, signer.valid(at: date) else { return false }
        let rootSet = Set(anchors.roots.map(\.der))
        let pool = (extra.compactMap(Certificate.init) + anchors.intermediates).filter { !rootSet.contains($0.der) } + anchors.roots
        var current = signer
        for _ in 0..<maxDepth {
            guard let parent = pool.first(where: { $0.der != current.der && current.isIssued(by: $0) }), parent.valid(at: date) else { return false }
            if rootSet.contains(parent.der) { return true }
            current = parent
        }
        return false
    }

    /// The parts of an X.509 certificate the chain walk needs, read from its DER.
    struct Certificate {
        let der: Data
        let tbs: Data
        let signatureAlgorithm: SecKeyAlgorithm?
        let signature: Data
        let issuer: [[String]]
        let subject: [[String]]
        let notBefore: Date
        let notAfter: Date
        let isCA: Bool
        let authorityKeyID: Data?
        let subjectKeyID: Data?
        let key: SecKey?

        init?(_ der: Data) {
            let bytes = [UInt8](der)
            guard let outer = DER.element(bytes, at: 0), outer.tag == 0x30 else { return nil }
            let parts = DER.children(bytes, outer.content)
            guard parts.count == 3, parts[0].tag == 0x30, parts[2].tag == 0x03, parts[2].content.count > 1,
                  let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
            var fields = DER.children(bytes, parts[0].content)
            if fields.first?.tag == 0xa0 { fields.removeFirst() } // version
            guard fields.count >= 6, fields[3].tag == 0x30 else { return nil }
            let validity = DER.children(bytes, fields[3].content)
            guard validity.count == 2, let notBefore = DER.time(bytes, validity[0]), let notAfter = DER.time(bytes, validity[1]),
                  let issuer = DER.name(bytes, fields[2]), let subject = DER.name(bytes, fields[4]) else { return nil }
            self.der = der
            tbs = Data(bytes[parts[0].start..<parts[0].end])
            signatureAlgorithm = DER.algorithm(bytes, parts[1])
            signature = Data(bytes[(parts[2].content.lowerBound + 1)..<parts[2].content.upperBound])
            self.issuer = issuer
            self.subject = subject
            self.notBefore = notBefore
            self.notAfter = notAfter
            key = SecCertificateCopyKey(certificate)
            // Extensions: [3] { SEQUENCE OF { OID, critical?, OCTET STRING } }.
            var extensions: [[UInt8]: ArraySlice<UInt8>] = [:]
            if let wrapper = fields.dropFirst(6).first(where: { $0.tag == 0xa3 }), let list = DER.children(bytes, wrapper.content).first {
                for item in DER.children(bytes, list.content) {
                    let parts = DER.children(bytes, item.content)
                    guard let oid = parts.first, oid.tag == 0x06, let value = parts.last, value.tag == 0x04 else { continue }
                    extensions[Array(bytes[oid.content])] = bytes[value.content]
                }
            }
            // Like OpenSSL's X509_check_ca == 1: basicConstraints cA true and, when keyUsage is present, keyCertSign.
            var ca = false
            if let value = extensions[[0x55, 0x1d, 0x13]], let seq = DER.element(Array(value), at: 0) {
                let inner = Array(value)
                ca = DER.children(inner, seq.content).first.map { $0.tag == 0x01 && inner[$0.content].first.map { $0 != 0 } == true } ?? false
            }
            if ca, let value = extensions[[0x55, 0x1d, 0x0f]], let bits = DER.element(Array(value), at: 0), bits.content.count >= 2 {
                ca = Array(value)[bits.content.lowerBound + 1] & 0x04 != 0
            }
            isCA = ca
            subjectKeyID = extensions[[0x55, 0x1d, 0x0e]].flatMap { value in
                let inner = Array(value)
                return DER.element(inner, at: 0).map { Data(inner[$0.content]) }
            }
            authorityKeyID = extensions[[0x55, 0x1d, 0x23]].flatMap { value in
                let inner = Array(value)
                guard let seq = DER.element(inner, at: 0), let id = DER.children(inner, seq.content).first(where: { $0.tag == 0x80 }) else { return nil }
                return Data(inner[id.content])
            }
        }

        func valid(at date: Date) -> Bool { notBefore <= date && date <= notAfter }

        /// Like Node's issued(): the parent is a CA, the names match, the key identifiers agree, and the signature verifies.
        func isIssued(by parent: Certificate) -> Bool {
            guard parent.isCA, issuer == parent.subject else { return false }
            if let authority = authorityKeyID, let subject = parent.subjectKeyID, authority != subject { return false }
            guard let key = parent.key, let algorithm = signatureAlgorithm, SecKeyIsAlgorithmSupported(key, .verify, algorithm) else { return false }
            return SecKeyVerifySignature(key, algorithm, tbs as CFData, signature as CFData, nil)
        }
    }

    /// Just enough DER to read certificates.
    enum DER {
        struct Element { let tag: UInt8; let start: Int; let content: Range<Int>; var end: Int { content.upperBound } }

        static func element(_ b: [UInt8], at i: Int) -> Element? {
            guard i + 2 <= b.count else { return nil }
            var length = Int(b[i + 1]), p = i + 2
            if length & 0x80 != 0 {
                let n = length & 0x7f
                guard n > 0, n <= 4, p + n <= b.count else { return nil }
                length = b[p..<(p + n)].reduce(0) { $0 << 8 | Int($1) }
                p += n
            }
            guard p + length <= b.count else { return nil }
            return Element(tag: b[i], start: i, content: p..<(p + length))
        }

        static func children(_ b: [UInt8], _ range: Range<Int>) -> [Element] {
            var list: [Element] = [], i = range.lowerBound
            while i < range.upperBound, let next = element(b, at: i), next.end <= range.upperBound { list.append(next); i = next.end }
            return list
        }

        /// UTCTime (YYMMDDHHMMSSZ) or GeneralizedTime (YYYYMMDDHHMMSSZ), as in RFC 5280.
        static func time(_ b: [UInt8], _ e: Element) -> Date? {
            guard let text = String(bytes: b[e.content], encoding: .ascii), text.hasSuffix("Z") else { return nil }
            var digits = String(text.dropLast())
            if e.tag == 0x17 { guard let yy = Int(digits.prefix(2)) else { return nil }; digits = (yy < 50 ? "20" : "19") + digits } else if e.tag != 0x18 { return nil }
            let n = digits.compactMap(\.wholeNumberValue)
            guard digits.count == 14, n.count == 14 else { return nil }
            let value = { (from: Int, count: Int) in n[from..<(from + count)].reduce(0) { $0 * 10 + $1 } }
            return utc.date(from: DateComponents(year: value(0, 4), month: value(4, 2), day: value(6, 2),
                                                 hour: value(8, 2), minute: value(10, 2), second: value(12, 2)))
        }

        private static let utc: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            return calendar
        }()

        /// A Name as sorted "oid=value" sets, values folded like OpenSSL's canonical form:
        /// any string type, lower case, outer spaces trimmed and inner runs of spaces collapsed.
        static func name(_ b: [UInt8], _ e: Element) -> [[String]]? {
            guard e.tag == 0x30 else { return nil }
            var result: [[String]] = []
            for set in children(b, e.content) {
                guard set.tag == 0x31 else { return nil }
                var attributes: [String] = []
                for pair in children(b, set.content) {
                    let parts = children(b, pair.content)
                    guard parts.count == 2, parts[0].tag == 0x06 else { return nil }
                    let oid = b[parts[0].content].map { String(format: "%02x", $0) }.joined()
                    let raw = Data(b[parts[1].content])
                    let text: String?
                    switch parts[1].tag {
                    case 0x0c, 0x13, 0x16, 0x1a: text = String(data: raw, encoding: .utf8)
                    case 0x14: text = String(data: raw, encoding: .isoLatin1)
                    case 0x1e: text = String(data: raw, encoding: .utf16BigEndian)
                    case 0x1c: text = String(data: raw, encoding: .utf32BigEndian)
                    default: text = nil
                    }
                    let value = text.map { $0.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
                        ?? raw.map { String(format: "%02x", $0) }.joined()
                    attributes.append(oid + "=" + value)
                }
                result.append(attributes.sorted())
            }
            return result
        }

        static func algorithm(_ b: [UInt8], _ e: Element) -> SecKeyAlgorithm? {
            guard let oid = children(b, e.content).first, oid.tag == 0x06 else { return nil }
            switch b[oid.content].map({ String(format: "%02x", $0) }).joined() {
            case "2a864886f70d010105": return .rsaSignatureMessagePKCS1v15SHA1
            case "2a864886f70d01010b": return .rsaSignatureMessagePKCS1v15SHA256
            case "2a864886f70d01010c": return .rsaSignatureMessagePKCS1v15SHA384
            case "2a864886f70d01010d": return .rsaSignatureMessagePKCS1v15SHA512
            case "2a8648ce3d040302": return .ecdsaSignatureMessageX962SHA256
            case "2a8648ce3d040303": return .ecdsaSignatureMessageX962SHA384
            case "2a8648ce3d040304": return .ecdsaSignatureMessageX962SHA512
            default: return nil
            }
        }
    }
}
