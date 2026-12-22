// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

/// The IPS as the doctor reads it on the patient page: one box per IPS section and one short line
/// per subject. Lines group items the way the export does (`PatientWikiExport.ipsEntryKey` and
/// `ipsSectionKey`), so a line on screen is an entry in the file. Codes never appear here.
struct PatientIPSBoard: Equatable {
    struct Line: Identifiable, Equatable {
        let id: String
        let label: String
        /// One short line: dose, frequency and route; a value; a date. Empty for problems and allergies.
        let detail: String
        /// A word that keeps the line from reading as a plain statement: suspeita, descartado, indicação, suspenso.
        let qualifier: String?
        /// The item that supplies the values shown: the most recent dated one, as in the export.
        let primary: PatientWikiFact
        /// Every item behind the line; deciding on the line decides on all of them.
        let members: [PatientWikiFact]
        /// Goes into the next export: at least one item is neither unchecked nor retired.
        let included: Bool
        let sourceChanged: Bool
        let hasConflict: Bool
        /// What the line shows is not in the last export: a new or changed AI suggestion to check.
        /// False before the first export, when everything would be new.
        var isNew = false
        /// A real allergy: neither a denial ("nega alergias", "nega alergia a dipirona") nor a refuted one.
        /// Only these turn the allergy box red.
        var isAllergy: Bool { PatientIPSBoard.isAllergy(primary) }
    }

    struct Box: Identifiable, Equatable {
        let id: String
        let title: String
        let symbol: String
        let lines: [Line]
    }

    /// Every IPS section, in document order; empty boxes included.
    let boxes: [Box]

    func box(_ key: String) -> Box { boxes.first { $0.id == key }! }

    static let main = ["allergies", "problems", "medications"]
    /// Sections shown folded under "Também".
    static let others = ["past", "vitals", "results", "procedures", "immunizations", "social"]

    private static let sections: [(key: String, title: String, symbol: String)] = [
        ("problems", "Problemas", "heart.text.square"), ("allergies", "Alergias", "allergens"),
        ("medications", "Medicamentos", "pills"), ("past", "Problemas anteriores", "clock.arrow.circlepath"),
        ("vitals", "Sinais vitais", "waveform.path.ecg"), ("results", "Exames", "testtube.2"),
        ("procedures", "Procedimentos", "cross.case"), ("immunizations", "Vacinas", "syringe"),
        ("social", "Estilo de vida", "figure.walk"),
    ]

    /// The editor section for adding an item to a box.
    static func editorSection(_ key: String) -> PatientIPSSection {
        switch key {
        case "problems", "past": .problems
        case "allergies": .allergies
        case "medications": .medications
        case "procedures": .procedures
        case "immunizations": .immunizations
        case "social": .socialHistory
        default: .results
        }
    }

    /// `facts` are the items the IPS shows now (retired ones are listed apart by the caller). `exported`
    /// holds the item keys of the last export, nil when there is none.
    static func make(facts: [PatientWikiFact], reviews: PatientWikiReviews?, context: PatientWikiContext,
                     exported: Set<String>? = nil) -> PatientIPSBoard {
        var groups: [(key: String, facts: [PatientWikiFact])] = []
        for fact in facts {
            let section = PatientWikiExport.ipsSectionKey(fact.draft)
            // Results and vital signs show only the latest value of each subject, as the card does.
            let key = ["results", "vitals"].contains(section)
                ? section + "|" + fact.draft.kind.rawValue + "|" + PatientSearch.normalize(fact.draft.label)
                : PatientWikiExport.ipsEntryKey(fact)
            if let index = groups.firstIndex(where: { $0.key == key }) { groups[index].facts.append(fact) }
            else { groups.append((key, [fact])) }
        }
        let lines = groups.map { group -> (section: String, line: Line) in
            let chosen = group.facts.indices.max { (group.facts[$0].draft.date, $0) < (group.facts[$1].draft.date, $1) }!
            let primary = group.facts[chosen]
            let included = group.facts.contains { fact in
                let decision = reviews?.decision(for: fact)
                return fact.matches(context.entries) && decision != .pending && decision != .rejected
            }
            // Like the export, the line goes where its most recent item belongs.
            return (PatientWikiExport.ipsSectionKey(primary.draft), Line(id: group.key, label: primary.draft.label, detail: detail(primary),
                qualifier: qualifier(primary), primary: primary, members: group.facts, included: included,
                sourceChanged: !primary.matches(context.entries),
                hasConflict: !PatientWikiFact.conflictingIDs(in: group.facts).isEmpty,
                isNew: included && exported.map { !$0.contains(primary.id) } == true))
        }
        return PatientIPSBoard(boxes: sections.map { section in
            Box(id: section.key, title: section.title, symbol: section.symbol,
                lines: lines.filter { $0.section == section.key }.map(\.line).sorted {
                    $0.label.localizedStandardCompare($1.label) == .orderedAscending
                        || ($0.label == $1.label && $0.id < $1.id)
                })
        })
    }

    static func detail(_ fact: PatientWikiFact) -> String {
        let draft = fact.draft
        let date = draft.date.isEmpty ? "" : PatientWikiFact.ipsDate(draft.date)
        switch draft.kind {
        case .medication:
            return [draft.dosage, draft.ips?.frequency ?? "", draft.ips?.route ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        case .measurement:
            return [(draft.value + " " + draft.unit).trimmingCharacters(in: .whitespaces), date]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        case .socialHistory:
            return draft.text.trimmingCharacters(in: CharacterSet(charactersIn: ". \n"))
        case .procedure, .result, .screening, .immunization:
            return date
        case .problem, .allergy:
            return ""
        }
    }

    static func isAllergy(_ fact: PatientWikiFact) -> Bool {
        fact.draft.kind == .allergy && fact.draft.certainty != "refuted" && !statesAbsence(fact)
    }

    /// The general "no known allergy" concept, or a label that plainly says so.
    static func statesAbsence(_ fact: PatientWikiFact) -> Bool {
        guard fact.draft.kind == .allergy else { return false }
        if fact.terminology?.code == "716186003" { return true }
        let label = PatientSearch.normalize(fact.draft.label)
        return ["nega alergia", "nenhuma alergia", "sem alergia", "nao ha alergia", "alergias negadas", "nega alergias"]
            .contains { label.hasPrefix($0) }
    }

    static func qualifier(_ fact: PatientWikiFact) -> String? {
        let draft = fact.draft
        if draft.certainty == "refuted" { return "descartado" }
        if draft.certainty == "suspected" { return "suspeita" }
        if fact.isPlanned { return "indicação" }
        if draft.kind == .medication && draft.clinicalStatus == "resolved" { return "suspenso" }
        return nil
    }
}
