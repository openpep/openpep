// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import OpenPEPDocumentos

/// A file of numbers: downloaded from the request page of rx.openpep.com.br, or written by a transfer.
/// It carries the SNCR's own answer, read again here with the same rules as a request made by the app.
public struct NumberBatch: Codable, Equatable, Sendable {
    public static let format = "openpep-rx.numeros"
    public static let maximumBytes = 400_000
    public var format = NumberBatch.format
    public var version = 1
    public var id: UUID
    public var environment: String
    public var type: String
    public var crm: String
    public var uf: String
    public var quantity: Int
    public var issuedAt: Date
    /// The answer's body, as text.
    public var response: String

    init(environment: SNCREnvironment, type: String, crm: String, uf: String, issuedAt: Date, list: [String]) throws {
        id = UUID(); self.environment = environment == .production ? "prd" : "hmg"; self.type = type; self.crm = crm; self.uf = uf
        quantity = list.count; self.issuedAt = issuedAt
        response = String(decoding: try JSONSerialization.data(withJSONObject: ["numeroReceita": list]), as: UTF8.self)
    }
    public init(file: Data) throws {
        guard file.count <= Self.maximumBytes else { throw Self.invalid }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let value = try? decoder.decode(Self.self, from: file), value.format == Self.format, value.version == 1 else { throw Self.invalid }
        self = value
    }
    public func file() throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(self)
    }
    var digest: String { SNCRNumbering.hash(Data(response.utf8)) }
    private static var invalid: CockpitError { .message("Este arquivo não é um lote de números do OpenPEP Rx.") }
    private static func trimmed(_ crm: String) -> String { String(crm.drop { $0 == "0" }) }

    func numbers(for prescriber: CockpitPrescription.Prescriber, environment: SNCREnvironment) throws -> [String] {
        guard self.environment == (environment == .production ? "prd" : "hmg") else {
            throw CockpitError.message("Este lote é de \(self.environment == "prd" ? "produção" : "homologação"), e o app está em \(environment.label).")
        }
        guard Self.trimmed(crm) == Self.trimmed(prescriber.crm), !crm.isEmpty, uf == prescriber.uf else {
            throw CockpitError.message("Este lote é do CRM \(crm)/\(uf), diferente do cadastrado em Dados do médico.")
        }
        guard (1...1000).contains(quantity), let object = try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any] else { throw Self.invalid }
        // A transfer of what was left of a range comes as a list.
        let range = object["inicio"] != nil
        guard range == false || ["RCE", "RET"].contains(type) else { throw Self.invalid }
        do { return try SNCRClient.numbers(object, type: range ? type : "NRB", quantity: quantity) }
        catch { throw CockpitError.message("A numeração deste lote não confere com o pedido. Nada foi importado.") }
    }
}
