// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// One Ministry of Health list copied by `scripts/fetch-terminologias-br.py` into
/// `Resources/terminologias-br` (columns: code, display, retired, other names, extras). Read from the
/// bundle only; the app never fetches terminology at runtime. Retired concepts are left out.
struct BRTerminology: Sendable {
    struct Concept: Sendable, Equatable {
        let code: String
        let display: String
        let otherNames: [String]
    }

    static let canonicalBase = "https://terminologia.saude.gov.br/fhir/CodeSystem/"
    /// Date the lists were copied from the server, which publishes only its HEAD version.
    static let retrieved = "2026-12-06"

    let concepts: [Concept]

    init(tsv: String) throws {
        var lines = tsv.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.first == "code\tdisplay\tretired\tother_names\textras" else { throw ConsultationFieldsError.invalidCatalog }
        lines.removeFirst()
        var concepts: [Concept] = []
        var seen = Set<Substring>()
        for line in lines {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count == 5, !columns[0].isEmpty, !columns[1].isEmpty, ["0", "1"].contains(columns[2]),
                  seen.insert(columns[0]).inserted else { throw ConsultationFieldsError.invalidCatalog }
            guard columns[2] == "0" else { continue }
            concepts.append(Concept(code: String(columns[0]), display: String(columns[1]),
                                    otherNames: columns[3].isEmpty ? [] : columns[3].components(separatedBy: " | ")))
        }
        guard !concepts.isEmpty else { throw ConsultationFieldsError.invalidCatalog }
        self.concepts = concepts
    }

    static func bundled(_ name: String) throws -> BRTerminology {
        guard let url = Bundle.main.url(forResource: name, withExtension: "tsv")
            ?? Bundle.main.url(forResource: name, withExtension: "tsv", subdirectory: "terminologias-br")
            ?? Bundle.main.url(forResource: name, withExtension: "tsv", subdirectory: "Resources/terminologias-br") else {
            throw ConsultationFieldsError.invalidCatalog
        }
        return try BRTerminology(tsv: String(contentsOf: url, encoding: .utf8))
    }
}
