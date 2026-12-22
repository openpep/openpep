// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import OpenPEPDocumentos

extension BRTerminology {
    /// The lists of `Resources/terminologias-br` in this app; the CID-10 one ships with OpenPEPDocumentos.
    static func bundled(_ name: String) throws -> BRTerminology {
        guard let url = Bundle.main.url(forResource: name, withExtension: "tsv")
            ?? Bundle.main.url(forResource: name, withExtension: "tsv", subdirectory: "terminologias-br")
            ?? Bundle.main.url(forResource: name, withExtension: "tsv", subdirectory: "Resources/terminologias-br") else {
            throw ConsultationFieldsError.invalidCatalog
        }
        return try BRTerminology(tsv: String(contentsOf: url, encoding: .utf8))
    }
}
