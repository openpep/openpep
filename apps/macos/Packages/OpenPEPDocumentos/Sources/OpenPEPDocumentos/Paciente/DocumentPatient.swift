// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// What a document prints about the patient, whatever the app that keeps the registration.
public struct DocumentPatient: Codable, Equatable, Sendable {
    public var name = ""
    public var cpf = ""
    /// AAAA-MM-DD.
    public var birthDate = ""
    public var phone = ""
    public var address = ""
    public var city = ""
    public var state = ""

    public init(
        name: String = "",
        cpf: String = "",
        birthDate: String = "",
        phone: String = "",
        address: String = "",
        city: String = "",
        state: String = ""
    ) {
        self.name = name
        self.cpf = cpf
        self.birthDate = birthDate
        self.phone = phone
        self.address = address
        self.city = city
        self.state = state
    }
}
