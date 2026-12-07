// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// An allergy gets a CBARA agent or an OBM substance only when the agent's name fits exactly one entry.
struct PatientAllergyCodeTests {
    private func draft(_ label: String, kind: PatientWikiFactKind = .allergy) -> PatientWikiFactDraft {
        PatientWikiFactDraft(kind: kind, label: label, text: "Texto", source: "enc", quote: "Texto")
    }

    private func fact(_ draft: PatientWikiFactDraft, classification: PatientIPSCoding? = nil) -> PatientWikiFact {
        PatientWikiFact(patientID: "pt_0198f700-0000-7000-8000-000000000091", draft: draft,
            source: PatientWikiSource(id: "enc_0198f5d1-0000-7000-8000-000000000001", path: "content/notes/final/x.md",
                                      sha256: String(repeating: "a", count: 64)),
            classification: classification)
    }

    @Test("a food or environmental agent by name or synonym; a medicine by its substance; nothing else")
    func automatic() throws {
        let food = try #require(PatientAllergyCode.automatic(for: draft("Alergia a amendoim")))
        #expect(food.system == PatientAllergyCode.agent && food.code == "amendoim")
        #expect(food.display == "Amendoim" && food.mapping == "exact/agent")
        #expect(PatientAllergyCode.automatic(for: draft("Amendoim"))?.code == "amendoim")
        // A listed synonym leads to the same agent, under its own name.
        #expect(PatientAllergyCode.automatic(for: draft("Vôngole"))?.display == "Lambreta")
        #expect(PatientAllergyCode.automatic(for: draft("Hipersensibilidade ao látex"))?.code == "latex")
        let drug = try #require(PatientAllergyCode.automatic(for: draft("Alergia a dipirona")))
        #expect(drug.system == PatientMedicationCode.substance && drug.code == "@brasil15440778791")
        #expect(drug.mapping == "exact/substance")
        #expect(PatientNationalCode.automatic(for: draft("Alergia a dipirona"))?.code == "@brasil15440778791")
        // A name the lists repeat, a class of drugs, a denial or another kind: no code.
        #expect(PatientAllergyCode.automatic(for: draft("Veneno de vespa"))?.code == "veneno-vespa")
        #expect(PatientAllergyCode.automatic(for: draft("Alergia a cola")) == nil)
        #expect(PatientAllergyCode.automatic(for: draft("Ácido Acetilsalicílico")) == nil)
        #expect(PatientAllergyCode.automatic(for: draft("Alergia a anti-inflamatórios")) == nil)
        #expect(PatientAllergyCode.automatic(for: draft("Nega alergias")) == nil)
        #expect(PatientAllergyCode.automatic(for: draft("Amendoim", kind: .problem)) == nil)
    }

    @Test("the automatic code stays out of the item identity and must be exactly as listed")
    func identityAndValidation() throws {
        var base = draft("Alergia a amendoim"); base.source = "enc_0198f5d1-0000-7000-8000-000000000001"
        let coding = try #require(PatientAllergyCode.automatic(for: base))
        #expect(fact(base).id == fact(base, classification: coding).id)
        #expect((try? fact(base, classification: coding).validate()) != nil)
        let renamed = PatientIPSCoding(system: coding.system, version: coding.version, code: coding.code,
                                       display: "Castanha", mapping: coding.mapping)
        #expect((try? fact(base, classification: renamed).validate()) == nil)
        var drug = draft("Dipirona"); drug.source = base.source
        let substance = try #require(PatientAllergyCode.automatic(for: drug))
        #expect((try? fact(drug, classification: substance).validate()) != nil)
        var problem = draft("Amendoim", kind: .problem); problem.source = base.source
        #expect((try? fact(problem, classification: coding).validate()) == nil)
    }
}
