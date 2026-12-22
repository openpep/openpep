// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import CryptoKit
import Foundation
import OpenPEPDocumentos

/// The doctor's SNCR numbers of one environment, on this Mac.
///
/// The file only grows: one encrypted event per line, each sealed with the hash of the line before it, so a
/// changed, removed or reordered line does not open. The Keychain keeps the key, how far the file had got
/// and how many numbers of each batch were already handed out. With that, a file older than this Mac's
/// memory (a restored copy) is noticed, and numbers it still shows as free but were handed out are voided.
public final class NumberVault: @unchecked Sendable, NumberLedgerStore {
    /// Whose vault it is. A backup only goes back to the same app, or the same free numbers would be in two vaults.
    public enum Owner: String, Codable, Sendable { case rx, openpep }
    public enum RequestState: String, Codable, Sendable { case prepared, sending, received, refused, notSent, uncertain, quarantine, cancelled, imported }
    public enum NumberState: String, Codable, Sendable { case available, reserved, signing, issued, voided, transferred }
    public struct Request: Equatable, Identifiable, Sendable {
        public let id: UUID, prescriber: String, type: String, quantity: Int, createdAt: Date
        public internal(set) var state: RequestState
        public internal(set) var http: Int?
        public internal(set) var response: Data?
    }
    public struct Number: Equatable, Identifiable, Sendable {
        public let id: String, batch: UUID, index: Int, prescriber: String, type: String
        public internal(set) var state = NumberState.available
        public internal(set) var documentID: UUID?
        public internal(set) var contentHash: String?
        /// What was being issued, to go on after an interruption.
        public internal(set) var draft: RxDraft?
        public internal(set) var pdfHash: String?
        public internal(set) var reason: String?
    }
    enum Event: Codable {
        case prepared(id: UUID, prescriber: String, type: String, quantity: Int, at: Date)
        case sending(UUID)
        case response(UUID, http: Int, body: Data)
        case finished(UUID, RequestState, http: Int?, numbers: [String])
        case imported(id: UUID, prescriber: String, type: String, numbers: [String], digest: String, at: Date)
        case reserved(String, documentID: UUID, contentHash: String, draft: RxDraft)
        case signing(String)
        case issued(String, pdfHash: String)
        case voided(String, reason: String)
        case transferred([String])
        case restored(at: Date)
    }
    private struct Memory: Codable { var vaultID: UUID; var count: Int; var head: Data; var handed: [String: Int] }
    private struct State {
        var requests: [Request] = [], numbers: [Number] = [], index: [String: Int] = [:], digests: Set<String> = []
    }

    public let environment: SNCREnvironment, owner: Owner
    private let file: URL, signedFolder: URL, secrets: any VaultSecrets, lock = NSLock(), descriptor: Int32
    private let key: SymmetricKey
    private var memory: Memory, lines: [Data] = [], state = State()

    /// Opens the vault, creating it the first time. Only one app or window can hold it.
    public init(directory: URL, environment: SNCREnvironment, secrets: any VaultSecrets, owner: Owner = .rx) throws {
        self.environment = environment; self.owner = owner; self.secrets = secrets
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        file = Self.file(directory, environment)
        signedFolder = directory.appending(path: "assinados-" + environment.rawValue)
        descriptor = try Self.hold(directory, environment)
        do {
            let exists = FileManager.default.fileExists(atPath: file.path)
            let keyData = try secrets.read(Self.account("chave", environment)), saved = try secrets.read(Self.account("memoria", environment))
            switch (exists, keyData, saved) {
            case (false, nil, nil):
                key = SymmetricKey(size: .bits256)
                memory = Memory(vaultID: UUID(), count: 0, head: Data(), handed: [:])
                try secrets.write(key.withUnsafeBytes { Data($0) }, account: Self.account("chave", environment))
                try secrets.write(JSONEncoder().encode(memory), account: Self.account("memoria", environment))
                try Data().write(to: file, options: .withoutOverwriting)
            case let (_, keyData?, saved?):
                key = SymmetricKey(data: keyData)
                memory = try JSONDecoder().decode(Memory.self, from: saved)
                // A new vault interrupted before its first event.
                if !exists, memory.count == 0 { try Data().write(to: file, options: .withoutOverwriting) }
                guard exists || memory.count == 0 else { throw VaultIssue.older }
                try load()
            default: throw VaultIssue.missingKey
            }
            try settle()
        } catch { close(descriptor); throw error }
    }
    deinit { close(descriptor) }

    private static func file(_ directory: URL, _ environment: SNCREnvironment) -> URL { directory.appending(path: "numeros-\(environment.rawValue).cofre") }
    private static func account(_ name: String, _ environment: SNCREnvironment) -> String { name + "." + environment.rawValue }
    private static func hold(_ directory: URL, _ environment: SNCREnvironment) throws -> Int32 {
        let descriptor = Darwin.open(directory.appending(path: "numeros-\(environment.rawValue).trava").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); throw VaultIssue.inUse }
        return descriptor
    }

    // MARK: File

    private func seal(_ event: Event, at count: Int, after head: Data) throws -> Data {
        let box = try AES.GCM.seal(JSONEncoder().encode(event), using: key, authenticating: Self.context(memory.vaultID, environment, count, head))
        return Data(box.combined!.base64EncodedString().utf8)
    }
    private static func context(_ vault: UUID, _ environment: SNCREnvironment, _ count: Int, _ head: Data) -> Data {
        Data("openpep-rx-numeros-v1|\(vault.uuidString)|\(environment.rawValue)|\(count)|".utf8) + head
    }
    private static func unseal(_ line: Data, key: SymmetricKey, context: Data) throws -> Event {
        guard let sealed = Data(base64Encoded: line), let box = try? AES.GCM.SealedBox(combined: sealed),
              let data = try? AES.GCM.open(box, using: key, authenticating: context) else { throw VaultIssue.damaged }
        return try JSONDecoder().decode(Event.self, from: data)
    }
    private static func hash(_ line: Data) -> Data { Data(SHA256.hash(data: line)) }
    private static func replay(_ lines: [Data], key: SymmetricKey, vault: UUID, environment: SNCREnvironment, checking: (Int, Data) throws -> Void = { _, _ in }) throws -> State {
        var state = State(), head = Data()
        for (count, line) in lines.enumerated() {
            try apply(unseal(line, key: key, context: context(vault, environment, count, head)), to: &state)
            head = hash(line)
            try checking(count + 1, head)
        }
        return state
    }
    private static func split(_ data: Data) throws -> [Data] {
        var lines = data.split(separator: 10, omittingEmptySubsequences: false).map { Data($0) }
        // Every event ends with a line break; what follows the last one is a write that did not finish.
        guard !lines.isEmpty else { return [] }
        lines.removeLast()
        return lines
    }
    private func load() throws {
        let data = try Data(contentsOf: file)
        lines = try Self.split(data)
        guard lines.count >= memory.count else { throw VaultIssue.older }
        let expected = memory
        state = try Self.replay(lines, key: key, vault: memory.vaultID, environment: environment) { count, head in
            if count == expected.count, head != expected.head { throw VaultIssue.older }
        }
        let complete = lines.reduce(0) { $0 + $1.count + 1 }
        if complete < data.count {
            let handle = try FileHandle(forWritingTo: file); defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(complete)); try handle.synchronize()
        }
        if lines.count > memory.count { memory.count = lines.count; memory.head = Self.hash(lines.last!); try remember() }
    }
    private func remember() throws { try secrets.write(JSONEncoder().encode(memory), account: Self.account("memoria", environment)) }

    /// The event is on disk before anyone acts on it.
    private func append(_ event: Event) throws {
        var next = state
        try Self.apply(event, to: &next)
        let line = try seal(event, at: lines.count, after: memory.head)
        let offset = UInt64(lines.reduce(0) { $0 + $1.count + 1 })
        let handle = try FileHandle(forWritingTo: file); defer { try? handle.close() }
        do {
            guard try handle.seekToEnd() == offset else { throw VaultIssue.damaged }
            try handle.write(contentsOf: line + Data([10])); try handle.synchronize()
        } catch { if !(error is VaultIssue) { try? handle.truncate(atOffset: offset) }; throw error }
        lines.append(line); state = next
        memory.count = lines.count; memory.head = Self.hash(line)
        // If this fails, the next opening finds one event more than remembered, which is accepted.
        try? remember()
    }

    /// After an interruption: a request already sent has an unknown answer, and a number handed out but not
    /// written down is never offered again.
    private func settle() throws {
        for request in state.requests {
            if request.state == .sending { try append(.finished(request.id, .uncertain, http: request.http, numbers: [])) }
            if request.state == .prepared { try append(.finished(request.id, .cancelled, http: nil, numbers: [])) }
        }
        for number in state.numbers where number.state == .available && number.index < memory.handed[number.batch.uuidString] ?? 0 {
            try append(.voided(number.id, reason: "Já havia sido separado neste Mac."))
        }
    }

    private static func apply(_ event: Event, to state: inout State) throws {
        func request(_ id: UUID, _ allowed: [RequestState]) throws -> Int {
            guard let i = state.requests.firstIndex(where: { $0.id == id }), allowed.contains(state.requests[i].state) else { throw VaultIssue.invalidStep }
            return i
        }
        func number(_ id: String, _ allowed: [NumberState]) throws -> Int {
            guard let i = state.index[SNCRNumbering.canonical(id)], allowed.contains(state.numbers[i].state) else { throw VaultIssue.invalidStep }
            return i
        }
        func add(_ values: [String], batch: UUID, prescriber: String, type: String) throws {
            for (index, value) in values.enumerated() {
                let canonical = SNCRNumbering.canonical(value)
                guard SNCRNumbering.validNumber(value), state.index[canonical] == nil else { throw VaultIssue.repeated }
                state.index[canonical] = state.numbers.count
                state.numbers.append(Number(id: value, batch: batch, index: index, prescriber: prescriber, type: type))
            }
        }
        switch event {
        case let .prepared(id, prescriber, type, quantity, at):
            guard !state.requests.contains(where: { $0.id == id }), SNCRNumbering.types.contains(type) else { throw VaultIssue.invalidStep }
            state.requests.append(Request(id: id, prescriber: prescriber, type: type, quantity: quantity, createdAt: at, state: .prepared))
        case let .sending(id): state.requests[try request(id, [.prepared])].state = .sending
        case let .response(id, http, body):
            let i = try request(id, [.sending]); state.requests[i].http = http; state.requests[i].response = body
        case let .finished(id, result, http, numbers):
            let i = try request(id, result == .cancelled ? [.prepared] : [.sending])
            guard result == .received || numbers.isEmpty else { throw VaultIssue.invalidStep }
            state.requests[i].state = result; state.requests[i].http = http ?? state.requests[i].http
            try add(numbers, batch: id, prescriber: state.requests[i].prescriber, type: state.requests[i].type)
        case let .imported(id, prescriber, type, numbers, digest, at):
            guard !state.requests.contains(where: { $0.id == id }), state.digests.insert(digest).inserted, SNCRNumbering.types.contains(type) else { throw VaultIssue.repeated }
            state.requests.append(Request(id: id, prescriber: prescriber, type: type, quantity: numbers.count, createdAt: at, state: .imported))
            try add(numbers, batch: id, prescriber: prescriber, type: type)
        case let .reserved(id, documentID, contentHash, draft):
            let i = try number(id, [.available])
            guard !state.numbers.contains(where: { $0.documentID == documentID }) else { throw VaultIssue.invalidStep }
            state.numbers[i].state = .reserved; state.numbers[i].documentID = documentID
            state.numbers[i].contentHash = contentHash; state.numbers[i].draft = draft
        case let .signing(id): state.numbers[try number(id, [.reserved, .signing])].state = .signing
        case let .issued(id, pdfHash):
            let i = try number(id, [.signing]); state.numbers[i].state = .issued; state.numbers[i].pdfHash = pdfHash; state.numbers[i].draft = nil
        case let .voided(id, reason):
            let i = try number(id, [.available, .reserved, .signing]); state.numbers[i].state = .voided; state.numbers[i].reason = reason; state.numbers[i].draft = nil
        case let .transferred(ids): for id in ids { state.numbers[try number(id, [.available])].state = .transferred }
        case .restored: break
        }
    }

    // MARK: Reading

    public var requests: [Request] { lock.withLock { state.requests } }
    public var numbers: [Number] { lock.withLock { state.numbers } }
    public func available(_ type: String, prescriber: String) -> Int {
        lock.withLock { state.numbers.count { $0.state == .available && $0.type == type && $0.prescriber == prescriber } }
    }
    /// Numbers whose document was not finished, to go on or give up.
    public var pending: [Number] { lock.withLock { state.numbers.filter { [.reserved, .signing].contains($0.state) } } }

    public func number(of documentID: UUID) -> Number? { lock.withLock { state.numbers.first { $0.documentID == documentID } } }

    // MARK: Requests

    /// Local limits of the SNCR: 10 to 50 notifications a day per type; 3 ranges of 1,000 a month per type.
    public func prepare(_ intent: SNCRClient.Intent, prescriber: String, now: Date = Date()) throws {
        try lock.withLock {
            guard intent.environment == environment else { throw VaultIssue.invalidStep }
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
            let range = ["RCE", "RET"].contains(intent.type)
            // An uncertain or quarantined request may have been granted, so it counts.
            let counted = state.requests.filter {
                $0.type == intent.type && $0.prescriber == prescriber && ![.refused, .notSent, .cancelled, .imported].contains($0.state)
                    && calendar.isDate($0.createdAt, equalTo: now, toGranularity: range ? .month : .day)
            }
            if range {
                guard intent.quantity == 1000 else { throw VaultIssue.invalidStep }
                guard counted.count < 3 else { throw CockpitError.message("O limite de 3 pedidos deste tipo no mês já foi atingido, contando os incertos.") }
            } else {
                guard (10...50).contains(intent.quantity) else { throw CockpitError.message("Peça de 10 a 50 números por vez.") }
                guard counted.reduce(0, { $0 + $1.quantity }) + intent.quantity <= 50 else { throw CockpitError.message("O limite de 50 números deste tipo por dia já foi atingido, contando os pedidos incertos.") }
            }
            try append(.prepared(id: intent.id, prescriber: prescriber, type: intent.type, quantity: intent.quantity, at: now))
        }
    }
    public func cancel(_ id: UUID) throws { try lock.withLock { try append(.finished(id, .cancelled, http: nil, numbers: [])) } }
    public func claim(_ intent: SNCRClient.Intent) throws { try lock.withLock { try append(.sending(intent.id)) } }
    public func keepResponse(_ body: Data, http: Int, for intent: SNCRClient.Intent) throws { try lock.withLock { try append(.response(intent.id, http: http, body: body)) } }
    public func finish(_ intent: SNCRClient.Intent, outcome: SNCRClient.Outcome, http: Int?) throws {
        try lock.withLock {
            switch outcome {
            case let .received(numbers):
                do { try append(.finished(intent.id, .received, http: http, numbers: numbers)) }
                catch VaultIssue.repeated { try append(.finished(intent.id, .quarantine, http: http, numbers: [])) }
            case .refused: try append(.finished(intent.id, .refused, http: http, numbers: []))
            case .notSent: try append(.finished(intent.id, .notSent, http: http, numbers: []))
            case .uncertain: try append(.finished(intent.id, .uncertain, http: http, numbers: []))
            case .quarantine: try append(.finished(intent.id, .quarantine, http: http, numbers: []))
            }
        }
    }
    public func importBatch(_ batch: NumberBatch, prescriber: CockpitPrescription.Prescriber) throws {
        let numbers = try batch.numbers(for: prescriber, environment: environment)
        try lock.withLock {
            try append(.imported(id: batch.id, prescriber: prescriber.key, type: batch.type, numbers: numbers, digest: batch.digest, at: batch.issuedAt))
        }
    }

    // MARK: Issuing

    /// Sets a number apart for one document. The Keychain learns it first: whatever happens next, it is not offered twice.
    public func reserve(_ draft: RxDraft, prescriber: String) throws -> String {
        try lock.withLock {
            guard let type = draft.numberedType else { throw VaultIssue.invalidStep }
            if let kept = state.numbers.first(where: { $0.documentID == draft.id }) {
                guard [.reserved, .signing].contains(kept.state), kept.contentHash == draft.hash, kept.prescriber == prescriber else { throw VaultIssue.invalidStep }
                return kept.id
            }
            guard let number = state.numbers.first(where: { $0.state == .available && $0.type == type && $0.prescriber == prescriber }) else {
                throw CockpitError.message("Não há números disponíveis de \(CockpitPrescription.names[type] ?? type). Peça ou importe em Meus números.")
            }
            memory.handed[number.batch.uuidString] = max(memory.handed[number.batch.uuidString] ?? 0, number.index + 1)
            try remember()
            try append(.reserved(number.id, documentID: draft.id, contentHash: draft.hash, draft: draft))
            return number.id
        }
    }
    private func numberOf(_ documentID: UUID) throws -> Number {
        guard let number = state.numbers.first(where: { $0.documentID == documentID }) else { throw VaultIssue.invalidStep }
        return number
    }
    /// Called right before the certificate is used: from here on the number belongs to this document.
    public func startSigning(_ draft: RxDraft) throws {
        try lock.withLock {
            let number = try numberOf(draft.id)
            guard number.contentHash == draft.hash else { throw VaultIssue.invalidStep }
            if number.state != .signing { try append(.signing(number.id)) }
        }
    }
    public func issued(_ documentID: UUID, pdfHash: String) throws {
        try lock.withLock {
            let number = try numberOf(documentID)
            if number.state == .issued, number.pdfHash == pdfHash { try? FileManager.default.removeItem(at: signedFile(documentID)); return }
            try append(.issued(number.id, pdfHash: pdfHash))
            try? FileManager.default.removeItem(at: signedFile(documentID))
        }
    }
    /// A number given up never goes back to the available ones.
    public func void(_ documentID: UUID, reason: String) throws {
        try lock.withLock {
            guard !FileManager.default.fileExists(atPath: signedFile(documentID).path) else {
                throw CockpitError.message("Este documento já foi assinado e ainda não foi guardado. Guarde-o antes; o número não pode mais ser inutilizado.")
            }
            try append(.voided(try numberOf(documentID).id, reason: reason))
        }
    }

    // MARK: Signed, not yet archived

    private func signedFile(_ documentID: UUID) -> URL { signedFolder.appending(path: documentID.uuidString + ".cofre") }
    private func signedContext(_ documentID: UUID) -> Data { Data("openpep-assinado-v1|\(memory.vaultID.uuidString)|\(environment.rawValue)|\(documentID.uuidString)".utf8) }
    /// Holds what the certificate signed until an archive that may refuse it takes it. Sealed with the vault's key, outside
    /// the file that only grows, and removed once the number is issued. Until then the number cannot be given up. It is not part of the backup.
    public func keepSigned(_ data: Data, for documentID: UUID) throws {
        try lock.withLock {
            guard try numberOf(documentID).state == .signing else { throw VaultIssue.invalidStep }
            try FileManager.default.createDirectory(at: signedFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let sealed = try AES.GCM.seal(data, using: key, authenticating: signedContext(documentID)).combined!
            try sealed.write(to: signedFile(documentID), options: .atomic)
            guard try Data(contentsOf: signedFile(documentID)) == sealed else { throw VaultIssue.damaged }
        }
    }
    public func hasSigned(_ documentID: UUID) -> Bool {
        lock.withLock { (try? numberOf(documentID).state) == .signing && FileManager.default.fileExists(atPath: signedFile(documentID).path) }
    }
    public func signed(_ documentID: UUID) throws -> Data {
        try lock.withLock {
            guard try numberOf(documentID).state == .signing else { throw VaultIssue.invalidStep }
            guard let box = try? AES.GCM.SealedBox(combined: Data(contentsOf: signedFile(documentID))),
                  let data = try? AES.GCM.open(box, using: key, authenticating: signedContext(documentID)) else { throw VaultIssue.damaged }
            return data
        }
    }

    // MARK: Transfer and backup

    /// Hands every free number of a type to another app or Mac. They leave this vault before the file exists.
    public func transfer(_ type: String, prescriber: CockpitPrescription.Prescriber, now: Date = Date()) throws -> NumberBatch {
        try lock.withLock {
            let free = state.numbers.filter { $0.state == .available && $0.type == type && $0.prescriber == prescriber.key }
            guard !free.isEmpty else { throw CockpitError.message("Não há números disponíveis deste tipo para transferir.") }
            for batch in Set(free.map(\.batch)) {
                let last = free.filter { $0.batch == batch }.map(\.index).max()!
                memory.handed[batch.uuidString] = max(memory.handed[batch.uuidString] ?? 0, last + 1)
            }
            try remember()
            try append(.transferred(free.map(\.id)))
            return try NumberBatch(environment: environment, type: type, crm: prescriber.crm, uf: prescriber.uf, issuedAt: now, list: free.map(\.id))
        }
    }

    private struct Backup: Codable { var vaultID: UUID; var environment: SNCREnvironment; var key: Data; var lines: [Data]; var createdAt: Date
        /// Absent in the first backups, which are all of OpenPEP Rx.
        var owner: Owner?
    }
    private struct BackupFile: Codable { var format = "openpep-rx.backup-numeros"; var version = 1; var createdAt: Date; var salt: Data; var sealed: Data }

    /// The backup and the recovery key that opens it. The key is shown once and kept nowhere.
    public func backup(now: Date = Date()) throws -> (file: Data, recoveryKey: String) {
        try lock.withLock {
            let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.prefix(20), salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            let backup = Backup(vaultID: memory.vaultID, environment: environment, key: key.withUnsafeBytes { Data($0) }, lines: lines, createdAt: now, owner: owner)
            let sealed = try AES.GCM.seal(JSONEncoder().encode(backup), using: Self.backupKey(secret, salt)).combined!
            return (try JSONEncoder().encode(BackupFile(createdAt: now, salt: salt, sealed: sealed)), RecoveryKey.text(Data(secret)))
        }
    }
    private static func backupKey(_ secret: Data, _ salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: salt, info: Data("openpep-rx-backup-v1".utf8), outputByteCount: 32)
    }
    /// When the backup was made, readable without its key.
    public static func backupDate(_ data: Data) -> Date? { (try? JSONDecoder().decode(BackupFile.self, from: data))?.createdAt }

    /// Puts a backup in place of the vault. Numbers this Mac remembers handing out are voided. When nothing assures
    /// that no document was issued after the backup, every number it still shows as free is voided too.
    public static func restore(_ data: Data, recoveryKey: String, nothingIssuedSince: Bool, directory: URL, environment: SNCREnvironment,
                               secrets: any VaultSecrets, owner: Owner = .rx, now: Date = Date()) throws -> NumberVault {
        guard let secret = RecoveryKey.data(recoveryKey), let file = try? JSONDecoder().decode(BackupFile.self, from: data),
              file.format == "openpep-rx.backup-numeros", file.version == 1, let box = try? AES.GCM.SealedBox(combined: file.sealed),
              let plain = try? AES.GCM.open(box, using: backupKey(secret, file.salt)) else {
            throw CockpitError.message("A chave de recuperação não abre este backup.")
        }
        let backup = try JSONDecoder().decode(Backup.self, from: plain)
        guard backup.environment == environment else { throw CockpitError.message("Este backup é do ambiente de \(backup.environment.label).") }
        guard backup.owner ?? .rx == owner else {
            throw CockpitError.message("Este backup é do \(owner == .rx ? "OpenPEP" : "OpenPEP Rx") e só volta para ele. Para trazer os números, use Transferir naquele app e importe o arquivo aqui.")
        }
        let key = SymmetricKey(data: backup.key)
        _ = try replay(backup.lines, key: key, vault: backup.vaultID, environment: environment)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = try hold(directory, environment)
        let target = Self.file(directory, environment)
        do {
            let old = try secrets.read(account("memoria", environment)).flatMap { try? JSONDecoder().decode(Memory.self, from: $0) }
            // Marks belong to batches, not to files, so they survive whatever was here before.
            let memory = Memory(vaultID: backup.vaultID, count: backup.lines.count, head: backup.lines.last.map(hash) ?? Data(), handed: old?.handed ?? [:])
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.moveItem(at: target, to: directory.appending(path: "numeros-\(environment.rawValue)-antes-\(Int(now.timeIntervalSince1970))-\(UUID().uuidString.prefix(4)).cofre"))
            }
            try backup.lines.reduce(into: Data()) { $0 += $1 + Data([10]) }.write(to: target, options: .atomic)
            try secrets.write(backup.key, account: account("chave", environment))
            try secrets.write(JSONEncoder().encode(memory), account: account("memoria", environment))
        } catch { close(descriptor); throw error }
        close(descriptor)
        let vault = try NumberVault(directory: directory, environment: environment, secrets: secrets, owner: owner)
        try vault.lock.withLock {
            try vault.append(.restored(at: now))
            guard !nothingIssuedSince else { return }
            for number in vault.state.numbers where number.state == .available {
                try vault.append(.voided(number.id, reason: "Backup restaurado sem garantia de que o número estava livre."))
            }
        }
        return vault
    }
}

public enum VaultIssue: LocalizedError, Equatable {
    case damaged, older, missingKey, inUse, repeated, invalidStep
    public var errorDescription: String? {
        switch self {
        case .damaged: "O cofre de números foi alterado fora do app e não será usado. Restaure um backup em Meus números."
        case .older: "O cofre de números está incompleto ou é uma cópia antiga: este Mac se lembra de registros que não estão nele. Restaure um backup em Meus números."
        case .missingKey: "A chave do cofre de números não está neste Mac. Restaure um backup em Meus números."
        case .inUse: "O cofre de números já está aberto em outra janela ou cópia do app."
        case .repeated: "Estes números já estão no cofre. Nada foi importado."
        case .invalidStep: "Esta etapa não vale para o estado atual do número ou do pedido. Nada foi alterado."
        }
    }
}

/// 160 bits in groups of four, without letters that look like digits.
enum RecoveryKey {
    private static let alphabet = Array("ABCDEFGHJKMNPQRSTVWXYZ0123456789")
    static func text(_ data: Data) -> String {
        var bits = 0, value = 0, out = ""
        for byte in data {
            value = value << 8 | Int(byte); bits += 8
            while bits >= 5 { bits -= 5; out.append(alphabet[value >> bits & 31]) }
        }
        return stride(from: 0, to: out.count, by: 4).map { String(out.dropFirst($0).prefix(4)) }.joined(separator: "-")
    }
    static func data(_ text: String) -> Data? {
        let letters = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard letters.count == 32 else { return nil }
        var bits = 0, value = 0, out = Data()
        for letter in letters {
            guard let digit = alphabet.firstIndex(of: letter) else { return nil }
            value = (value << 5 | digit) & 0xfffff; bits += 5
            if bits >= 8 { bits -= 8; out.append(UInt8(value >> bits & 255)) }
        }
        return out
    }
}
