// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Security
import Testing
@testable import OpenPEP

struct IntegrationCredentialStoreTests {
    @Test("stores a new credential only in the scoped data protection Keychain item")
    func newCredential() throws {
        let fake = CredentialOperationsFake()
        let store = IntegrationCredentialStore(service: "synthetic.test", operations: fake.operations)
        try store.save(Data("synthetic-credential".utf8), account: "openai.api-key")
        let query = try #require(fake.added.first)
        #expect(fake.added.count == 1)
        #expect(query[kSecAttrService as String] as? String == "synthetic.test")
        #expect(query[kSecAttrAccount as String] as? String == "openai.api-key")
        #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(query[kSecUseDataProtectionKeychain as String] as? Bool == true)
        #expect(query[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
        #expect(fake.protected["openai.api-key"] == Data("synthetic-credential".utf8))
        #expect(fake.legacy.isEmpty)
    }

    @Test("every read, write and update targets the data protection Keychain")
    func protectedQueries() throws {
        let fake = CredentialOperationsFake()
        let store = IntegrationCredentialStore(operations: fake.operations)
        fake.protected["openai.api-key"] = Data("synthetic-old".utf8)
        try store.save(Data("synthetic-new".utf8), account: "openai.api-key")
        #expect(try store.read(account: "openai.api-key") == Data("synthetic-new".utf8))
        #expect(!fake.copied.isEmpty && !fake.updated.isEmpty)
        for query in fake.copied + fake.updated {
            #expect(query[kSecUseDataProtectionKeychain as String] as? Bool == true)
        }
    }

    @Test("failed replacement never deletes the previously stored credential")
    func failedReplacement() {
        let fake = CredentialOperationsFake()
        fake.protected["openai.api-key"] = Data("synthetic-previous".utf8)
        fake.legacy["openai.api-key"] = Data("synthetic-legacy".utf8)
        fake.writeFailure = errSecInteractionNotAllowed
        let store = IntegrationCredentialStore(operations: fake.operations)
        #expect(throws: IntegrationCredentialIssue.self) {
            try store.save(Data("synthetic-replacement".utf8), account: "openai.api-key")
        }
        #expect(fake.deleted.isEmpty)
        #expect(fake.added.isEmpty)
        #expect(fake.protected["openai.api-key"] == Data("synthetic-previous".utf8))
    }

    @Test("migrates a legacy item and removes it only after the protected copy exists")
    func migration() throws {
        let fake = CredentialOperationsFake()
        let value = Data("synthetic-legacy-key".utf8)
        fake.legacy["openai.api-key"] = value
        let store = IntegrationCredentialStore(operations: fake.operations)
        #expect(try store.read(account: "openai.api-key") == value)
        #expect(fake.protected["openai.api-key"] == value)
        #expect(fake.legacy["openai.api-key"] == nil)
        let added = try #require(fake.added.first)
        #expect(added[kSecUseDataProtectionKeychain as String] as? Bool == true)
        let removed = try #require(fake.deleted.first)
        #expect(removed[kSecUseDataProtectionKeychain as String] as? Bool == false)
        // Later reads come from the protected item alone.
        fake.copied.removeAll()
        #expect(try store.read(account: "openai.api-key") == value)
        #expect(fake.copied.count == 1)
    }

    @Test("failed migration keeps the legacy item and reports the error")
    func failedMigration() {
        let fake = CredentialOperationsFake()
        let value = Data("synthetic-legacy-key".utf8)
        fake.legacy["openai.api-key"] = value
        fake.writeFailure = errSecInteractionNotAllowed
        let store = IntegrationCredentialStore(operations: fake.operations)
        #expect(throws: IntegrationCredentialIssue.self) { try store.read(account: "openai.api-key") }
        #expect(fake.legacy["openai.api-key"] == value)
        #expect(fake.deleted.isEmpty)
    }

    @Test("unsigned builds fail without falling back to the legacy Keychain")
    func missingEntitlement() {
        let fake = CredentialOperationsFake()
        fake.legacy["openai.api-key"] = Data("synthetic-legacy-key".utf8)
        fake.protectedFailure = errSecMissingEntitlement
        let store = IntegrationCredentialStore(operations: fake.operations)
        #expect(throws: IntegrationCredentialIssue.self) { try store.read(account: "openai.api-key") }
        #expect(throws: IntegrationCredentialIssue.self) {
            try store.save(Data("synthetic-new".utf8), account: "openai.api-key")
        }
        #expect(fake.copied.allSatisfy { $0[kSecUseDataProtectionKeychain as String] as? Bool == true })
        #expect(fake.added.isEmpty)
        #expect(fake.legacy["openai.api-key"] != nil)
    }

    @Test("saving replaces a stale legacy copy so a later delete cannot resurrect it")
    func saveRemovesLegacy() throws {
        let fake = CredentialOperationsFake()
        fake.legacy["openai.api-key"] = Data("synthetic-stale".utf8)
        let store = IntegrationCredentialStore(operations: fake.operations)
        try store.save(Data("synthetic-new".utf8), account: "openai.api-key")
        #expect(fake.legacy.isEmpty)
        try store.delete(account: "openai.api-key")
        #expect(try store.read(account: "openai.api-key") == nil)
    }

    @Test("every query names its Keychain, so legacy cleanup cannot reach the protected item")
    func explicitKeychainFlag() throws {
        let fake = CredentialOperationsFake()
        fake.legacy["openai.api-key"] = Data("synthetic-legacy-key".utf8)
        let store = IntegrationCredentialStore(operations: fake.operations)
        _ = try store.read(account: "openai.api-key")
        try store.save(Data("synthetic-new".utf8), account: "google.oauth.client")
        try store.delete(account: "google.oauth.tokens")
        for query in fake.copied + fake.added + fake.updated + fake.deleted {
            #expect(query[kSecUseDataProtectionKeychain as String] is Bool)
        }
        #expect(try store.read(account: "openai.api-key") == Data("synthetic-legacy-key".utf8))
        #expect(try store.read(account: "google.oauth.client") == Data("synthetic-new".utf8))
    }

    @Test("distinguishes absent key from a locked or denied Keychain")
    func readStatus() throws {
        let fake = CredentialOperationsFake()
        let store = IntegrationCredentialStore(operations: fake.operations)
        #expect(try store.read(account: "google.oauth.tokens") == nil)
        fake.protectedFailure = errSecInteractionNotAllowed
        #expect(throws: IntegrationCredentialIssue.self) { try store.read(account: "google.oauth.tokens") }
        fake.protectedFailure = nil
        fake.protected["google.oauth.tokens"] = Data("synthetic-token".utf8)
        #expect(try store.read(account: "google.oauth.tokens") == Data("synthetic-token".utf8))
    }

    @Test("removal is account scoped, clears both Keychains and is idempotent")
    func removal() throws {
        let fake = CredentialOperationsFake()
        fake.protected["openai.api-key"] = Data("synthetic-a".utf8)
        fake.legacy["openai.api-key"] = Data("synthetic-b".utf8)
        fake.protected["google.oauth.tokens"] = Data("synthetic-c".utf8)
        let store = IntegrationCredentialStore(operations: fake.operations)
        try store.delete(account: "openai.api-key")
        try store.delete(account: "openai.api-key")
        #expect(fake.protected["openai.api-key"] == nil && fake.legacy["openai.api-key"] == nil)
        #expect(fake.protected["google.oauth.tokens"] != nil)
        let query = try #require(fake.deleted.first)
        #expect(query[kSecAttrAccount as String] as? String == "openai.api-key")
        #expect(query[kSecAttrService as String] as? String == "org.openpep.integrations")
    }

    @Test("API key input rejects prose, quotes, controls and oversized values")
    func keyInput() throws {
        let key = "sk-synthetic-not-a-real-key-1234"
        #expect(try OpenAIKeyInput.normalized(" \n" + key + "\n") == key)
        for invalid in ["", "senha", "Bearer " + key, "\"" + key + "\"", key + "\nextra", "sk-" + String(repeating: "a", count: 600)] {
            #expect(throws: IntegrationCredentialIssue.self) { try OpenAIKeyInput.normalized(invalid) }
        }
    }
}

/// Simulates the data protection and legacy Keychains, keyed by account. As
/// observed in the signed app, a query without `kSecUseDataProtectionKeychain`
/// matches both; `false` matches only the legacy Keychain.
private final class CredentialOperationsFake {
    var protected: [String: Data] = [:]
    var legacy: [String: Data] = [:]
    /// Status returned by every data protection operation, e.g. a missing entitlement.
    var protectedFailure: OSStatus?
    /// Status returned by data protection add and update.
    var writeFailure: OSStatus?
    var copied: [[String: Any]] = []
    var added: [[String: Any]] = []
    var updated: [[String: Any]] = []
    var deleted: [[String: Any]] = []

    private func isProtected(_ query: [String: Any]) -> Bool {
        query[kSecUseDataProtectionKeychain as String] as? Bool == true
    }

    private func isUnscoped(_ query: [String: Any]) -> Bool {
        query[kSecUseDataProtectionKeychain as String] == nil
    }

    private func account(_ query: [String: Any]) -> String { query[kSecAttrAccount as String] as! String }

    private func withStore<T>(_ query: [String: Any], _ body: (inout [String: Data]) -> T) -> T {
        isProtected(query) ? body(&protected) : body(&legacy)
    }

    var operations: IntegrationCredentialStore.Operations {
        .init(copy: { raw, result in
            let query = raw as! [String: Any]
            self.copied.append(query)
            if self.isProtected(query), let failure = self.protectedFailure { return failure }
            let found = self.withStore(query, { $0[self.account(query)] })
                ?? (self.isUnscoped(query) ? self.protected[self.account(query)] : nil)
            guard let data = found else { return errSecItemNotFound }
            result?.pointee = data as CFData
            return errSecSuccess
        }, add: { raw in
            let query = raw as! [String: Any]
            if self.isProtected(query), let failure = self.protectedFailure ?? self.writeFailure { return failure }
            if self.withStore(query, { $0[self.account(query)] }) != nil { return errSecDuplicateItem }
            self.added.append(query)
            self.withStore(query) { $0[self.account(query)] = query[kSecValueData as String] as? Data }
            return errSecSuccess
        }, update: { raw, rawAttributes in
            let query = raw as! [String: Any]
            self.updated.append(query)
            if self.isProtected(query), let failure = self.protectedFailure ?? self.writeFailure { return failure }
            guard self.withStore(query, { $0[self.account(query)] }) != nil else { return errSecItemNotFound }
            let attributes = rawAttributes as! [String: Any]
            self.withStore(query) { $0[self.account(query)] = attributes[kSecValueData as String] as? Data }
            return errSecSuccess
        }, delete: { raw in
            let query = raw as! [String: Any]
            if self.isProtected(query), let failure = self.protectedFailure { return failure }
            var removed = self.withStore(query, { $0.removeValue(forKey: self.account(query)) }) != nil
            if self.isUnscoped(query), self.protected.removeValue(forKey: self.account(query)) != nil { removed = true }
            guard removed else { return errSecItemNotFound }
            self.deleted.append(query)
            return errSecSuccess
        })
    }
}
