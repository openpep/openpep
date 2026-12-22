// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import ImageIO
import UniformTypeIdentifiers

public struct DoctorOffice: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name = ""
    public var postalCode = ""
    public var street = ""
    public var number = ""
    public var complement = ""
    public var neighborhood = ""
    public var city = ""
    public var state = ""
    public var phone = ""

    public var postal: PostalAddress {
        get { PostalAddress(postalCode: postalCode, street: street, number: number, complement: complement, neighborhood: neighborhood, city: city, state: state) }
        set {
            postalCode = newValue.postalCode; street = newValue.street; number = newValue.number; complement = newValue.complement
            neighborhood = newValue.neighborhood; city = newValue.city; state = newValue.state
        }
    }
    public var address: String {
        [name, [street, number, complement].filter { !$0.isEmpty }.joined(separator: ", "),
         [neighborhood, city, state, postalCode].filter { !$0.isEmpty }.joined(separator: " · ")]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    public init(
        id: UUID = UUID(),
        name: String = "",
        postalCode: String = "",
        street: String = "",
        number: String = "",
        complement: String = "",
        neighborhood: String = "",
        city: String = "",
        state: String = "",
        phone: String = ""
    ) {
        self.id = id
        self.name = name
        self.postalCode = postalCode
        self.street = street
        self.number = number
        self.complement = complement
        self.neighborhood = neighborhood
        self.city = city
        self.state = state
        self.phone = phone
    }
}

public struct DoctorDocumentIdentity: Codable, Equatable, Sendable {
    public var signatureText: String
    public var contactText: String
    public var signaturePNG: Data?

    public init(signatureText: String, contactText: String, signaturePNG: Data? = nil) {
        self.signatureText = signatureText
        self.contactText = contactText
        self.signaturePNG = signaturePNG
    }
}

public struct DoctorProfile: Codable, Equatable, Sendable {
    public var fullName = ""
    public var preferredName = ""
    public var specialty = ""
    public var registration = ""
    public var rqe = ""
    public var cpf = ""
    public var phone = ""
    public var email = ""
    public var offices: [DoctorOffice] = []
    public var defaultOfficeID: UUID?
    public var signaturePNG: Data?
    public var appliesSignatureImage = false
    public var printsCPF = false

    public var displayName: String { preferredName.isEmpty ? fullName : preferredName }
    public var documentIdentity: DoctorDocumentIdentity {
        let office = offices.first { $0.id == defaultOfficeID } ?? offices.first
        let identification = [fullName, registration, specialty, rqe.isEmpty ? "" : "RQE \(rqe)"]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let contact = [office?.address ?? "", office?.phone.isEmpty == false ? office!.phone : phone,
                       email, printsCPF && !cpf.isEmpty ? "CPF \(cpf)" : ""]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        return DoctorDocumentIdentity(signatureText: identification, contactText: contact,
            signaturePNG: appliesSignatureImage ? signaturePNG : nil)
    }

    public init(
        fullName: String = "",
        preferredName: String = "",
        specialty: String = "",
        registration: String = "",
        rqe: String = "",
        cpf: String = "",
        phone: String = "",
        email: String = "",
        offices: [DoctorOffice] = [],
        defaultOfficeID: UUID? = nil,
        signaturePNG: Data? = nil,
        appliesSignatureImage: Bool = false,
        printsCPF: Bool = false
    ) {
        self.fullName = fullName
        self.preferredName = preferredName
        self.specialty = specialty
        self.registration = registration
        self.rqe = rqe
        self.cpf = cpf
        self.phone = phone
        self.email = email
        self.offices = offices
        self.defaultOfficeID = defaultOfficeID
        self.signaturePNG = signaturePNG
        self.appliesSignatureImage = appliesSignatureImage
        self.printsCPF = printsCPF
    }
    /// Takes the identifier, not the office: a binding to it is no longer valid once it leaves the list.
    public mutating func removeOffice(_ id: DoctorOffice.ID) {
        offices.removeAll { $0.id == id }
        if defaultOfficeID == id { defaultOfficeID = offices.first?.id }
    }
}

public enum DoctorProfileStore {
    public static let key = "openpep.doctor-profile.v1"
    public static func load(defaults: UserDefaults = .standard) -> DoctorProfile {
        if let data = defaults.data(forKey: key), let profile = try? JSONDecoder().decode(DoctorProfile.self, from: data) {
            return profile
        }
        var profile = DoctorProfile()
        profile.fullName = defaults.string(forKey: DocumentProfessionalSettings.nameKey) ?? ""
        profile.registration = defaults.string(forKey: DocumentProfessionalSettings.registrationKey) ?? ""
        return profile
    }

    public static func save(_ profile: DoctorProfile, defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(profile), forKey: key)
    }

    public static func normalizedSignature(_ data: Data) throws -> Data {
        guard data.count <= 5_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { throw DoctorProfileIssue.invalidImage }
        let result = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(result, UTType.png.identifier as CFString, 1, nil) else {
            throw DoctorProfileIssue.invalidImage
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output), result.length <= 5_000_000 else { throw DoctorProfileIssue.invalidImage }
        return result as Data
    }
}

public enum DoctorProfileIssue: LocalizedError {
    case invalidImage
    public var errorDescription: String? { "Escolha uma imagem PNG ou JPEG de até 5 MB para a assinatura." }
}

public enum DocumentProfessionalSettings {
    public static let nameKey = "openpep.documents.professional-name"
    public static let registrationKey = "openpep.documents.professional-registration"
    public static var signature: String { DoctorProfileStore.load().documentIdentity.signatureText }
}
