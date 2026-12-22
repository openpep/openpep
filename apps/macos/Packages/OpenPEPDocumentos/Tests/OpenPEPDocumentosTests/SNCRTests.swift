// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Testing
@testable import OpenPEPDocumentos

/// Every number here is synthetic.
struct SNCRTests {
    @Test(arguments: ["9911.6-35.0000001", "9911.6-35.999999001", "99116350000001", "9911635999999001"])
    func acceptsFourteenAndSixteenDigitsWithOrWithoutTheMask(_ value: String) throws {
        #expect(SNCRNumbering.validNumber(value))
        #expect(try SNCRClient.numbers(["numeroReceita": [value]], type: "NRB", quantity: 10) == [value])
        #expect(try SNCRClient.numbers(["numerosReceita": "[\(value)]"], type: "NRB", quantity: 10) == [value])
        #expect(try SNCRClient.numbers(["numeracoesReceita": "\"\(value)\""], type: "NRB", quantity: 10) == [value])
    }
    @Test(arguments: ["", "9911.6-35.00000001", "991163500000011", "9911.6-35.0000001 ", "9911635\n0000001", "٩٩١١٦٣٥٠٠٠٠٠٠١", "9911.6-35.000000A"])
    func refusesAnythingElse(_ value: String) { #expect(!SNCRNumbering.validNumber(value)) }
    @Test(arguments: [("9911.6-35.0000001", "9911.6-35.0001000"), ("9911.6-35.999999000", "9911.6-35.999999999"),
                      ("9911635000000001", "9911635000001000")])
    func expandsARangeKeepingItsFormat(_ start: String, _ end: String) throws {
        let numbers = try SNCRClient.numbers(["inicio": start, "fim": end, "quantidade": 1000], type: "RET", quantity: 1000)
        #expect(numbers.count == 1000 && numbers.first == start && numbers.last == end)
    }
    @Test func rangeOfTheWrongSizeOrPrefixIsRefused() {
        for (start, end, count) in [("9911.6-35.0000001", "9911.6-36.0001000", 1000), ("9911.6-35.0000001", "9911.6-35.0000999", 1000),
                                    ("9911.6-35.0000001", "9911.6-35.0001000", 999), ("9911.6-35.0000001", "9911.6-35.000001000", 1000)] {
            #expect(throws: (any Error).self) { try SNCRClient.numbers(["inicio": start, "fim": end, "quantidade": count], type: "RCE", quantity: 1000) }
        }
    }
    @Test func theSameNumberWithAndWithoutTheMaskIsADuplicate() {
        #expect(throws: (any Error).self) {
            try SNCRClient.numbers(["numeroReceita": ["9911.6-35.0000001", "99116350000001"]], type: "NRB", quantity: 10)
        }
    }
    @Test func everyStepIsWrittenBeforeTheNext() async throws {
        let store = Ledger()
        let client = SNCRClient(send: { request in
            store.log(request.url!.path.hasSuffix("token") ? "token" : "pedido")
            return try reply(request, 200, ["numeroReceita": ["99116350000001"]])
        })
        try await client.execute(intent, returnedURL: returned, store: store)
        #expect(store.events == ["claim", "token", "pedido", "resposta 200", "fim"])
        #expect(store.outcome == .received(["99116350000001"]))
    }
    @Test func refusedLoginNeverAsksForNumbersAndALostAnswerIsUncertain() async throws {
        let refused = Ledger()
        try await SNCRClient(send: { request in refused.log("rede"); return try reply(request, 401, [:], token: 401) }).execute(intent, returnedURL: returned, store: refused)
        #expect(refused.events == ["claim", "rede", "fim"] && refused.outcome == .notSent)
        let lost = Ledger()
        try await SNCRClient(send: { request in
            guard request.url!.path.hasSuffix("token") else { throw URLError(.timedOut) }
            return try reply(request, 200, [:])
        }).execute(intent, returnedURL: returned, store: lost)
        #expect(lost.outcome == .uncertain)
        let odd = Ledger()
        try await SNCRClient(send: { try reply($0, 200, ["outro": "formato"]) }).execute(intent, returnedURL: returned, store: odd)
        #expect(odd.outcome == .quarantine && odd.events.contains("resposta 200"))
    }
    @Test func anAnswerThatCannotBeKeptIsNotUsed() async throws {
        let store = Ledger(); store.failsToKeep = true
        try await SNCRClient(send: { try reply($0, 200, ["numeroReceita": ["99116350000001"]]) }).execute(intent, returnedURL: returned, store: store)
        #expect(store.outcome == .uncertain)
    }
}

private let intent = SNCRClient.Intent(id: UUID(), state: "synthetic-state", createdAt: Date(),
    callback: URL(string: "https://synthetic.invalid.br/sncr/retorno")!, type: "NRB", quantity: 10, registration: "000001", uf: "SP", cnpj: "")
private let returned = URL(string: "https://synthetic.invalid.br/sncr/retorno?state=synthetic-state&session_id=SYNTHETIC")!

private func reply(_ request: URLRequest, _ status: Int, _ body: [String: Any], token: Int = 200) throws -> (Data, HTTPURLResponse) {
    let login = request.url!.path.hasSuffix("token")
    let json: [String: Any] = login ? ["token_type": "Bearer", "access_token": "SYNTHETIC"] : body
    return (try JSONSerialization.data(withJSONObject: json),
            HTTPURLResponse(url: request.url!, statusCode: login ? token : status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
}

private final class Ledger: NumberLedgerStore, @unchecked Sendable {
    let environment = SNCREnvironment.homologation
    var events: [String] = [], outcome: SNCRClient.Outcome?, failsToKeep = false
    func log(_ event: String) { events.append(event) }
    func claim(_ intent: SNCRClient.Intent) throws { log("claim") }
    func keepResponse(_ body: Data, http: Int, for intent: SNCRClient.Intent) throws {
        if failsToKeep { throw CocoaError(.fileWriteOutOfSpace) }
        log("resposta \(http)")
    }
    func finish(_ intent: SNCRClient.Intent, outcome: SNCRClient.Outcome, http: Int?) throws { log("fim"); self.outcome = outcome }
}
