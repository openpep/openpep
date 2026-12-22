// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPAssinador
import Foundation
import Observation
import OpenPEPDocumentos

/// Everything the app keeps, in its own container: patients, templates, the current draft and the signed PDFs.
@MainActor @Observable public final class RxStore {
    public let root: URL
    public private(set) var patients: [RxPatient] = []
    public private(set) var templates: [RxTemplate] = []
    public private(set) var records: [RxRecord] = []
    /// Archive folders that could not be read. They stay on disk, untouched.
    public private(set) var unreadable: [URL] = []

    public init(root: URL) throws {
        self.root = root
        let manager = FileManager.default
        try manager.createDirectory(at: root.appending(path: "documentos"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        patients = try read([RxPatient].self, "pacientes.json") ?? []
        templates = try read([RxTemplate].self, "modelos.json") ?? []
        for folder in try manager.contentsOfDirectory(at: root.appending(path: "documentos"), includingPropertiesForKeys: nil) {
            if folder.lastPathComponent.hasPrefix(".") { continue }
            if let data = try? Data(contentsOf: folder.appending(path: "documento.json")), let record = try? JSONDecoder().decode(RxRecord.self, from: data),
               record.id.uuidString.lowercased() == folder.lastPathComponent { records.append(record) } else { unreadable.append(folder) }
        }
        records.sort { $0.signedAt > $1.signedAt }
    }
    public static func defaultRoot() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appending(path: "OpenPEP Rx")
    }
    private func read<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
        let url = root.appending(path: name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: url)) }
        catch { throw CockpitError.message("Não foi possível ler \(name). O arquivo foi preservado em \(url.path).") }
    }
    private func write(_ value: some Encodable, _ name: String) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(value).write(to: root.appending(path: name), options: .atomic)
    }

    public func save(_ patient: RxPatient) throws {
        guard !patient.document.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw CockpitError.message("Informe o nome do paciente.") }
        guard patient.document.cpf.isEmpty || PatientCPF.isStructurallyValid(patient.document.cpf) else { throw CockpitError.message("Confira os 11 dígitos do CPF.") }
        guard patient.document.cpf.isEmpty || !patients.contains(where: { $0.id != patient.id && Self.digits($0.document.cpf) == Self.digits(patient.document.cpf) }) else {
            throw CockpitError.message("Já existe um paciente com este CPF.")
        }
        guard patient.email.isEmpty || ContactDestination.email(patient.email) != nil else { throw CockpitError.message("Informe um e-mail válido.") }
        var next = patients
        if let index = next.firstIndex(where: { $0.id == patient.id }) { next[index] = patient } else { next.append(patient) }
        next.sort { $0.document.name.localizedStandardCompare($1.document.name) == .orderedAscending }
        try write(next, "pacientes.json"); patients = next
    }
    private static func digits(_ value: String) -> String { PatientInputText.asciiDigits(value) }
    public func patients(matching query: String) -> [RxPatient] {
        let words = PatientSearch.normalize(query).split(separator: " "), digits = Self.digits(query)
        return patients.filter { patient in
            let name = PatientSearch.normalize(patient.document.name)
            return words.allSatisfy { name.contains($0) } || (digits.count >= 3 && Self.digits(patient.document.cpf).contains(digits))
        }
    }
    public func patient(_ id: UUID?) -> RxPatient? { patients.first { $0.id == id } }

    public func save(_ template: RxTemplate) throws {
        guard !template.name.trimmingCharacters(in: .whitespaces).isEmpty, !template.text.isEmpty else { throw CockpitError.message("Dê um nome ao modelo e escreva o texto.") }
        var next = templates.filter { $0.id != template.id }; next.append(template)
        next.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        try write(next, "modelos.json"); templates = next
    }
    public func removeTemplate(_ id: UUID) throws {
        let next = templates.filter { $0.id != id }; try write(next, "modelos.json"); templates = next
    }

    public func composition() throws -> RxComposition { try read(RxComposition.self, "rascunho.json") ?? RxComposition() }
    public func save(_ composition: RxComposition) throws { try write(composition, "rascunho.json") }

    // MARK: Archive

    func folder(_ id: UUID) -> URL { root.appending(path: "documentos").appending(path: id.uuidString.lowercased()) }
    public func pdfURL(_ record: RxRecord) -> URL { folder(record.id).appending(path: "documento.pdf") }
    public func termURL(_ record: RxRecord) -> URL? { record.termSHA256 == nil ? nil : folder(record.id).appending(path: "termo.pdf") }

    /// The folder appears complete or not at all, and a document already archived is never replaced.
    @discardableResult public func archive(_ draft: RxDraft, pdf: Data, term: Data?, number: String?, environment: SNCREnvironment, format: SignatureProfile.Format? = nil, signedAt: Date = Date()) throws -> RxRecord {
        guard pdf.starts(with: Data("%PDF-".utf8)) else { throw CockpitError.invalidPDF }
        let record = RxRecord(draft: draft, number: number, environment: environment, signedAt: signedAt,
            pdfSHA256: SNCRNumbering.hash(pdf), termSHA256: term.map(SNCRNumbering.hash), format: format?.rawValue)
        let destination = folder(draft.id), staging = root.appending(path: "documentos/.novo-" + UUID().uuidString)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw CockpitError.message("Este documento já foi guardado.") }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try pdf.write(to: staging.appending(path: "documento.pdf"))
            try term?.write(to: staging.appending(path: "termo.pdf"))
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try encoder.encode(record).write(to: staging.appending(path: "documento.json"))
            try FileManager.default.moveItem(at: staging, to: destination)
        } catch { try? FileManager.default.removeItem(at: staging); throw error }
        records.insert(record, at: 0)
        return record
    }
    /// The archived bytes, refused when they are not the ones that were signed.
    public func pdf(_ record: RxRecord) throws -> Data {
        let data = try Data(contentsOf: pdfURL(record))
        guard SNCRNumbering.hash(data) == record.pdfSHA256 else { throw CockpitError.message("O PDF guardado foi alterado fora do app e não será enviado.") }
        return data
    }
    public func term(_ record: RxRecord) throws -> Data? {
        guard let url = termURL(record) else { return nil }
        let data = try Data(contentsOf: url)
        guard SNCRNumbering.hash(data) == record.termSHA256 else { throw CockpitError.message("O termo guardado foi alterado fora do app e não será enviado.") }
        return data
    }
    public func records(of patientID: UUID) -> [RxRecord] { records.filter { $0.draft.patientID == patientID } }
}
