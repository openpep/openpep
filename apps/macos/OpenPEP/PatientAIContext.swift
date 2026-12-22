// SPDX-License-Identifier: AGPL-3.0-or-later

import CryptoKit
import Foundation
import OpenPEPDocumentos

struct PatientAIContext: Sendable {
    let patient: PatientSummary
    let writingAllowed: Bool
    let entries: [PatientHistoryEntry]
    let excludedCount: Int
    let fingerprint: String
    let input: String
    /// Active complementary notes followed by the legacy corrections file, as sent to the model.
    let corrections: String
    /// The same sources without complementary notes and corrections.
    let evidenceFingerprint: String

    static let maximumCharacters = 180_000

    /// `enforcesLimit: false` only for a reader that never sends `input` whole, such as the tools
    /// that let the model read a large record in parts.
    static func load(context: PatientHistoryContext, corrections: String,
                     includeDrafts: Bool = false, enforcesLimit: Bool = true) throws -> PatientAIContext {
        let granted = context.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
        let vault = try VaultReader().open(context.vaultURL)
        guard let patient = vault.patients.first(where: { $0.patientID == context.patientID }) else {
            throw PatientAIIssue.patientUnavailable
        }
        let history = try PatientHistoryReader().load(patientID: context.patientID,
            vaultURL: context.vaultURL, authorizationURL: context.authorizationURL)
        return try make(patient: patient, entries: history.entries, corrections: corrections,
                        includeDrafts: includeDrafts, writingAllowed: vault.writingAllowed, enforcesLimit: enforcesLimit)
    }

    static func make(patient: PatientSummary, entries all: [PatientHistoryEntry],
                     corrections legacy: String, includeDrafts: Bool = false, writingAllowed: Bool = true,
                     enforcesLimit: Bool = true) throws -> PatientAIContext {
        let corrections = complementaryCorrections(patient: patient, legacy: legacy)
        let draftIDs = Set(patient.encounters.filter { $0.finalizationStatus == .draft }.map { $0.metadata.encounterID })
        let provisionalAssets = Set(patient.rawAssets.filter { $0.encounterID.map(draftIDs.contains) == true }.map(\.assetID))
        let provenanceAssets = Set(patient.encounters.flatMap { $0.draft.metadata.sourceIDs })
        let entries = all.filter {
            // Complementary notes reach the model only as corrections, never as [Fn] evidence.
            !$0.isComplementary &&
            ($0.assetID.map { !provenanceAssets.contains($0) } ?? true) &&
            (includeDrafts || !($0.assetID.map(provisionalAssets.contains) ?? false)) &&
            $0.issue == nil && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (includeDrafts || !$0.source.hasPrefix("content/notes/drafts/"))
        }
        let pieces = entries.enumerated().map { index, source in
            "[F\(index + 1)] \(source.title) · \(source.timestamp) · \(source.status)\n\(UnifiedPrescription.clinicalText(source.text))"
        }
        let input = pieces.joined(separator: "\n\n") + "\n\nCorreções humanas (preservar):\n" + corrections
        guard !enforcesLimit || input.count <= maximumCharacters else { throw PatientAIIssue.tooLong }
        // Includes unavailable and excluded entries so deletion, finalization and
        // extraction failures also invalidate an earlier consolidated summary.
        let encoder = JSONEncoder()
        let fingerprintData = try encoder.encode(all.map {
            [$0.id, $0.assetID ?? "", $0.source, $0.timestamp, $0.status, $0.text, $0.issue ?? ""]
        } + [[patient.patientID, corrections, includeDrafts ? "drafts" : "consolidated"], entries.map(\.id)]
          + patient.rawAssets.map { ["asset-binding", $0.assetID, $0.encounterID ?? ""] }
          + patient.encounters.map { ["encounter-provenance", $0.metadata.encounterID] + $0.draft.metadata.sourceIDs })
        let evidenceData = try encoder.encode(all.filter { !$0.isComplementary }.map {
            [$0.id, $0.assetID ?? "", $0.source, $0.timestamp, $0.status, $0.text, $0.issue ?? ""]
        } + [[patient.patientID, includeDrafts ? "drafts" : "consolidated"], entries.map(\.id)]
          + patient.rawAssets.map { ["asset-binding", $0.assetID, $0.encounterID ?? ""] }
          + patient.encounters.map { ["encounter-provenance", $0.metadata.encounterID] + $0.draft.metadata.sourceIDs })
        return PatientAIContext(patient: patient, writingAllowed: writingAllowed, entries: entries,
            excludedCount: all.count - entries.count - all.filter(\.isComplementary).count,
            fingerprint: digest(fingerprintData), input: input, corrections: corrections,
            evidenceFingerprint: digest(evidenceData))
    }

    /// The professional's verified notes still in force prevail over the AI. They go into the
    /// corrections block, never into the [Fn] evidence, so a withdrawal cannot become evidence.
    static func complementaryCorrections(patient: PatientSummary, legacy: String) -> String {
        let notes = ComplementaryNotes.active(patient.complementaryNotes).map { note in
            let metadata = note.metadata
            var heading = "[\(metadata.complementaryID)] \(metadata.kind.label) · \(metadata.createdAt.prefix(10))"
            if let refersTo = metadata.refersTo {
                heading += " · refere-se a \(ComplementaryNotes.referenceTitle(refersTo, in: patient))"
            }
            return heading + ": " + note.body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !notes.isEmpty else { return legacy }
        let remaining = legacy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [legacy]
        return (notes + remaining).joined(separator: "\n\n")
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum PatientAIIssue: LocalizedError {
    case patientUnavailable, tooLong, changed, noSources
    var errorDescription: String? {
        switch self {
        case .patientUnavailable: "O paciente não está disponível. Reabra o prontuário."
        case .tooLong: "O conjunto de textos excede o limite desta geração. Nenhuma fonte foi cortada ou enviada."
        case .changed: "As fontes ou correções mudaram durante a geração. O resultado anterior foi mantido; atualize para tentar novamente."
        case .noSources: "Ainda não há fontes com texto disponível para esta geração."
        }
    }
}
