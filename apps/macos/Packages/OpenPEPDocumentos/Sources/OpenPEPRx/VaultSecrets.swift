// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import OpenPEPDocumentos
import Security

/// Where the vault keeps its key and the marks that must not travel with a copy of the file.
public protocol VaultSecrets: Sendable {
    func read(_ account: String) throws -> Data?
    func write(_ data: Data, account: String) throws
}

/// The data-protection keychain, for this Mac only and only while it is unlocked. Needs a signed app.
public struct KeychainSecrets: VaultSecrets {
    let service: String
    public init(service: String = "br.com.openpep.rx.numeros") { self.service = service }
    private func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecUseDataProtectionKeychain: true]
    }
    public func read(_ account: String) throws -> Data? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query(account).merging([kSecReturnData: true]) { $1 } as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Self.issue(status) }
        return data
    }
    public func write(_ data: Data, account: String) throws {
        let attributes: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query(account).merging(attributes) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw Self.issue(status) }
    }
    /// When the item can be read, as the keychain keeps it.
    func accessibility(_ account: String) -> String? {
        var item: CFTypeRef?
        guard SecItemCopyMatching(query(account).merging([kSecReturnAttributes: true]) { $1 } as CFDictionary, &item) == errSecSuccess else { return nil }
        return (item as? [String: Any])?[kSecAttrAccessible as String] as? String
    }
    /// Only for the self-check, whose service is its own.
    func removeAll() {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecUseDataProtectionKeychain: true] as CFDictionary)
    }
    private static func issue(_ status: OSStatus) -> CockpitError {
        if status == errSecInteractionNotAllowed { return .message("O Mac está bloqueado, e a chave do cofre de números só abre com ele desbloqueado. Nenhum número foi usado.") }
        return .message("O Keychain não respondeu ao cofre de números (\(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")). Nenhum número foi usado.")
    }
}
