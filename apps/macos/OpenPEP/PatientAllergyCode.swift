// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

/// National code of what a patient is allergic to, from the Ministry of Health lists bundled with the app.
/// Never guessed: a food or environmental agent (CBARA) whose name, or a listed synonym, is exactly the
/// label; otherwise a medicine substance (OBM VTM) with exactly that name. A product (BRMedicamento) is
/// never picked for a substance allergy, and vaccine abbreviations (BRImunobiologico) are not read.
/// "Alergia a …" in front of the agent is ignored. Kept off the screen and out of the item's identity.
enum PatientAllergyCode {
    static let agent = BRTerminology.canonicalBase + "BRAlergenosCBARA"
    static let agentCatalog = "BRAlergenosCBARA " + BRTerminology.retrieved

    private struct Index: Sendable {
        let byCode: [String: BRTerminology.Concept]
        let byName: [String: Set<String>]
    }

    private static let index: Index? = (try? BRTerminology.bundled("BRAlergenosCBARA")).map { list in
        var byName: [String: Set<String>] = [:]
        for concept in list.concepts {
            for name in [concept.display] + concept.otherNames { byName[PatientSearch.normalize(name), default: []].insert(concept.code) }
        }
        return Index(byCode: Dictionary(list.concepts.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first }), byName: byName)
    }

    /// The agent named by the label, without "alergia a", "hipersensibilidade ao" and the like in front.
    static func agentName(_ label: String) -> String {
        PatientSearch.normalize(label).replacingOccurrences(
            of: #"^(alergia|alergico|alergica|hipersensibilidade|intolerancia)( (a|ao|aos|as))? "#,
            with: "", options: .regularExpression)
    }

    static func automatic(for draft: PatientWikiFactDraft) -> PatientIPSCoding? {
        guard draft.kind == .allergy else { return nil }
        let name = agentName(draft.label)
        if let codes = index?.byName[name], codes.count == 1, let code = codes.first, let concept = index?.byCode[code] {
            return PatientIPSCoding(system: agent, version: agentCatalog, code: concept.code, display: concept.display, mapping: "exact/agent")
        }
        return PatientMedicationCode.substance(named: name)
    }

    static func accepts(_ coding: PatientIPSCoding) -> Bool {
        if coding.system == PatientMedicationCode.substance { return PatientMedicationCode.accepts(coding) }
        guard coding.system == agent, coding.version == agentCatalog, coding.mapping == "exact/agent",
              let concept = index?.byCode[coding.code] else { return false }
        return concept.display == coding.display
    }
}
