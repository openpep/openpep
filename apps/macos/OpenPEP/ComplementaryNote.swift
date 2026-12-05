// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The professional's way to correct the AI wiki and IPS. The note is a patient-level
/// clinical record: written once, never edited, and cancelled only by a later note.
enum ComplementaryNoteKind: String, CaseIterable, Identifiable, Sendable {
    case correcao, rejeicao, informacao

    var id: String { rawValue }

    var label: String {
        switch self {
        case .correcao: "Correção"
        case .rejeicao: "Rejeição"
        case .informacao: "Informação"
        }
    }
}

struct ComplementaryNoteMetadata: Equatable, Sendable {
    let complementaryID: String
    let patientID: String
    let authorID: String
    let createdAt: String
    let kind: ComplementaryNoteKind
    let refersTo: String?
    let supersedes: String?
}

struct ComplementaryNoteSummary: Equatable, Sendable {
    let metadata: ComplementaryNoteMetadata
    let url: URL
    let body: String
    let persistedData: Data
    let sha256: String
}

enum ComplementaryNoteStatus: Equatable, Sendable {
    case verified(ComplementaryNoteSummary)
    /// A recorded note that no longer matches its audit event, or a file with no event.
    case altered(id: String, path: String, message: String)

    var id: String {
        switch self {
        case let .verified(note): note.metadata.complementaryID
        case let .altered(id, _, _): id
        }
    }

    var verified: ComplementaryNoteSummary? {
        if case let .verified(note) = self { return note }
        return nil
    }
}

struct ComplementaryNoteIdentity: Equatable, Sendable {
    let complementaryID: String
    let eventID: String
    /// Synthetic local actor, minted per record like the author of a new encounter.
    let authorID: String

    static func generate(at date: Date = Date()) throws -> ComplementaryNoteIdentity {
        ComplementaryNoteIdentity(
            complementaryID: "cpl_\(try UUIDv7.generate(at: date))",
            eventID: "evt_\(try UUIDv7.generate(at: date.addingTimeInterval(0.001)))",
            authorID: "usr_\(try UUIDv7.generate(at: date))"
        )
    }
}

enum ComplementaryNotes {
    static let directory = "content/notes/complementary"

    /// Only a verified note can cancel another one, so a tampered file never hides a valid note.
    static func supersededBy(_ statuses: [ComplementaryNoteStatus]) -> [String: String] {
        var result: [String: String] = [:]
        for note in statuses.compactMap(\.verified) {
            if let target = note.metadata.supersedes { result[target] = note.metadata.complementaryID }
        }
        return result
    }

    /// Verified notes still in force, oldest first: the ones generation must follow.
    static func active(_ statuses: [ComplementaryNoteStatus]) -> [ComplementaryNoteSummary] {
        let superseded = supersededBy(statuses)
        return statuses.compactMap(\.verified)
            .filter { superseded[$0.metadata.complementaryID] == nil }
            .sorted { ($0.metadata.createdAt, $0.metadata.complementaryID) < ($1.metadata.createdAt, $1.metadata.complementaryID) }
    }

    /// A readable name for a durable source id, falling back to the id itself.
    static func referenceTitle(_ id: String, in patient: PatientSummary) -> String {
        for encounter in patient.encounters + patient.trashedEncounters {
            let date = encounter.metadata.startedAt.prefix(10)
            if encounter.metadata.encounterID == id || encounter.draft.metadata.noteID == id {
                return "consulta de \(date)"
            }
            if case let .verified(finalization) = encounter.finalizationStatus,
               let addendum = finalization.addenda.first(where: { $0.metadata.addendumID == id }) {
                return "adendo de \(addendum.metadata.createdAt.prefix(10)) à consulta de \(date)"
            }
        }
        if let asset = (patient.rawAssets + patient.trashedRawAssets).first(where: { $0.assetID == id }) {
            return "documento \(asset.originalName)"
        }
        return id
    }
}
