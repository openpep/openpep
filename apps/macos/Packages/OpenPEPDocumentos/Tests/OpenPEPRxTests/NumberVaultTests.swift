// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import OpenPEPDocumentos
import Testing
@testable import OpenPEPRx

final class MemorySecrets: VaultSecrets, @unchecked Sendable {
    private let lock = NSLock(); private var values: [String: Data] = [:]
    func read(_ account: String) throws -> Data? { lock.withLock { values[account] } }
    func write(_ data: Data, account: String) throws { lock.withLock { values[account] = data } }
}

func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "openpep-rx-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func syntheticPrescriber() -> CockpitPrescription.Prescriber {
    CockpitPrescription(patient: DocumentPatient(), doctor: syntheticDoctor()).prescriber
}
func syntheticDoctor() -> DoctorProfile {
    DoctorProfile(fullName: "Médica Sintética", specialty: "Clínica médica", registration: "123456/SP", cpf: "529.982.247-25", phone: "(11) 90000-0000",
        offices: [DoctorOffice(name: "Consultório", street: "Rua Sintética", number: "10", neighborhood: "Centro", city: "São Paulo", state: "SP", phone: "(11) 3000-0000")])
}
func syntheticNumbers(_ count: Int, from start: Int = 1) -> [String] { (start..<(start + count)).map { "26" + String(format: "%014d", $0) } }

func syntheticIntent(_ type: String, _ quantity: Int) throws -> SNCRClient.Intent {
    SNCRClient.Intent(environment: .homologation, id: UUID(), state: UUID().uuidString, createdAt: Date(), callback: URL(string: "https://rx.openpep.com.br/sncr/retorno")!,
        type: type, quantity: quantity, registration: "123456", uf: "SP", cnpj: "00000000000191")
}

/// Only the vault is under test here, so the draft carries just what it reads: identity and type.
func syntheticDraft(_ type: String = "NRB") -> RxDraft {
    var prescription = CockpitPrescription(patient: DocumentPatient(), doctor: syntheticDoctor())
    prescription.tipo = type
    return RxDraft(id: UUID(), patientID: UUID(), patient: DocumentPatient(), content: .prescription(prescription), date: Date(timeIntervalSince1970: 1_800_000_000))
}

struct NumberVaultTests {
    let folder: URL, secrets = MemorySecrets(), who = syntheticPrescriber()
    var file: URL { folder.appending(path: "numeros-homologation.cofre") }
    init() throws { folder = try temporaryFolder() }

    func open() throws -> NumberVault { try NumberVault(directory: folder, environment: .homologation, secrets: secrets) }
    func batch(_ numbers: [String], type: String = "NRB") throws -> NumberBatch {
        try NumberBatch(environment: .homologation, type: type, crm: who.crm, uf: who.uf, issuedAt: Date(), list: numbers)
    }
    func lines() throws -> [Data] { try Data(contentsOf: file).split(separator: 10).map { Data($0) } }
    func write(_ lines: [Data]) throws { try lines.reduce(into: Data()) { $0 += $1 + Data([10]) }.write(to: file) }

    @Test func survivesReopeningAndKeepsNumbersOutOfTheFile() throws {
        let numbers = syntheticNumbers(3)
        do { let vault = try open(); try vault.importBatch(batch(numbers), prescriber: who); #expect(vault.available("NRB", prescriber: who.key) == 3) }
        let raw = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(!raw.contains(numbers[0]) && !raw.contains(who.crm))
        #expect(try open().available("NRB", prescriber: who.key) == 3)
    }

    @Test func changedRemovedReorderedOrTruncatedLinesAreRefused() throws {
        do {
            let vault = try open()
            try vault.importBatch(batch(syntheticNumbers(5)), prescriber: who)
            for _ in 0..<2 { _ = try vault.reserve(syntheticDraft(), prescriber: who.key) }
        }
        let good = try lines(); #expect(good.count == 3)
        var changed = good; changed[1][changed[1].startIndex + 20] ^= 1
        for bad in [changed, [good[1], good[2]], [good[0], good[2]], [good[0], good[2], good[1]], [good[0], good[1]], []] {
            try write(bad)
            #expect(throws: VaultIssue.self) { _ = try open() }
        }
        try write(good); _ = try open()
        try FileManager.default.removeItem(at: file)
        #expect(throws: VaultIssue.older) { _ = try open() }
    }

    @Test func anUnfinishedLastWriteIsDropped() throws {
        do { let vault = try open(); try vault.importBatch(batch(syntheticNumbers(2)), prescriber: who) }
        try (Data(contentsOf: file) + Data("abc".utf8)).write(to: file)
        #expect(try open().available("NRB", prescriber: who.key) == 2)
        #expect(try lines().count == 1 && Data(contentsOf: file).last == 10)
    }

    @Test func anotherKeyDoesNotOpenIt() throws {
        do { let vault = try open(); try vault.importBatch(batch(syntheticNumbers(1)), prescriber: who) }
        #expect(throws: VaultIssue.missingKey) { _ = try NumberVault(directory: folder, environment: .homologation, secrets: MemorySecrets()) }
        try secrets.write(Data(repeating: 7, count: 32), account: "chave.homologation")
        #expect(throws: VaultIssue.damaged) { _ = try open() }
    }

    @Test func onlyOneOwnerAtATime() throws {
        let first = try open()
        #expect(throws: VaultIssue.inUse) { _ = try open() }
        withExtendedLifetime(first) {}
    }

    @Test func theSameBatchOrNumberIsImportedOnce() throws {
        let vault = try open(), first = try batch(syntheticNumbers(3))
        try vault.importBatch(first, prescriber: who)
        #expect(throws: VaultIssue.repeated) { try vault.importBatch(first, prescriber: who) }
        #expect(throws: VaultIssue.repeated) { try vault.importBatch(batch(syntheticNumbers(3, from: 3)), prescriber: who) }
        #expect(vault.numbers.count == 3)
    }

    @Test func aBatchOfAnotherDoctorOrEnvironmentIsRefused() throws {
        let vault = try open(); var other = try batch(syntheticNumbers(2)); other.crm = "999999"
        #expect(throws: (any Error).self) { try vault.importBatch(other, prescriber: who) }
        other = try batch(syntheticNumbers(2)); other.environment = "prd"
        #expect(throws: (any Error).self) { try vault.importBatch(other, prescriber: who) }
        other = try batch(syntheticNumbers(2)); other.quantity = 1
        #expect(throws: (any Error).self) { try vault.importBatch(other, prescriber: who) }
        #expect(vault.numbers.isEmpty)
    }

    @Test func aNumberServesOneDocumentAndNeverReturns() throws {
        let vault = try open(), a = syntheticDraft(), b = syntheticDraft()
        try vault.importBatch(batch(syntheticNumbers(3)), prescriber: who)
        let first = try vault.reserve(a, prescriber: who.key)
        #expect(try vault.reserve(a, prescriber: who.key) == first)
        #expect(try vault.reserve(b, prescriber: who.key) != first)
        #expect(throws: VaultIssue.invalidStep) { try vault.issued(a.id, pdfHash: "x") }
        var changed = a; changed.date = .distantPast
        #expect(throws: VaultIssue.invalidStep) { try vault.startSigning(changed) }
        try vault.startSigning(a); try vault.issued(a.id, pdfHash: "x")
        #expect(throws: VaultIssue.invalidStep) { try vault.void(a.id, reason: "teste") }
        try vault.void(b.id, reason: "Desistência")
        #expect(vault.numbers.map(\.state) == [.issued, .voided, .available])
        _ = try vault.reserve(syntheticDraft(), prescriber: who.key)
        #expect(throws: (any Error).self) { _ = try vault.reserve(syntheticDraft(), prescriber: who.key) }
        #expect(throws: (any Error).self) { _ = try vault.reserve(syntheticDraft("NRA"), prescriber: who.key) }
    }

    @Test func aPendingNumberKeepsItsDraftAfterReopening() throws {
        let draft = syntheticDraft()
        do { let vault = try open(); try vault.importBatch(batch(syntheticNumbers(2)), prescriber: who); _ = try vault.reserve(draft, prescriber: who.key); try vault.startSigning(draft) }
        let pending = try open().pending
        #expect(pending.count == 1 && pending[0].state == .signing && pending[0].draft?.hash == draft.hash)
    }

    @Test func interruptedRequestsBecomeUncertainOrCancelled() throws {
        let sent = try intent("NRB", 10), waiting = try intent("NRA", 10)
        do { let vault = try open(); try vault.prepare(sent, prescriber: who.key); try vault.claim(sent)
            try vault.keepResponse(Data("{}".utf8), http: 200, for: sent); try vault.prepare(waiting, prescriber: who.key) }
        let vault = try open()
        #expect(vault.requests.map(\.state) == [.uncertain, .cancelled])
        #expect(vault.requests[0].response == Data("{}".utf8))
    }

    @Test func limitsCountUncertainRequests() throws {
        let vault = try open()
        for _ in 0..<2 { let i = try intent("NRB", 20); try vault.prepare(i, prescriber: who.key); try vault.claim(i); try vault.finish(i, outcome: .uncertain, http: nil) }
        #expect(throws: (any Error).self) { try vault.prepare(intent("NRB", 20), prescriber: who.key) }
        let last = try intent("NRB", 10); try vault.prepare(last, prescriber: who.key); try vault.claim(last); try vault.finish(last, outcome: .refused, http: 400)
        try vault.prepare(intent("NRB", 10), prescriber: who.key)
        for _ in 0..<3 { let i = try intent("RCE", 1000); try vault.prepare(i, prescriber: who.key); try vault.claim(i); try vault.finish(i, outcome: .uncertain, http: nil) }
        #expect(throws: (any Error).self) { try vault.prepare(intent("RCE", 1000), prescriber: who.key) }
        try vault.prepare(intent("RCE", 1000), prescriber: who.key, now: Date().addingTimeInterval(32 * 86_400))
    }

    @Test func duplicatedAnswerGoesToQuarantine() throws {
        let vault = try open(), numbers = syntheticNumbers(10)
        try vault.importBatch(batch(numbers), prescriber: who)
        let again = try intent("NRB", 10)
        try vault.prepare(again, prescriber: who.key); try vault.claim(again)
        try vault.finish(again, outcome: .received(numbers), http: 200)
        #expect(vault.requests.last?.state == .quarantine && vault.numbers.count == 10)
    }

    @Test func aRestoredOldFileIsRefused() throws {
        do { let vault = try open(); try vault.importBatch(batch(syntheticNumbers(3)), prescriber: who) }
        let old = try Data(contentsOf: file)
        do { let vault = try open(); _ = try vault.reserve(syntheticDraft(), prescriber: who.key) }
        try old.write(to: file)
        #expect(throws: VaultIssue.older) { _ = try open() }
    }

    @Test func aRestoredBackupDoesNotOfferNumbersAlreadyHandedOut() throws {
        let copy: (file: Data, recoveryKey: String), used: String
        do {
            let vault = try open(); try vault.importBatch(batch(syntheticNumbers(3)), prescriber: who)
            copy = try vault.backup(); used = try vault.reserve(syntheticDraft(), prescriber: who.key)
        }
        #expect(throws: (any Error).self) { _ = try NumberVault.restore(copy.file, recoveryKey: String(copy.recoveryKey.reversed()), nothingIssuedSince: true, directory: folder, environment: .homologation, secrets: secrets) }
        #expect(throws: (any Error).self) { _ = try NumberVault.restore(copy.file, recoveryKey: copy.recoveryKey, nothingIssuedSince: true, directory: folder, environment: .production, secrets: secrets) }
        let vault = try NumberVault.restore(copy.file, recoveryKey: copy.recoveryKey.lowercased(), nothingIssuedSince: true, directory: folder, environment: .homologation, secrets: secrets)
        #expect(vault.numbers.first { $0.id == used }?.state == .voided)
        #expect(vault.available("NRB", prescriber: who.key) == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.contains("-antes-") })
    }

    @Test func onAnotherMacABackupOnlyOffersNumbersWhenTheDoctorConfirms() throws {
        let copy: (file: Data, recoveryKey: String)
        do { let vault = try open(); try vault.importBatch(batch(syntheticNumbers(3)), prescriber: who); copy = try vault.backup() }
        #expect(!String(decoding: copy.file, as: UTF8.self).contains(syntheticNumbers(1)[0]))
        for (sure, expected) in [(true, 3), (false, 0)] {
            let vault = try NumberVault.restore(copy.file, recoveryKey: copy.recoveryKey, nothingIssuedSince: sure, directory: temporaryFolder(), environment: .homologation, secrets: MemorySecrets())
            #expect(vault.available("NRB", prescriber: who.key) == expected)
        }
    }

    @Test func transferredNumbersLeaveThisVault() throws {
        let vault = try open(); try vault.importBatch(batch(syntheticNumbers(4)), prescriber: who)
        _ = try vault.reserve(syntheticDraft(), prescriber: who.key)
        let moved = try NumberBatch(file: vault.transfer("NRB", prescriber: who).file())
        #expect(vault.available("NRB", prescriber: who.key) == 0)
        let other = try NumberVault(directory: temporaryFolder(), environment: .homologation, secrets: MemorySecrets())
        try other.importBatch(moved, prescriber: who)
        #expect(other.available("NRB", prescriber: who.key) == 3)
    }

    static func earlier() throws -> [String: String] {
        var root = URL(fileURLWithPath: #filePath); for _ in 0..<7 { root.deleteLastPathComponent() }
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: root.appending(path: "fixtures/number-vault-v1/reserved-issued-voided-signing.json")))
    }
    /// A vault written before drafts could carry a consultation (main at 0533dd2, December 2026), with one number in each state.
    @Test func aVaultWrittenByAnEarlierVersionStillOpens() throws {
        let saved = try Self.earlier()
        func bytes(_ name: String) throws -> Data { try #require(saved[name].flatMap { Data(base64Encoded: $0) }) }
        try bytes("arquivo").write(to: file)
        for name in ["chave.homologation", "memoria.homologation"] { try secrets.write(bytes(name), account: name) }
        let vault = try open()
        #expect(vault.numbers.map(\.state) == [.issued, .voided, .signing, .available, .available])
        let draft = try #require(vault.pending.first?.draft)
        #expect(draft.id.uuidString == saved["documento"] && draft.hash == saved["resumo"] && draft.encounterID == nil)
        try vault.startSigning(draft); try vault.issued(draft.id, pdfHash: "x")
        #expect(try vault.reserve(syntheticDraft(), prescriber: who.key) == vault.numbers[3].id)
    }

    @Test func aBackupOnlyGoesBackToItsOwnApp() throws {
        func restore(_ copy: (file: Data, recoveryKey: String), _ owner: NumberVault.Owner) throws -> NumberVault {
            try NumberVault.restore(copy.file, recoveryKey: copy.recoveryKey, nothingIssuedSince: true, directory: temporaryFolder(), environment: .homologation, secrets: MemorySecrets(), owner: owner)
        }
        for (owner, other) in [(NumberVault.Owner.rx, NumberVault.Owner.openpep), (.openpep, .rx)] {
            let vault = try NumberVault(directory: temporaryFolder(), environment: .homologation, secrets: MemorySecrets(), owner: owner)
            try vault.importBatch(batch(syntheticNumbers(2)), prescriber: who)
            let copy = try vault.backup()
            #expect(throws: (any Error).self) { _ = try restore(copy, other) }
            #expect(try restore(copy, owner).available("NRB", prescriber: who.key) == 2)
        }
        // Backups made before the mark are of OpenPEP Rx.
        let saved = try Self.earlier(), copy = (file: try #require(saved["backup"].flatMap { Data(base64Encoded: $0) }), recoveryKey: try #require(saved["recuperacao"]))
        #expect(throws: (any Error).self) { _ = try restore(copy, .openpep) }
        #expect(try restore(copy, .rx).available("NRB", prescriber: who.key) == 2)
    }

    @Test func simultaneousReservationsNeverShareANumber() async throws {
        let vault = try open(), key = who.key; try vault.importBatch(batch(syntheticNumbers(3)), prescriber: who)
        let taken = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<12 { group.addTask { try? vault.reserve(syntheticDraft(), prescriber: key) } }
            var all: [String] = []; for await value in group { if let value { all.append(value) } }; return all
        }
        #expect(taken.count == 3 && Set(taken).count == 3)
    }

    @Test func aSignedDocumentWaitsSealedUntilItsNumberIsIssued() throws {
        let draft = syntheticDraft(), other = syntheticDraft(), signed = Data("%PDF- sintético assinado".utf8)
        do {
            let vault = try open(); try vault.importBatch(batch(syntheticNumbers(2)), prescriber: who)
            _ = try vault.reserve(draft, prescriber: who.key)
            #expect(throws: VaultIssue.invalidStep) { try vault.keepSigned(signed, for: draft.id) }
            try vault.startSigning(draft); try vault.keepSigned(signed, for: draft.id)
        }
        let folder = folder.appending(path: "assinados-homologation"), kept = folder.appending(path: draft.id.uuidString + ".cofre")
        #expect(try !Data(contentsOf: kept).starts(with: signed.prefix(5)))
        let vault = try open()
        #expect(try vault.hasSigned(draft.id) && vault.signed(draft.id) == signed)
        #expect(throws: (any Error).self) { try vault.void(draft.id, reason: "teste") }
        // Sealed for one document: it does not open as another's.
        _ = try vault.reserve(other, prescriber: who.key); try vault.startSigning(other)
        try FileManager.default.copyItem(at: kept, to: folder.appending(path: other.id.uuidString + ".cofre"))
        #expect(throws: VaultIssue.damaged) { _ = try vault.signed(other.id) }
        try vault.issued(draft.id, pdfHash: "x")
        #expect(!vault.hasSigned(draft.id) && !FileManager.default.fileExists(atPath: kept.path))
    }

    @Test(arguments: [(200, NumberVault.RequestState.received), (204, .refused), (500, .uncertain), (302, .uncertain)])
    func aRequestIsSentOnceAndItsSecretsNeverReachTheVault(_ status: Int, _ expected: NumberVault.RequestState) async throws {
        final class Calls: @unchecked Sendable { private let lock = NSLock(); private var count = 0; func add() { lock.withLock { count += 1 } }; var value: Int { lock.withLock { count } } }
        let vault = try open(), intent = try intent("NRB", 10), calls = Calls()
        try vault.prepare(intent, prescriber: who.key)
        let answer = try JSONSerialization.data(withJSONObject: ["numeroReceita": syntheticNumbers(10)])
        let client = SNCRClient(send: { request in
            calls.add()
            let token = request.url!.path.hasSuffix("token")
            if !token { #expect(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Authorization") == "Bearer SYNTHETIC_SECRET") }
            return (token ? Data(#"{"token_type":"Bearer","access_token":"SYNTHETIC_SECRET"}"#.utf8) : answer,
                HTTPURLResponse(url: request.url!, statusCode: token ? 200 : status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
        })
        let url = URL(string: "https://rx.openpep.com.br/sncr/retorno?state=\(intent.state)&session_id=SYNTHETIC_SESSION")!
        try await client.execute(intent, returnedURL: url, store: vault)
        await #expect(throws: (any Error).self) { try await client.execute(intent, returnedURL: url, store: vault) }
        #expect(calls.value == 2 && vault.requests.map(\.state) == [expected] && vault.numbers.count == (expected == .received ? 10 : 0))
        // Not even inside what is sealed.
        let kept = String(decoding: vault.requests[0].response ?? Data(), as: UTF8.self) + String(describing: vault.requests[0])
        #expect(!kept.contains("SYNTHETIC_SECRET") && !kept.contains("SYNTHETIC_SESSION"))
    }

    private func intent(_ type: String, _ quantity: Int) throws -> SNCRClient.Intent { try syntheticIntent(type, quantity) }
}
