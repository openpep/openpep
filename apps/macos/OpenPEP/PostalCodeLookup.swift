// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

extension PostalCodeLookup {
    static func mayAutofill(current: YAMLValue?, original: YAMLValue?, lastAutomatic: String?) -> Bool {
        guard current == original else { return false }
        guard let current else { return true }
        guard case let .string(value) = current else { return false }
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || value == lastAutomatic
    }
}
