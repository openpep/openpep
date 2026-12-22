// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import CryptoKit
import Foundation

/// Recipe types numbered by the SNCR and the format of their numbers.
public enum SNCRNumbering {
    public static let types = ["NRA", "NRB", "NRB2", "RCE", "RET", "NRR", "NRT"]
    public static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    public static func validNumber(_ value: String) -> Bool { value.range(of: #"^\d{4}\.\d-\d{2}\.\d{7}$"#, options: .regularExpression) != nil }
}
