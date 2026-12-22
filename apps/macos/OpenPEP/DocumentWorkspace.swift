// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import CryptoKit
import OpenPEPDocumentos

struct DocumentReviewRecord: Codable {
    var fingerprints: [String: String] = [:]
    static let directoryName = "document-reviews"
    static func fingerprint(section: ConsultationTextSection, text: String, patientName: String,
                            identity: DoctorDocumentIdentity) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let fields = [section.rawValue, text, patientName]
        var data = (try? encoder.encode(fields)) ?? Data()
        data.append((try? encoder.encode(identity)) ?? Data())
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func url(patient: PatientSummary, encounterID: String) -> URL {
        patient.url.appending(path: "content/\(directoryName)/\(encounterID).json")
    }
    static func read(patient: PatientSummary, encounterID: String) -> Self {
        let url = url(patient: patient, encounterID: encounterID)
        guard (try? requireSafe(url)) != nil, let data = try? Data(contentsOf: url), data.count <= 32_000,
              let record = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return record
    }
    func save(patient: PatientSummary, encounterID: String) throws {
        guard OpenPEPIdentifier.isEncounter(encounterID) else { throw ConsultationFieldsError.ambiguous }
        let url = Self.url(patient: patient, encounterID: encounterID)
        try Self.requireSafe(url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
    static func inspect(directory: URL, encounterIDs: Set<String>) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try requireSafe(directory)
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            try requireSafe(file)
            let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard file.pathExtension == "json", encounterIDs.contains(file.deletingPathExtension().lastPathComponent),
                  properties.isRegularFile == true, (properties.fileSize ?? Int.max) <= 32_000 else { throw ConsultationFieldsError.ambiguous }
            let record = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
            let known = Set(ConsultationTextSection.documentSections.map(\.rawValue))
            guard Set(record.fingerprints.keys).isSubset(of: known), record.fingerprints.values.allSatisfy({
                $0.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil
            }) else { throw ConsultationFieldsError.ambiguous }
        }
    }

    private static func requireSafe(_ url: URL) throws {
        var component = url
        while component.path != "/" {
            if (try? component.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw ConsultationFieldsError.ambiguous
            }
            component.deleteLastPathComponent()
        }
    }
}

/// Reuse only verified final consultations; selecting a row creates an editable proposal.
struct PreviousPrescription: Identifiable {
    let id: String
    var date = Date.distantPast
    let label: String
    let text: String
    /// Empty when the prescription was written as free text, which can only be repeated whole.
    let medications: [CockpitPrescription.Medication]
    /// The chosen items added to what is being written, as text of the prescription section.
    func renewed(keeping chosen: Set<UUID>, into current: String, patient: PatientSummary, catalog: CockpitMedicationCatalog) throws -> String {
        var list = try UnifiedPrescription(patient: patient, text: current)
        try list.renew(medications.filter { chosen.contains($0.id) }, catalog: catalog)
        return list.text
    }
    /// Nil for free text.
    var renewal: PrescriptionRenewal? { medications.isEmpty ? nil : .init(id: id, date: date, medications: medications) }
    static func from(_ patient: PatientSummary) -> [Self] {
        patient.encounters.sorted { $0.metadata.startedAt > $1.metadata.startedAt }.compactMap { encounter in
            guard case let .verified(finalization) = encounter.finalizationStatus,
                  let page = try? LinearConsultationPage(body: finalization.finalNote.body),
                  let text = page.text(for: .medication), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let started = ISO8601DateFormatter().date(from: encounter.metadata.startedAt)
            let date = started?.formatted(date: .numeric, time: .omitted) ?? String(encounter.metadata.startedAt.prefix(10))
            let name = PrescriptionPage(text: DocumentPages.split(text)[0]).medications.first?.name ?? "Receituário"
            let list = text.contains(UnifiedPrescription.marker) ? try? UnifiedPrescription(patient: patient, text: text) : nil
            return Self(id: encounter.metadata.encounterID, date: started ?? .distantPast, label: date + " · " + String(name.prefix(70)), text: text,
                        medications: list?.draft.medications.filter { !$0.nome.isEmpty } ?? [])
        }
    }
}

extension OwnPosologies {
    /// From the finalized consultations of the open vault. Drafts and free-text prescriptions do not count.
    init(patients: [PatientSummary], hidden: Set<String> = []) {
        self.init(patients.flatMap { patient in
            PreviousPrescription.from(patient).filter { !$0.medications.isEmpty }.map {
                Source(date: $0.date, patientName: patient.displayName, medications: $0.medications)
            }
        }, hidden: hidden)
    }
}

enum DocumentReviewSelection {
    static func matches(_ selected: [ConsultationDocumentPreview], current: [ConsultationDocumentPreview]) -> Bool {
        !selected.isEmpty && Set(selected.map(\.section)).count == selected.count && selected.allSatisfy { item in
            current.contains { $0.section == item.section && $0.fingerprint == item.fingerprint }
        }
    }
}
