// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// CID-10 of a problem, from the Ministry of Health list bundled with the app. Never guessed: a code the
/// source cites for the same problem, a label equal to a CID-10 title, or the professional's choice.
/// The only code the app may show, and only in details and documents, never on the IPS lines.
enum PatientCID10 {
    /// Canonical URL of the BRCID10 CodeSystem in the guide "Terminologias do Brasil" 1.1.0.
    static let system = BRTerminology.canonicalBase + "BRCID10"
    /// The bundled list the code was looked up in (server HEAD on the copy date), not a CodeSystem version.
    static let catalog = "BRCID10 " + BRTerminology.retrieved
    /// Codes chosen against the DATASUS V2008 catalog before the Ministry list; still valid while the
    /// code exists, since the Ministry list keeps every DATASUS code.
    static let legacyCatalog = "cid10-br-2008"
    static let professional = "professional"

    private struct Index: Sendable {
        let byCode: [String: LocalDiagnosisCatalog.Entry]
        let byTitle: [String: LocalDiagnosisCatalog.Entry]
        let entries: [LocalDiagnosisCatalog.Entry]
    }

    private static let index: Index? = (try? BundledDiagnosisCatalog.result.get()).map { catalog in
        Index(byCode: Dictionary(catalog.entries.map { (BundledDiagnosisCatalog.normalizedCode($0.code), $0) },
                                 uniquingKeysWith: { first, _ in first }),
              byTitle: Dictionary(catalog.entries.map { (PatientSearch.normalize($0.title), $0) },
                                  uniquingKeysWith: { first, _ in first }),
              entries: catalog.entries)
    }

    /// Whether a stored CID-10 is one this catalog would give, or an older one whose code still exists.
    static func accepts(_ coding: PatientIPSCoding) -> Bool {
        guard coding.system == system, [professional, "exact/title", "exact/cited"].contains(coding.mapping) else { return false }
        switch coding.version {
        case catalog: return self.coding(code: coding.code, mapping: coding.mapping) == coding
        case legacyCatalog: return self.coding(code: coding.code, mapping: coding.mapping) != nil
        default: return false
        }
    }

    static func coding(code: String, mapping: String) -> PatientIPSCoding? {
        index?.byCode[BundledDiagnosisCatalog.normalizedCode(code)].map { coding($0, mapping: mapping) }
    }

    private static func coding(_ entry: LocalDiagnosisCatalog.Entry, mapping: String) -> PatientIPSCoding {
        PatientIPSCoding(system: system, version: catalog, code: entry.code, display: entry.title, mapping: mapping)
    }

    /// The CID-10 a problem carries without anyone choosing it; nil when nothing is certain.
    static func automatic(for draft: PatientWikiFactDraft) -> PatientIPSCoding? {
        guard draft.kind == .problem, let index else { return nil }
        let label = PatientSearch.normalize(draft.label)
        if let entry = index.byTitle[label] { return coding(entry, mapping: "exact/title") }
        // A code written in the cited passage or in the item, about the same problem: it shares a word
        // with the label, so "vitamina B12" or an unrelated code nearby is not taken.
        let words = stems(label)
        guard !words.isEmpty, let regex = try? NSRegularExpression(pattern: #"\b[A-Z][0-9]{2}(?:\.[0-9])?\b"#) else { return nil }
        let text = draft.quote + "\n" + draft.text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text),
                  let entry = index.byCode[BundledDiagnosisCatalog.normalizedCode(String(text[range]))],
                  !words.isDisjoint(with: stems(PatientSearch.normalize(entry.title))) else { continue }
            return coding(entry, mapping: "exact/cited")
        }
        return nil
    }

    /// Up to `limit` entries whose code or title contains every typed word, codes first.
    static func search(_ query: String, limit: Int = 6) -> [LocalDiagnosisCatalog.Entry] {
        let words = PatientSearch.normalize(query.replacingOccurrences(of: ".", with: "")).split(separator: " ")
        guard !words.isEmpty, let index else { return [] }
        return Array(index.entries.lazy.filter { entry in words.allSatisfy { entry.searchText.contains($0) } }.prefix(limit))
    }

    private static func stems(_ normalized: String) -> Set<Substring> {
        Set(normalized.split { !$0.isLetter }.filter { $0.count >= 5 }.map { $0.prefix(5) })
    }
}
