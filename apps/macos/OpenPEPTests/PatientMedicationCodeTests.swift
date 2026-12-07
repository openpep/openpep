// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// A medication gets an OBM code only when name (and strength) fit exactly one entry; never on screen.
struct PatientMedicationCodeTests {
    private func draft(_ label: String, dosage: String = "", kind: PatientWikiFactKind = .medication) -> PatientWikiFactDraft {
        PatientWikiFactDraft(kind: kind, label: label, text: "Texto", source: "enc", quote: "Texto", dosage: dosage)
    }

    private func fact(_ draft: PatientWikiFactDraft, classification: PatientIPSCoding? = nil) -> PatientWikiFact {
        PatientWikiFact(patientID: "pt_0198f700-0000-7000-8000-000000000091", draft: draft,
            source: PatientWikiSource(id: "enc_0198f5d1-0000-7000-8000-000000000001", path: "content/notes/final/x.md",
                                      sha256: String(repeating: "a", count: 64)),
            classification: classification)
    }

    @Test("name and strength of exactly one product give the product; a name alone gives the substance")
    func automatic() throws {
        let product = try #require(PatientMedicationCode.automatic(for: draft("Losartana", dosage: "50 mg")))
        #expect(product.system == PatientMedicationCode.product && product.code == "@brasil19326544354")
        #expect(product.display == "Losartana 50 mg comprimido" && product.mapping == "exact/product")
        // The strength may come in the name, without a space before the unit.
        #expect(PatientMedicationCode.automatic(for: draft("Losartana 50mg"))?.code == "@brasil19326544354")
        let substance = try #require(PatientMedicationCode.automatic(for: draft("Losartana")))
        #expect(substance.system == PatientMedicationCode.substance && substance.code == "@brasil15636533949")
        #expect(substance.mapping == "exact/substance")
        // Several forms of the same strength: no product is picked, the substance is.
        #expect(PatientMedicationCode.automatic(for: draft("Paracetamol", dosage: "500 mg"))?.code == "@brasil12986965488")
        #expect(PatientMedicationCode.automatic(for: draft("Paracetamol 500 mg comprimido"))?.code == "@brasil11419514399")
        // Never a combination with another ingredient, never a vague name, never another kind.
        #expect(PatientMedicationCode.automatic(for: draft("Losartana", dosage: "50 mg"))?.display.contains("+") == false)
        #expect(PatientMedicationCode.automatic(for: draft("Medicação para colesterol")) == nil)
        #expect(PatientMedicationCode.automatic(for: draft("Losartana", kind: .problem)) == nil)
        // A substance name the list repeats under two codes is left without one.
        #expect(PatientMedicationCode.automatic(for: draft("Varfarina")) == nil)
        #expect(PatientNationalCode.automatic(for: draft("Losartana"))?.code == "@brasil15636533949")
    }

    @Test("the automatic code stays out of the item identity and must be exactly as listed")
    func identityAndValidation() throws {
        let base = draft("Losartana", dosage: "50 mg")
        let coding = try #require(PatientMedicationCode.automatic(for: base))
        #expect(fact(base).id == fact(base, classification: coding).id)
        var stored = base; stored.source = "enc_0198f5d1-0000-7000-8000-000000000001"
        #expect((try? fact(stored, classification: coding).validate()) != nil)
        let renamed = PatientIPSCoding(system: coding.system, version: coding.version, code: coding.code,
                                       display: "Outro nome", mapping: coding.mapping)
        #expect((try? fact(stored, classification: renamed).validate()) == nil)
        var problem = draft("Losartana", kind: .problem); problem.source = stored.source
        #expect((try? fact(problem, classification: coding).validate()) == nil)
    }
}
