// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

/// National code of a medication, from the OBM lists of the Ministry of Health bundled with the app.
/// Never guessed: the product (VMP) when name and strength fit exactly one product with nothing else in
/// it, otherwise the substance (VTM) when the name is exactly one. Kept off the screen and out of the
/// item's identity; it goes only to the exported IPS.
enum PatientMedicationCode {
    static let product = BRTerminology.canonicalBase + "BRObmVMP"
    static let substance = BRTerminology.canonicalBase + "BRObmVTM"
    static let productCatalog = "BRObmVMP " + BRTerminology.retrieved
    static let substanceCatalog = "BRObmVtm " + BRTerminology.retrieved

    private struct Index: Sendable {
        let products: [String: BRTerminology.Concept]
        let productNames: [(name: String, code: String)]
        let substances: [String: BRTerminology.Concept]
        let substanceNames: [String: Set<String>]
    }

    private static let index: Index? = {
        guard let products = try? BRTerminology.bundled("BRObmVMP"),
              let substances = try? BRTerminology.bundled("BRObmVtm") else { return nil }
        var substanceNames: [String: Set<String>] = [:]
        for concept in substances.concepts {
            for name in [concept.display] + concept.otherNames { substanceNames[key(name), default: []].insert(concept.code) }
        }
        return Index(products: Dictionary(products.concepts.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first }),
                     productNames: products.concepts.map { (key($0.display), $0.code) },
                     substances: Dictionary(substances.concepts.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first }),
                     substanceNames: substanceNames)
    }()

    /// Accents and case folded, and a number kept apart from its unit ("50mg" reads as "50 mg").
    static func key(_ text: String) -> String {
        let spaced = text.replacingOccurrences(of: #"(\d)([^\d\s.,/])"#, with: "$1 $2", options: .regularExpression)
        return PatientSearch.normalize(spaced)
    }

    static func automatic(for draft: PatientWikiFactDraft) -> PatientIPSCoding? {
        guard draft.kind == .medication, let index else { return nil }
        let label = key(draft.label)
        let named = draft.dosage.isEmpty ? label : key(draft.label + " " + draft.dosage)
        if named.contains(where: \.isNumber) {
            if let exact = index.productNames.first(where: { $0.name == named }) {
                return coding(system: product, code: exact.code, mapping: "exact/product")
            }
            // The rest of a matching name may only be the form ("comprimido"): no other strength or ingredient.
            let candidates = index.productNames.filter { entry in
                guard entry.name.hasPrefix(named + " ") else { return false }
                let rest = entry.name.dropFirst(named.count)
                return !rest.contains("+") && !rest.contains(where: \.isNumber)
            }
            if candidates.count == 1 { return coding(system: product, code: candidates[0].code, mapping: "exact/product") }
        }
        return substance(named: draft.label)
    }

    /// The single substance (VTM) with exactly this name, if any.
    static func substance(named name: String) -> PatientIPSCoding? {
        guard let codes = index?.substanceNames[key(name)], codes.count == 1, let code = codes.first else { return nil }
        return coding(system: substance, code: code, mapping: "exact/substance")
    }

    static func coding(system: String, code: String, mapping: String) -> PatientIPSCoding? {
        guard let index else { return nil }
        switch system {
        case product:
            return index.products[code].map { PatientIPSCoding(system: product, version: productCatalog, code: $0.code, display: $0.display, mapping: mapping) }
        case substance:
            return index.substances[code].map { PatientIPSCoding(system: substance, version: substanceCatalog, code: $0.code, display: $0.display, mapping: mapping) }
        default:
            return nil
        }
    }

    static func accepts(_ coding: PatientIPSCoding) -> Bool {
        let mapping = coding.system == product ? "exact/product" : "exact/substance"
        return coding.mapping == mapping && self.coding(system: coding.system, code: coding.code, mapping: mapping) == coding
    }
}

/// The national code an item carries without anyone choosing it: CID-10 (or else CIAP-2) for problems,
/// OBM for medications, CBARA or OBM substance for allergies.
enum PatientNationalCode {
    static func automatic(for draft: PatientWikiFactDraft) -> PatientIPSCoding? {
        switch draft.kind {
        case .problem: PatientCID10.automatic(for: draft) ?? PatientCIAP2.automatic(for: draft)
        case .medication: PatientMedicationCode.automatic(for: draft)
        case .allergy: PatientAllergyCode.automatic(for: draft)
        default: nil
        }
    }

    static func accepts(_ coding: PatientIPSCoding, kind: PatientWikiFactKind) -> Bool {
        switch kind {
        case .problem: PatientCID10.accepts(coding) || PatientCIAP2.accepts(coding)
        case .medication: PatientMedicationCode.accepts(coding)
        case .allergy: PatientAllergyCode.accepts(coding)
        default: false
        }
    }
}
