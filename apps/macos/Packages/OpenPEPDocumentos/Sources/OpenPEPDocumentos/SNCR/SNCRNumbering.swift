// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import CryptoKit
import Foundation

/// Recipe types numbered by the SNCR and the format of their numbers.
public enum SNCRNumbering {
    public static let types = ["NRA", "NRB", "NRB2", "RCE", "RET", "NRR", "NRT"]
    public static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    /// Since 19/10/2026 the SNCR issues 16 digits; the earlier numbers of 14 stay valid. Both come with the
    /// manual's mask or as digits only, and are printed as they were received.
    public static func validNumber(_ value: String) -> Bool { split(value) != nil }
    /// The same number with or without the mask.
    public static func canonical(_ value: String) -> String { value.replacingOccurrences(of: "[.-]", with: "", options: .regularExpression) }
    public static func split(_ value: String) -> (prefix: String, sequence: String)? {
        for pattern in [#"^[0-9]{4}\.[0-9]-[0-9]{2}\.(?=(?:[0-9]{7}|[0-9]{9})$)"#, #"^[0-9]{7}(?=(?:[0-9]{7}|[0-9]{9})$)"#] {
            if let range = value.range(of: pattern, options: .regularExpression) {
                return (String(value[range]), String(value[range.upperBound...]))
            }
        }
        return nil
    }
}
