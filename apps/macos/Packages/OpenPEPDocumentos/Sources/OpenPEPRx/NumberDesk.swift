// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Observation
import OpenPEPDocumentos

/// The app's one hold on its number vault. Each app has a vault of its own; numbers go from one to another only by transfer.
@MainActor @Observable public final class NumberDesk {
    public private(set) var environment: SNCREnvironment
    public private(set) var vault: NumberVault?
    public private(set) var issue: String?
    /// Grows with every change of the vault, which is not observable itself.
    public private(set) var version = 0
    public let defaults: UserDefaults
    private let directory: URL, secrets: any VaultSecrets, owner: NumberVault.Owner
    /// Runs on each opening, for the app to settle what an interruption left.
    @ObservationIgnored public var onOpen: (NumberVault) throws -> Void = { _ in }

    public init(directory: URL, secrets: any VaultSecrets, owner: NumberVault.Owner, defaults: UserDefaults = .standard) {
        self.directory = directory; self.secrets = secrets; self.owner = owner; self.defaults = defaults
        environment = SNCREnvironment(rawValue: defaults.string(forKey: SNCREnvironment.defaultsKey) ?? "") ?? .homologation
    }
    public func open() {
        vault = nil
        do {
            let opened = try NumberVault(directory: directory, environment: environment, secrets: secrets, owner: owner)
            vault = opened; issue = nil
            try onOpen(opened)
        } catch { issue = error.localizedDescription }
        version += 1
    }
    public func use(_ next: SNCREnvironment) {
        guard next != environment else { return }
        defaults.set(next.rawValue, forKey: SNCREnvironment.defaultsKey)
        environment = next
        open()
    }
    public func onVault<T>(_ work: (NumberVault) throws -> T) throws -> T {
        guard let vault else { throw CockpitError.message(issue ?? "O cofre de números não está disponível.") }
        defer { version += 1 }
        return try work(vault)
    }
    public func available(_ type: String, prescriber: String) -> Int { _ = version; return vault?.available(type, prescriber: prescriber) ?? 0 }
    public var pending: [NumberVault.Number] { _ = version; return vault?.pending ?? [] }
    public func number(of documentID: UUID) -> NumberVault.Number? { _ = version; return vault?.number(of: documentID) }
    public var requests: [NumberVault.Request] { _ = version; return vault?.requests ?? [] }

    public func restore(_ data: Data, recoveryKey: String, nothingIssuedSince: Bool) throws {
        // The open vault holds the lock; if restoring fails it is opened again as it was.
        vault = nil
        do { _ = try NumberVault.restore(data, recoveryKey: recoveryKey, nothingIssuedSince: nothingIssuedSince, directory: directory, environment: environment, secrets: secrets, owner: owner) }
        catch { open(); throw error }
        open()
    }
    public func request(_ intent: SNCRClient.Intent, returned url: URL, client: SNCRClient = SNCRClient()) async throws {
        guard let vault else { throw CockpitError.message(issue ?? "O cofre de números não está disponível.") }
        defer { version += 1 }
        try await client.execute(intent, returnedURL: url, store: vault)
    }
}
