// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

public struct PostalAddress: Codable, Equatable, Sendable {
    public var postalCode = ""
    public var street = ""
    public var number = ""
    public var complement = ""
    public var neighborhood = ""
    public var city = ""
    public var state = ""
    public init(postalCode: String = "", street: String = "", number: String = "", complement: String = "", neighborhood: String = "", city: String = "", state: String = "") {
        self.postalCode = postalCode; self.street = street; self.number = number; self.complement = complement
        self.neighborhood = neighborhood; self.city = city; self.state = state
    }
    /// As documents print it, before city and UF.
    public var line: String { [street, number, complement, neighborhood].filter { !$0.isEmpty }.joined(separator: ", ") }

    /// Writes what the CEP answered. What was typed while the answer was on its way stays, and so does
    /// an address typed before any CEP when `keepsTyped`.
    public mutating func fill(_ found: [String: String], since before: PostalAddress, keepsTyped: Bool) {
        for (key, field) in [("street", \PostalAddress.street), ("district", \.neighborhood), ("city", \.city), ("state", \.state)] {
            guard self[keyPath: field] == before[keyPath: field], !keepsTyped || self[keyPath: field].isEmpty else { continue }
            self[keyPath: field] = found[key] ?? ""
        }
    }
}

/// Finds an address by CEP on ViaCEP. Only the CEP is sent.
public enum PostalCodeLookup {
    public static func fetch(_ cep: String) async throws -> [String: String] {
        guard cep.count == 8, cep.allSatisfy({ $0.isASCII && $0.isNumber }),
              let url = URL(string: "https://viacep.com.br/ws/\(cep)/json/") else {
            throw URLError(.badURL)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try decode(data)
    }

    public static func decode(_ data: Data) throws -> [String: String] {
        struct Address: Decodable {
            let cep: String
            let logradouro: String
            let bairro: String
            let localidade: String
            let uf: String
        }
        // Missing `cep` also rejects ViaCEP's {"erro": true} response.
        let value = try JSONDecoder().decode(Address.self, from: data)
        return ["street": value.logradouro, "district": value.bairro,
                "city": value.localidade, "state": value.uf]
    }
}

public struct PostalAddressFields: View {
    public typealias Search = @Sendable (String) async throws -> [String: String]
    @Binding var address: PostalAddress
    let search: Search?
    let allowed: Binding<Bool>?
    @State private var message: String?
    @State private var requested = ""
    @State private var keepsTyped: Bool

    /// `search` asks an outside service. With `allowed`, nothing is asked until the person turns it on here.
    public init(address: Binding<PostalAddress>, search: Search? = nil, allowed: Binding<Bool>? = nil) {
        _address = address; self.search = search; self.allowed = allowed
        _keepsTyped = State(initialValue: PatientInputText.asciiDigits(address.wrappedValue.postalCode).count != 8)
    }
    private struct Request: Equatable { let cep: String, allowed: Bool }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                DoctorProfileField("CEP", text: Binding(get: { address.postalCode }, set: { address.postalCode = $0; requested = PatientInputText.asciiDigits($0) }),
                    prompt: "00000-000", formatter: DoctorProfileInput.cep, issue: DoctorProfileInput.cepIssue(address.postalCode)).frame(maxWidth: 150)
                DoctorProfileField("Logradouro", text: $address.street)
                DoctorProfileField("Número", text: $address.number).frame(maxWidth: 100)
            }
            if search != nil, let allowed {
                Toggle("Completar o endereço pelo CEP (envia só o CEP ao serviço ViaCEP)", isOn: Binding(get: { allowed.wrappedValue }, set: {
                    allowed.wrappedValue = $0
                    if $0 { requested = PatientInputText.asciiDigits(address.postalCode) }
                })).font(.callout)
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            HStack(alignment: .top, spacing: 16) {
                DoctorProfileField("Complemento", text: $address.complement)
                DoctorProfileField("Bairro", text: $address.neighborhood)
            }
            HStack(alignment: .top, spacing: 16) {
                DoctorProfileField("Cidade", text: $address.city)
                DoctorProfileField("UF", text: $address.state, formatter: DoctorProfileInput.state, issue: DoctorProfileInput.stateIssue(address.state)).frame(maxWidth: 80)
            }
        }
        .task(id: Request(cep: requested, allowed: allowed?.wrappedValue ?? true)) {
            let cep = requested
            guard let search, allowed?.wrappedValue ?? true, cep.count == 8 else { message = nil; return }
            let before = address
            do {
                try await Task.sleep(for: .milliseconds(500))
                message = "Buscando endereço…"
                let found = try await search(cep)
                try Task.checkCancellation()
                guard PatientInputText.asciiDigits(address.postalCode) == cep else { return }
                address.fill(found, since: before, keepsTyped: keepsTyped)
                keepsTyped = false; message = nil
            } catch {
                if !Task.isCancelled { message = "Endereço não encontrado. Preencha manualmente." }
            }
        }
    }
}
