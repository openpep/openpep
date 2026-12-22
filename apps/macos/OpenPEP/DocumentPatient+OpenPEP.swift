// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import OpenPEPDocumentos

extension DocumentPatient {
    init(_ patient: PatientSummary) {
        self.init(name: patient.record?.fullName ?? patient.displayName,
            cpf: patient.record?.identifiers.first(where: { $0.type == .cpf })?.value ?? "",
            birthDate: patient.record?.birthDate ?? "",
            phone: patient.record?.contacts.first(where: { $0.type == .phone })?.value ?? "")
        if case let .mapping(address) = patient.record?.extensions["x_openpep_registration"] {
            func value(_ key: String) -> String {
                if case let .string(text) = address[key] { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
                return ""
            }
            self.address = [value("street"), value("number"), value("complement"), value("district"), value("postal_code")]
                .filter { !$0.isEmpty }.joined(separator: ", ")
            city = value("city"); state = value("state").uppercased()
        }
    }
}

extension CockpitPrescription {
    init(patient: PatientSummary) { self.init(patient: DocumentPatient(patient)) }
}

extension UnifiedPrescription {
    init(patient: PatientSummary, text: String) throws { try self.init(patient: DocumentPatient(patient), text: text) }
    func proposal(for patient: PatientSummary) throws -> Self { try proposal(for: DocumentPatient(patient)) }
}
