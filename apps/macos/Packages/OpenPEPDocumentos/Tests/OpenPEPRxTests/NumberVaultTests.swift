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

    /// The file website/test/sncr.test.mjs expects from the request page.
    @Test func theFileOfTheRequestPageIsRead() throws {
        let root = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let batch = try NumberBatch(file: Data(contentsOf: root.appending(path: "website/test/numeros-sintetico.json")))
        let vault = try open(); try vault.importBatch(batch, prescriber: who)
        #expect(vault.available("NRB", prescriber: who.key) == 2)
        #expect(throws: (any Error).self) { try vault.importBatch(batch, prescriber: who) }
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

    private func intent(_ type: String, _ quantity: Int) throws -> SNCRClient.Intent { try syntheticIntent(type, quantity) }
}
