// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI
import Testing
@testable import OpenPEPDocumentos

struct MedicationSearchTests {
    private static let catalog = try! CockpitMedicationCatalog.load()
    /// Rows written for the test in the layout of the CMED table; laboratories are fictitious.
    private static let table = """
    SUBSTÂNCIA;LABORATÓRIO;CÓDIGO GGREM;PRODUTO;APRESENTAÇÃO;TIPO DE PRODUTO (STATUS DO PRODUTO);RESTRIÇÃO HOSPITALAR;TARJA
    LOSARTANA POTÁSSICA;LAB A;1;LOSARTANA POTÁSSICA;50 MG COM REV CT BL AL PLAS X 30;Genérico;Não;Tarja Vermelha
    LOSARTANA POTÁSSICA;LAB B;2;LOSARTANA POTÁSSICA;100 MG COM REV CT BL AL PLAS X 30;Genérico;Não;Tarja Vermelha
    LOSARTANA POTÁSSICA;LAB C;3;ARADOIS;50 MG COM REV CT BL AL PLAS X 30;Similar;Não;Tarja Vermelha
    CLONAZEPAM;LAB D;4;RIVOTRIL;2 MG COM CT BL AL PLAS X 30;Novo;Não;Tarja Preta
    CLONAZEPAM;LAB A;5;CLONAZEPAM;2 MG COM CT BL AL PLAS X 30;Genérico;Não;Tarja Preta
    SEMAGLUTIDA;LAB E;6;OZEMPIC;1,34 MG/ML SOL INJ CT 1 CAR X 1,5 ML + 1 SIST APLIC;Biológico;Não;Tarja Vermelha
    SEMAGLUTIDA;LAB F;7;MARCANOVA;1,34 MG/ML SOL INJ CT 1 CAR X 1,5 ML + 1 SIST APLIC;Biológico;Não;Tarja Vermelha
    CLORETO DE SÓDIO;LAB G;8;MARESAL;30 MG/ML SOL NAS CT FR SPR X 50 ML;Específico;Não;Tarja Sem Tarja
    CLORETO DE SÓDIO;LAB G;9;NASALIMPO;9 MG/ML SOL NAS CT FR SPR X 50 ML;Específico;Não;Tarja Sem Tarja
    CLORETO DE SÓDIO;LAB G;10;CLORETO DE SÓDIO;9 MG/ML SOL INJ IV CX 20 BOLS X 500 ML (EMB HOSP);Específico;Sim;- (*)
    DIPIRONA MONOIDRATADA;LAB A;11;DIPIRONA MONOIDRATADA;500 MG COM CT BL AL PLAS X 30;Genérico;Não;Tarja Sem Tarja
    DIPIRONA SÓDICA;LAB B;12;DIPIRONA SÓDICA;500 MG/ML SOL OR CT FR PLAS GOT X 20 ML;Genérico;Não;Tarja Sem Tarja
    CLORIDRATO DE TRAMADOL;LAB A;13;TRAMAL;50 MG CAP DURA CT BL AL PLAS X 10;Novo;Não;Tarja Vermelha
    ALBENDAZOL;LAB A;14;ALBENDAZOL;40 MG/ML SUS OR CT FR PLAS X 10 ML;Genérico;Não;Tarja Vermelha
    SUBSTÂNCIA SINTÉTICA;LAB A;15;SINTÉTICA;10 MG COM CT BL AL PLAS X 10;Novo;Não;Tarja Vermelha sob restrição
    "HIDROCLOROTIAZIDA;LOSARTANA POTÁSSICA";LAB A;17;LOSARTANA POTÁSSICA + HIDROCLOROTIAZIDA;50 MG + 12,5 MG COM REV CT BL X 30;Genérico;Não;Tarja Vermelha
    "HIDROCLOROTIAZIDA;LOSARTANA POTÁSSICA";LAB B;18;LOSARTANA POTÁSSICA + HIDROCLOROTIAZIDA;(50 + 12,5) MG COM REV CT BL X 30;Genérico;Não;Tarja Vermelha
    "HIDROCLOROTIAZIDA;LOSARTANA POTÁSSICA";LAB C;19;HIDROCLOROTIAZIDA + LOSARTANA POTÁSSICA;12,50 MG + 50 MG COM REV CT BL X 30;Genérico;Não;Tarja Vermelha
    "HIDROCLOROTIAZIDA;LOSARTANA POTÁSSICA";LAB D;20;ARADOIS H;50 MG + 12,5 MG COM REV CT BL X 30;Similar;Não;Tarja Vermelha
    "CITRATO DE ORFENADRINA;CAFEÍNA ANIDRA;DIPIRONA MONOIDRATADA";LAB A;21;MARCAFLEX;35 MG + 300 MG + 50 MG COM CT BL X 30;Similar;Não;Tarja Vermelha
    "CITRATO DE ORFENADRINA;CAFEÍNA ANIDRA;DIPIRONA MONOIDRATADA";LAB B;22;CAFEÍNA + DIPIRONA + CITRATO DE ORFENADRINA;35 MG + 300 MG + 50 MG COM CT BL X 30;Genérico;Não;Tarja Vermelha
    "LANSOPRAZOL;SUBSTÂNCIA SINTÉTICA";LAB A;23;KITMARCA;30 MG CAP DURA + 500 MG COM REV CT BL X 28;Similar;Não;Tarja Vermelha
    VACINA SINTÉTICA;LAB A;16;VACINA SINTÉTICA;SUS INJ CT FA VD TRANS X 0,5 ML;Biológico;Não;Tarja Vermelha
    """
    private static let index = MedicationSearchIndex(catalog: catalog, general: try! MedicationCatalog(csv: table))

    private func typed(_ name: String) -> CockpitPrescription.Medication { .init(nome: name, posologia: "Texto de ensaio.") }
    private func type(_ medication: CockpitPrescription.Medication) -> String? { try? UnifiedPrescription.type(for: medication, catalog: Self.catalog) }
    private func first(_ query: String) throws -> MedicationSearchIndex.Hit { try #require(Self.index.search(query).hits.first, "\(query)") }
    private func prescription(_ choice: MedicationChoice) throws -> UnifiedPrescription {
        var list = try UnifiedPrescription(patient: DocumentPatient(), text: "")
        try list.choose(choice, for: list.draft.medications[0].id)
        list.draft.medications[0].posologia = "Texto de ensaio."; list.draft.medications[0].quantidade = "1"
        list.draft.prescriber = .init(nome: "Médico Sintético", crm: "000001", uf: "SP", cpf: "52998224725")
        return list
    }

    // MARK: Which receituário

    @Test func everyCuratedNameBrandAndListedSubstanceStopsAsTypedText() {
        for entry in Self.catalog.entries {
            #expect(type(typed(entry.name)) == nil, "\(entry.name)")
            for brand in entry.brands { #expect(type(typed(brand)) == nil, "\(brand)") }
        }
        for name in (ControlledSubstances.notified + ";" + ControlledSubstances.retained).replacingOccurrences(of: "\n", with: " ").components(separatedBy: ";") {
            #expect(type(typed(name + " 10 mg")) == nil, "\(name)")
        }
    }
    @Test func componentsOfACombinationStopOnTheirOwn() {
        for name in ["Lixisenatida", "Tazobactam", "Sulfametoxazol", "Polimixina B", "Cloridrato de naloxona", "Clavulanato de potássio", "fluoxetina 20 mg", "Tetraidrocanabinol"] {
            #expect(type(typed(name)) == nil, "\(name)")
        }
    }
    @Test func closeSpellingsStop() {
        for name in ["tramadou 50", "clonasepam", "amoxilina 500", "Rivotrill", "Sertralinna", "azitromisina", "metilfenidado", "morfinna"] {
            #expect(type(typed(name)) == nil, "\(name)")
        }
    }
    @Test func commonMedicationsAreSimple() {
        for name in ["Soro fisiológico nasal", "Cloreto de sódio 0,9%", "Dipirona sódica 500 mg", "Ácido fólico 5 mg", "Omeprazol 20 mg", "Losartana potássica 50 mg", "Paracetamol 750 mg",
                     "Ibuprofeno 600 mg", "Cloridrato de metformina 850 mg", "Diclofenaco sódico 50 mg", "Prednisolona", "Dexametasona creme", "Nistatina suspensão oral", "Levotiroxina sódica 50 mcg",
                     "Ácido acetilsalicílico 100 mg", "Cloridrato de hidroxizina", "Cloridrato de prometazina", "Taurina", "Loperamida", "Carisoprodol", "Vitamina D 7000 UI"] {
            #expect(type(typed(name)) == "SIMPLE", "\(name)")
        }
    }
    @Test func theStripeOnlyAddsACheck() throws {
        func item(_ substance: String, _ stripe: String?) -> CockpitPrescription.Medication {
            .init(catalog: .init(ggrem: "1", registration: nil, substance: substance, product: "Produto", presentation: "10 MG COM", laboratory: "LAB A",
                                 therapeuticClassCMED: nil, atc: nil, publication: "Ensaio", stripe: stripe), nome: "Produto", concentracao: "999 mg", forma: "comprimido")
        }
        #expect(type(item("SUBSTÂNCIA SINTÉTICA", "Tarja Vermelha")) == "SIMPLE")
        #expect(type(item("SUBSTÂNCIA SINTÉTICA", nil)) == "SIMPLE")
        #expect(type(item("SUBSTÂNCIA SINTÉTICA", "Tarja Vermelha sob restrição")) == nil)
        #expect(type(item("SUBSTÂNCIA SINTÉTICA", "Tarja Preta")) == nil)
        for stripe in ["Tarja Vermelha", "Tarja Sem Tarja", "- (*)"] { #expect(type(item("CLONAZEPAM", stripe)) == nil) }
        // Retained in any dose or form; notified only with the strength and form of the curated catalog.
        #expect(type(item("SEMAGLUTIDA", "Tarja Vermelha")) == "RET")
        var tramadol = item("CLORIDRATO DE TRAMADOL", "Tarja Vermelha"); tramadol.concentracao = "50 mg"; tramadol.forma = "cápsula"
        #expect(type(tramadol) == "RCE")
        tramadol.concentracao = "200 mg"; #expect(type(tramadol) == nil)
        // The product name does not count when the substance is known.
        var named = item("DIPIRONA", "Tarja Sem Tarja"); named.nome = "Clonazepam"; #expect(type(named) == "SIMPLE")
    }
    @Test func theListsAreTheOnesOfTheGenerators() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../../openpep-rx/scripts/medicamentos").standardized
        let notified = try String(contentsOf: folder.appending(path: "gerar-rce.mjs"), encoding: .utf8), retained = try String(contentsOf: folder.appending(path: "gerar-retencao.mjs"), encoding: .utf8)
        let lists = try #require(notified.firstMatch(of: #/const LISTAS = \{(.*?)\n\};/#.dotMatchesNewlines()).map { String($0.1) })
        let left: Set<String> = ["Loperamida", "Carisoprodol", "Adapaleno", "Benzidamina"]
        let names = lists.matches(of: #/'([^']+)'/#).map { String($0.1) }
        #expect(names.count > 450)
        for name in names { #expect(Self.catalog.controlled.substances(in: name.components(separatedBy: " ou ")[0]).isEmpty == left.contains(name), "\(name)") }
        let instruction = try #require(retained.firstMatch(of: #/IN360_ANTIMICROBIANOS = `(.*?)`/#.dotMatchesNewlines()).map { String($0.1) })
        let items = instruction.components(separatedBy: ";").compactMap { $0.components(separatedBy: "=").first }.flatMap { $0.components(separatedBy: "|") }
        #expect(items.count > 120)
        for name in items { #expect(Self.catalog.controlled.isRetainedOnly(name), "\(name)") }
    }

    // MARK: Search

    @Test func ingredientComesFirstAndTheTypedBrandNext() throws {
        let hit = try first("aradois 50")
        #expect(hit.group.name == "Losartana potássica" && hit.group.tag == nil)
        #expect(hit.rows.map(\.brand) == [nil, "Aradois"] && hit.matchedBrands.count == 1)
        #expect(hit.rows[0].detail == "Princípio ativo · 2 laboratórios" && hit.rows[1].detail == "Lab C")
        #expect(hit.rows[0].doses.map(\.label) == ["50 mg", "100 mg"] && hit.rows[0].doses.allSatisfy { $0.form == "comprimido" })
        #expect(Self.index.search("losart 50").typedDose(of: hit.rows[0])?.label == "50 mg")
        // The ingredient alone names no laboratory or registration.
        #expect(hit.rows[0].doses[0].metadata?.laboratory == "" && hit.rows[1].doses[0].metadata?.laboratory == "LAB C")
    }
    @Test func accentsPartsAndMisspellingsFindTheIngredient() throws {
        for (query, name) in [("LOSARTANA", "Losartana potássica"), ("losartanna", "Losartana potássica"), ("tramadou", "Cloridrato de tramadol"), ("Tramadol 50 mg", "Cloridrato de tramadol"),
                              ("sartana", "Losartana potássica"), ("dipirona gotas", "Dipirona monoidratada"), ("amoxilina", "Amoxicilina"), ("clonasepam 2", "Clonazepam"), ("rivotril zz", "Clonazepam"), ("rivotril la", "Clonazepam")] {
            #expect(try first(query).group.name == name, "\(query)")
        }
        #expect(try first("tramadou").isApproximate && !first("tramadol").isApproximate)
        #expect(Self.index.search("zzzzzz").hits.isEmpty && Self.index.search("50 mg").hits.isEmpty)
    }
    @Test func spellingsOfOneSubstanceShareTheGroupAndFormsAreFiltered() throws {
        #expect(try first("dipirona").rows[0].doses.map(\.form) == ["comprimido", "gotas"])
        #expect(try first("dipirona gotas").rows[0].doses.map(\.form) == ["gotas"])
    }
    @Test func salineIsTheIsotonicOne() throws {
        let results = Self.index.search("soro fisiológico nasal"), hit = try #require(results.hits.first)
        #expect(hit.group.name == "Cloreto de sódio" && hit.note != nil && hit.group.tag == nil)
        #expect(hit.rows.map(\.brand) == [nil, "Nasalimpo", "Maresal"])
        #expect(results.typedDose(of: hit.rows[0])?.label == "9 mg/mL")
        // Hospital presentations stay out.
        #expect(!hit.rows.flatMap(\.doses).contains { $0.form == "injetável" })
    }
    @Test func ingredientWithoutGenericKeepsEachPresentationApart() throws {
        let hit = try first("ozempic"), doses = hit.rows[0].doses
        #expect(hit.group.name == "Semaglutida" && hit.group.tag == "Sujeita a retenção" && hit.group.brandsOnly)
        #expect(hit.rows[1].brand == "Ozempic" && hit.rows[1].doses.allSatisfy { $0.entry?.brands.contains("Ozempic") == true })
        #expect(Set(doses.map { $0.form + $0.label }).count == doses.count && doses.allSatisfy { $0.entry != nil })
        let pen = try #require(doses.first { $0.label == "0,25 mg ou 0,5 mg (1,34 mg/mL)" })
        #expect(pen.form == "caneta de 1,5 mL")
        let list = try prescription(.init(ingredient: hit.group.name, brand: nil, dose: pen))
        #expect(list.draft.medications[0].printedName == "Semaglutida" && list.draft.medications[0].assistance?.brands.contains("Ozempic") == true)
        // A brand outside the curated catalog shows its concentration and never borrows the dose of another pen.
        let other = try #require(hit.rows.first { $0.brand == "Marcanova" })
        #expect(other.doses.map(\.label) == ["1,34 mg/mL"] && other.doses[0].entry == nil)
        #expect(type(try prescription(.init(ingredient: hit.group.name, brand: "Marcanova", dose: other.doses[0])).draft.medications[0]) == "RET")
    }
    @Test func aPresentationThatCannotBeSplitStaysSelectable() throws {
        let dose = try #require(try first("vacina sintetica").rows[0].doses.first)
        #expect(dose.form == MedicationForm.other && dose.label == "suspensão injetável")
        let item = try prescription(.init(ingredient: "Vacina sintética", brand: nil, dose: dose)).draft.medications[0]
        #expect(item.concentracao.isEmpty && item.forma == "suspensão injetável")
    }
    @Test func combinedDosesFollowTheNameOnlyWhenTheLaboratoriesAgree() throws {
        let hit = try first("aradois h 50"), dose = try #require(hit.rows[0].doses.first), brand = try #require(hit.rows.first { $0.brand == "Aradois H" })
        #expect(hit.group.name == "Hidroclorotiazida + losartana potássica" && dose.label == "12,5 mg + 50 mg" && hit.rows[0].doses.count == 1)
        #expect(try prescription(.init(ingredient: hit.group.name, brand: brand.brand, dose: brand.doses[0])).draft.medications[0].printedName == "Aradois H (hidroclorotiazida + losartana potássica)")
        // One laboratory lists the components beside exchanged doses: the brand is written as on its box, the ingredients get none.
        let flex = try first("marcaflex"), item = try prescription(.init(ingredient: flex.group.name, brand: "Marcaflex", dose: flex.rows[1].doses[0])).draft.medications[0]
        #expect(flex.rows[0].doses.isEmpty && item.printedName == "Marcaflex" && item.concentracao == "35 mg + 300 mg + 50 mg")
        // A kit keeps its whole text instead of the strength of its first part.
        let kit = try #require(try first("kitmarca").rows[1].doses.first)
        #expect(kit.form == MedicationForm.other && kit.label.contains("30 mg") && kit.label.contains("500 mg") && !kit.namesIngredient)
    }
    /// Two pens have 1,34 mg/mL in 1,5 mL: only the dose tells them apart, on screen, in the record and in the PDF form.
    @MainActor @Test func thePenDoseIsWrittenWithTheConcentration() async throws {
        let hit = try first("semaglutida"), pens = hit.rows[0].doses.filter { $0.entry?.device.isEmpty == false }
        var written: Set<String> = []
        for pen in pens {
            var list = try prescription(.init(ingredient: hit.group.name, brand: nil, dose: pen)); let item = list.draft.medications[0]
            #expect(item.concentracao == pen.entry?.concentration && item.printedStrength == pen.label && item.printedStrength.count <= 40)
            #expect(UnifiedPrescription.medicationText([item]).contains("### Semaglutida " + pen.label))
            list.draft.medications[0].posologia = "Posologia sintética."
            let document = try #require(try list.documents(catalog: Self.catalog).first), body = try #require(try document.input()["body"] as? [String: Any])
            #expect(((body["medicamentos"] as? [[String: Any]])?.first ?? body["medicamento"] as? [String: Any])?["concentracao"] as? String == pen.label)
            written.insert(item.printedStrength + item.unidade)
        }
        #expect(written.count == pens.count && pens.count == 6)
    }
    /// No network, no table: every search word of the curated catalog, brands included, still leads to its ingredient.
    @Test func everyCuratedSearchWordIsFoundWithoutTheTable() {
        let local = MedicationSearchIndex(catalog: Self.catalog); var tried: Set<String> = []
        for entry in Self.catalog.entries { for word in entry.keys + entry.brands where word.count > 2 && !["nasal", "spray", "colirio"].contains(word) && tried.insert(word).inserted {
            #expect(!local.search(word).hits.isEmpty, "\(word)")
        } }
        #expect(local.search("rivotril").hits.first?.group.name == "Clonazepam")
    }
    @Test func brandsOfAPresentationSoldOnlyByBrandAreToldToTheDoctor() throws {
        let index = Self.index
        let group = try #require(index.groups.first { $0.brandsOnly && $0.rows[0].doses.contains { $0.entry == nil && $0.namesIngredient } })
        let dose = try #require(group.rows[0].doses.first { $0.entry == nil && $0.namesIngredient })
        let list = try prescription(.init(ingredient: group.name, brand: nil, dose: dose))
        let expected = group.rows.dropFirst().filter { $0.doses.contains { $0.form == dose.form && $0.label == dose.label } }.compactMap(\.brand)
        #expect(!expected.isEmpty && index.brands(with: list.draft.medications[0]) == expected)
        let sold = try first("clonazepam"), generic = try prescription(.init(ingredient: sold.group.name, brand: nil, dose: sold.rows[0].doses[0]))
        #expect(index.brands(with: generic.draft.medications[0]).isEmpty)
    }
    @Test func strengthsAreReadAndCompared() {
        for (text, label) in [("50 MG COM REV", "50 mg"), ("(37,5 + 325) MG COM", "37,5 mg + 325 mg"), ("0,50 MG COM", "0,5 mg"), ("1000 MG COM", "1 g"), ("2,5 MG/ML SOL OR", "2,5 mg/mL"),
                              ("50.000 UI CAP", "50.000 UI"), ("50000 UI CAP", "50.000 UI"), ("10 MG/G CREM", "10 mg/g"), ("0,9% SOL", "0,9%"), ("25 MCG COM", "25 mcg")] {
            #expect(MedicationStrength(presentation: text)?.label == label, "\(text)")
        }
        #expect(MedicationStrength(presentation: "325 MG + 37,5 MG")?.key == MedicationStrength(presentation: "(37,5 + 325) MG")?.key)
        #expect(MedicationStrength(presentation: "1 g")?.key == MedicationStrength(presentation: "1000 MG")?.key)
        #expect(MedicationStrength(presentation: "SUS INJ CT") == nil)
    }
    @Test func curatedPresentationsAreFoundWithoutTheTable() throws {
        let local = MedicationSearchIndex(catalog: Self.catalog)
        #expect(!local.isComplete)
        for name in Set(Self.catalog.entries.map(\.name)) { #expect(local.search(name).hits.contains { $0.group.name == name || $0.group.rows[0].doses.contains { $0.entry?.name == name } }, "\(name)") }
    }

    // MARK: Choice

    @Test func aBrandIsPrintedWithItsIngredientAndKeepsTheReceituario() throws {
        let hit = try first("rivotril 2"), row = hit.rows[1], dose = try #require(Self.index.search("rivotril 2").typedDose(of: row))
        #expect(row.brand == "Rivotril" && hit.group.tag == "Notificação B")
        let list = try prescription(.init(ingredient: hit.group.name, brand: row.brand, dose: dose)), item = list.draft.medications[0]
        #expect(item.nome == "Clonazepam" && item.printedName == "Rivotril (clonazepam)" && item.assistance?.matches(item) == true)
        #expect(UnifiedPrescription.medicationText([item]).hasPrefix("### Rivotril (clonazepam) 2 mg · comprimido\n"))
        let document = try #require(try list.documents(catalog: Self.catalog).first)
        #expect(document.tipo == "NRB")
        let body = try #require(try document.input()["body"] as? [String: Any]), printed = try #require(body["medicamento"] as? [String: Any])
        #expect(printed["nome"] as? String == "Rivotril (clonazepam)")
        #expect(try UnifiedPrescription(patient: DocumentPatient(), text: list.text) == list)
    }
    @Test func everyCuratedDoseKeepsItsTypeThroughTheList() throws {
        for group in Self.index.groups { for row in group.rows { for dose in row.doses {
            guard let entry = dose.entry else { continue }
            let item = try prescription(.init(ingredient: group.name, brand: row.brand, dose: dose)).draft.medications[0]
            #expect(type(item) == entry.recipeType && item.printedName.count <= 120, "\(item.printedName)")
        } } }
    }
    @Test func aNameWithoutDoseIsStillChecked() throws {
        #expect(type(try prescription(.init(ingredient: "Clonazepam", brand: "Rivotril", dose: nil)).draft.medications[0]) == nil)
        let simple = try prescription(.init(ingredient: "Losartana potássica", brand: "Aradois", dose: nil)).draft.medications[0]
        #expect(type(simple) == "SIMPLE" && simple.nome == "Aradois (losartana potássica)")
    }
    @Test func aDosageIsNeverCarriedToAnotherPresentation() throws {
        let hit = try first("clonazepam"), doses = hit.rows[0].doses.filter { $0.entry != nil }
        var list = try prescription(.init(ingredient: hit.group.name, brand: nil, dose: doses[0]))
        let item = list.draft.medications[0], brand = MedicationChoice(ingredient: hit.group.name, brand: "Rivotril", dose: doses[0]), other = MedicationChoice(ingredient: hit.group.name, brand: nil, dose: doses[1])
        #expect(!UnifiedPrescription.replacesDosage(brand, in: item) && UnifiedPrescription.replacesDosage(other, in: item))
        try list.choose(brand, for: item.id); #expect(list.draft.medications[0].posologia == "Texto de ensaio." && list.draft.medications[0].brand == "Rivotril")
        try list.choose(other, for: item.id); #expect(list.draft.medications[0].posologia.isEmpty && list.draft.medications[0].brand == nil)
    }
    @Test func draftsWrittenBeforeStillOpen() throws {
        let old = #"{"ggrem":"1","substance":"DIPIRONA","product":"DIPIRONA","presentation":"500 MG COM","laboratory":"LAB A","publication":"Ensaio"}"#
        let metadata = try JSONDecoder().decode(MedicationCatalogMetadata.self, from: Data(old.utf8))
        #expect(metadata.stripe == nil && !metadata.hasRestrictedStripe)
        let encoded = try JSONEncoder().encode(CockpitPrescription.Medication(nome: "Ensaio"))
        #expect(!String(decoding: encoded, as: UTF8.self).contains("brand"))
    }

    // MARK: The list on screen

    /// The special-prescription list shows first and the CMED table replaces it: a lit dose must not become the one now in its place.
    @Test func theLitDoseSurvivesTheArrivalOfTheTable() async throws {
        let table = try MedicationCatalog(csv: Self.table), store = MedicationSearchStore { table }
        let before = await store.local(Self.catalog).search("clonazepam"), after = try await store.full(Self.catalog).search("clonazepam")
        let old = try #require(before.hits.first?.rows.first), new = try #require(after.hits.first?.rows.first)
        #expect(old.id == new.id && old.doses.count > 1)
        for (position, dose) in old.doses.enumerated() {
            let kept = try #require(MedicationPicker.Selection(row: old.id, dose: position).carried(from: before, to: after))
            if let index = kept.dose { #expect(new.doses[index].form == dose.form && new.doses[index].label == dose.label) }
            else { #expect(!new.doses.contains { $0.form == dose.form && $0.label == dose.label }) }
        }
        // A list where the line no longer exists.
        let one = MedicationPicker.Selection(row: old.id, dose: 0), other = await store.local(Self.catalog).search("fluoxetina")
        #expect(one.carried(from: before, to: other) == nil)
        #expect(MedicationPicker.Selection(row: MedicationPicker.raw).carried(from: before, to: other)?.row == MedicationPicker.raw)
    }

    /// Typing, arrows and Return go through the real field, in a window that never comes to the front.
    @MainActor @Test func theListIsDrivenFromTheField() async throws {
        final class Box { var list = try! UnifiedPrescription(patient: DocumentPatient(), text: ""); var details = false; var error: String? }
        struct Screen: View {
            let box: Box; @State var list: UnifiedPrescription; @State var details = false; @State var error: String?
            var body: some View { ScrollView { PrescriptionListEditor(composition: $list, catalog: MedicationSearchTests.catalog, showsDetails: $details, error: $error).padding(20) }.onChange(of: list) { box.list = list } }
        }
        final class KeyWindow: NSWindow { override var isKeyWindow: Bool { true }; override var canBecomeKey: Bool { true } }
        let box = Box(), table = try MedicationCatalog(csv: Self.table), store = MedicationSearchStore { table }
        let host = NSHostingView(rootView: Screen(box: box, list: box.list).environment(\.medicationSearch, store).environment(\.colorScheme, .light).background(Color.white))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua); window.contentView = host; window.makeKeyAndOrderFront(nil); defer { window.orderOut(nil) }
        func settle(_ rounds: Int = 6) async throws { for _ in 0..<rounds { try await Task.sleep(for: .milliseconds(60)); host.layoutSubtreeIfNeeded() } }
        func press(_ code: UInt16, _ text: String) async throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: code > 120 ? [.numericPad, .function] : [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            window.sendEvent(event); try await settle(3)
        }
        func type(_ text: String) async throws { for letter in text { try await press(0, String(letter)) }; try await settle(12) }
        func arrow(_ code: UInt16, _ key: Int) async throws { try await press(code, String(UnicodeScalar(key)!)) }
        func picture(_ name: String) throws {
            guard let folder = ProcessInfo.processInfo.environment["OPENPEP_RX_SAMPLES"] else { return }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(filePath: folder).appending(path: name + ".png"))
        }
        func field(_ view: NSView) -> NSTextField? { view as? NSTextField ?? view.subviews.lazy.compactMap(field).first }
        try await settle()
        window.makeFirstResponder(try #require(field(host)))
        try await type("rivotril"); #expect(box.list.draft.medications[0].nome == "rivotril"); try picture("busca-marca")
        try await arrow(125, NSDownArrowFunctionKey); try await arrow(125, NSDownArrowFunctionKey); try picture("busca-linha")
        // Typing with a line selected goes on in the field.
        try await type(" 2"); #expect(box.list.draft.medications[0].nome == "rivotril 2")
        try await arrow(125, NSDownArrowFunctionKey); try await arrow(125, NSDownArrowFunctionKey); try await arrow(124, NSRightArrowFunctionKey); try picture("busca-dose")
        // Escape leaves the list: Return no longer chooses the line that was lit, and an arrow starts again from the first one.
        try await press(53, "\u{1b}"); #expect(box.list.draft.medications[0].nome == "rivotril 2" && box.list.draft.medications[0].brand == nil)
        try await arrow(125, NSDownArrowFunctionKey); try await arrow(125, NSDownArrowFunctionKey)
        try await press(36, "\r"); try await settle()
        let item = box.list.draft.medications[0]
        #expect(item.printedName == "Rivotril (clonazepam)" && item.concentracao == "2 mg" && item.assistance?.recipeType == "NRB")
        try picture("busca-escolhido")
    }

    /// The published table, when a copy is at hand: OPENPEP_CMED_TEST_FILE=<path>.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OPENPEP_CMED_TEST_FILE"] != nil)) func theWholeTable() throws {
        let general = try MedicationCatalog(csv: String(contentsOfFile: ProcessInfo.processInfo.environment["OPENPEP_CMED_TEST_FILE"]!, encoding: .utf8))
        let clock = ContinuousClock(); var index: MedicationSearchIndex!
        print("ÍNDICE", clock.measure { index = MedicationSearchIndex(catalog: Self.catalog, general: general) }, index.groups.count)
        for query in ["losart 50", "soro fisiologico nasal", "tramadou", "tramadol 50 mg", "rivotril", "ozempic", "dipirona gotas", "amoxilina", "omeprazol 20", "vitamina d 7000 ui", "puran 50", "aas 100", "levotiroxina 50 mcg",
                      "tylex", "amoxicilina clavulanato 875", "captopril 25", "montelucaste", "clavulin bd", "novalgina", "decadron", "budesonida spray", "enoxaparina 40", "sertralina 50", "predsim", "dorflex", "buscopan composto", "insulina nph", "ritalina la"] {
            var found = MedicationSearchIndex.Results.empty; let time = clock.measure { found = index.search(query) }
            print("BUSCA", query, time); for hit in found.hits.prefix(3) { print("   ", hit.group.name, "|", hit.group.tag ?? "-", "|", hit.rows.count, "|", hit.rows.prefix(3).map { ($0.brand ?? "*") + " " + $0.doses.prefix(7).map { $0.form + " " + $0.label }.joined(separator: ", ") }) }
        }
        let doses = index.groups.flatMap { $0.rows.flatMap(\.doses) }
        print("OUTRAS", doses.filter { $0.form == MedicationForm.other }.count, "de", doses.count, doses.filter { $0.form == MedicationForm.other }.prefix(40).map(\.label))
        print("CONFERIR", index.groups.filter { $0.tag == MedicationSearchIndex.unknown }.map(\.name))
        // Independent of our lists: substances with a restricted stripe in the table that the lists do not name, for a person to read.
        var stripes: [String: (restricted: Int, all: Int)] = [:]
        for item in general.entries where item.metadata.hospitalOnly != true && Self.catalog.controlled.substances(in: item.substance).isEmpty {
            stripes[item.substance, default: (0, 0)].all += 1; if item.metadata.hasRestrictedStripe { stripes[item.substance]!.restricted += 1 }
        }
        print("TARJA FORA DAS LISTAS", stripes.filter { $0.value.restricted > 0 }.map { "\($0.key) \($0.value.restricted)/\($0.value.all)" }.sorted().joined(separator: " | "))
        // Every presentation that may be prescribed is in the list or represented by a dose of it.
        var checked: Set<String> = []
        let filled = Set(index.groups.filter { $0.combination || !$0.rows[0].doses.isEmpty }.map(\.id))
        for item in general.entries where item.metadata.hospitalOnly != true && !item.presentation.contains("EMB HOSP") && !MedicationSearchIndex.key(item.substance).isEmpty {
            #expect(filled.contains(MedicationSearchIndex.key(item.substance)))
            // No controlled substance leaves as simple.
            let strength = MedicationStrength(presentation: item.presentation)?.label ?? "", form = MedicationForm.family(item.presentation)
            if checked.insert(item.substance + strength + form).inserted, !Self.catalog.controlled.substances(in: item.substance).isEmpty {
                #expect(type(.init(catalog: item.metadata, nome: item.name, concentracao: strength, forma: form)) != "SIMPLE", "\(item.name)")
            }
        }
    }
}
