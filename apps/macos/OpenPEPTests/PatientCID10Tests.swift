// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP
@testable import OpenPEPDocumentos

/// CID-10 is attached only when certain, from the bundled catalog, and never changes which item a review refers to.
struct PatientCID10Tests {
    private func draft(_ label: String, kind: PatientWikiFactKind = .problem, quote: String = "Texto",
                       text: String = "Texto") -> PatientWikiFactDraft {
        PatientWikiFactDraft(kind: kind, label: label, text: text, source: "enc", quote: quote)
    }

    private func fact(_ draft: PatientWikiFactDraft, classification: PatientIPSCoding? = nil) -> PatientWikiFact {
        PatientWikiFact(patientID: "pt_0198f700-0000-7000-8000-000000000091", draft: draft,
            source: PatientWikiSource(id: "enc", path: "content/notes/final/x.md", sha256: String(repeating: "a", count: 64)),
            classification: classification)
    }

    @Test("a label equal to a CID-10 title, accents aside, or a code cited for the same problem")
    func automatic() throws {
        let title = try #require(PatientCID10.automatic(for: draft("Cefaleia")))
        #expect(title.code == "R51" && title.mapping == "exact/title" && title.system == PatientCID10.system)
        let cited = try #require(PatientCID10.automatic(for: draft("Hipertensão arterial",
            quote: "Hipertensão arterial (I10) em acompanhamento.")))
        #expect(cited.code == "I10" && cited.display == "Hipertensão essencial (primária)" && cited.mapping == "exact/cited")
        // A code about something else, nearby, is not taken; nor is a lower-case look-alike.
        #expect(PatientCID10.automatic(for: draft("Cefaleia tensional"))?.code == "G44.2")
        #expect(PatientCID10.automatic(for: draft("Dor lombar crônica", quote: "Também hipertensão (I10).")) == nil)
        #expect(PatientCID10.automatic(for: draft("Hipertensão arterial", quote: "hipertensão i10")) == nil)
        // Only problems carry a CID-10; nothing certain means nothing.
        #expect(PatientCID10.automatic(for: draft("Cefaleia", kind: .allergy)) == nil)
        #expect(PatientCID10.automatic(for: draft("Hipertensão arterial")) == nil)
    }

    @Test("search finds by code without the dot and by words of the title")
    func search() {
        #expect(PatientCID10.search("E119").first?.code == "E11.9")
        #expect(PatientCID10.search("hipertensao essencial").map(\.code) == ["I10", "O10.0"])
        #expect(PatientCID10.search("  ").isEmpty)
    }

    @Test("an automatic CID-10 keeps the item identity; the professional's choice is an edit")
    func identity() throws {
        let base = draft("Hipertensão arterial", quote: "Hipertensão arterial (I10) em acompanhamento.")
        let plain = fact(base)
        let automatic = fact(base, classification: PatientCID10.automatic(for: base))
        #expect(automatic.classification != nil && automatic.id == plain.id)
        let chosen = fact(base, classification: PatientCID10.coding(code: "I15", mapping: PatientCID10.professional))
        #expect(chosen.id != plain.id)
        // Nil is left out of the encoding, so items stored before CID-10 decode and hash the same.
        let encoded = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!encoded.contains("classification"))
    }

    @Test("a stored CID-10 must be a problem's and exactly as the catalog lists it")
    func validation() throws {
        let base = draft("Hipertensão arterial")
        let source = PatientWikiSource(id: "enc_0198f5d1-0000-7000-8000-000000000001",
                                       path: "content/notes/final/x.md", sha256: String(repeating: "a", count: 64))
        func checked(_ draft: PatientWikiFactDraft, _ coding: PatientIPSCoding?) -> Bool {
            var draft = draft; draft.source = source.id
            let fact = PatientWikiFact(patientID: "pt_0198f700-0000-7000-8000-000000000091", draft: draft,
                                       source: source, classification: coding)
            return (try? fact.validate()) != nil
        }
        let valid = try #require(PatientCID10.coding(code: "I10", mapping: PatientCID10.professional))
        #expect(checked(base, valid))
        #expect(!checked(base, PatientIPSCoding(system: valid.system, version: valid.version, code: "I10",
                                                display: "Outro nome", mapping: valid.mapping)))
        #expect(!checked(base, PatientIPSCoding(system: valid.system, version: valid.version, code: "I10",
                                                display: valid.display, mapping: "decision/openAI/x")))
        #expect(!checked(draft("Amendoim", kind: .allergy), valid))
        // Chosen against the DATASUS catalog before the Ministry list: kept while the code exists.
        #expect(checked(base, PatientIPSCoding(system: valid.system, version: PatientCID10.legacyCatalog, code: "I10",
                                               display: "Hipertensão essencial (primária)", mapping: PatientCID10.professional)))
        #expect(!checked(base, PatientIPSCoding(system: valid.system, version: PatientCID10.legacyCatalog, code: "Z99.99",
                                                display: "Inexistente", mapping: PatientCID10.professional)))
        #expect(!checked(base, PatientIPSCoding(system: valid.system, version: "outro", code: "I10",
                                                display: valid.display, mapping: valid.mapping)))
    }

    @Test("CIAP-2 only when there is no CID-10, only by a single exact title, never by a cited code")
    func ciap2() throws {
        let elevated = try #require(PatientNationalCode.automatic(for: draft("Pressão arterial elevada")))
        #expect(elevated.system == PatientCIAP2.system && elevated.code == "K85" && elevated.mapping == "exact/title")
        #expect(PatientCID10.automatic(for: draft("Pressão arterial elevada")) == nil)
        // A CID-10 wins; a cited "K86" is CID-10 (pancreas), never read as CIAP-2 hypertension.
        #expect(PatientNationalCode.automatic(for: draft("Cefaleia"))?.system == PatientCID10.system)
        #expect(PatientNationalCode.automatic(for: draft("Hipertensão", quote: "Hipertensão (K86).")) == nil)
        // A title the list repeats under several codes gives none; nor does another kind.
        #expect(PatientCIAP2.automatic(for: draft("Limitação funcional/incapacidade")) == nil)
        #expect(PatientNationalCode.automatic(for: draft("Pressão arterial elevada", kind: .allergy)) == nil)

        let source = PatientWikiSource(id: "enc_0198f5d1-0000-7000-8000-000000000001",
                                       path: "content/notes/final/x.md", sha256: String(repeating: "a", count: 64))
        func checked(_ kind: PatientWikiFactKind, _ coding: PatientIPSCoding) -> Bool {
            var stored = draft("Pressão arterial elevada", kind: kind); stored.source = source.id
            return (try? PatientWikiFact(patientID: "pt_0198f700-0000-7000-8000-000000000091", draft: stored,
                                         source: source, classification: coding).validate()) != nil
        }
        #expect(checked(.problem, elevated))
        #expect(!checked(.medication, elevated))
        #expect(!checked(.problem, PatientIPSCoding(system: elevated.system, version: elevated.version, code: "K85",
                                                    display: "Outro", mapping: elevated.mapping)))
        #expect(fact(draft("Pressão arterial elevada")).id == fact(draft("Pressão arterial elevada"), classification: elevated).id)
    }

    @Test("the Ministry list adds codes after 2008 and keeps titles whole")
    func ministryCatalog() throws {
        let catalog = try BundledDiagnosisCatalog.result.get()
        #expect(PatientCID10.coding(code: "U07.1", mapping: "exact/title")?.display == "COVID-19, vírus identificado")
        // Cut at 128 characters by the server, completed from the DATASUS title.
        let d47 = try #require(catalog.entries.first { $0.code == "D47.7" })
        #expect(d47.title.hasSuffix("tecidos relacionados"))
        #expect(catalog.entries.allSatisfy { !$0.title.isEmpty })
    }
}
