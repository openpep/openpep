// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Testing
@testable import OpenPEPDocumentos

struct PosologySuggestionsTests {
    typealias Item = CockpitPrescription.Medication
    private func item(_ text: String = "", name: String = "Losartana potássica", dose: String = "50 mg", form: String = "comprimido") -> Item {
        Item(nome: name, concentracao: dose, forma: form, posologia: text)
    }
    private func day(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + n * 86_400) }

    @Test func theMostUsedComesFirstAndOtherDosesStayApart() {
        let own = OwnPosologies([
            .init(date: day(0), patientName: "Paciente Um", medications: [item("Tomar 1 ao dia.")]),
            .init(date: day(1), patientName: "Paciente Dois", medications: [item("tomar 1  ao dia.")]),
            .init(date: day(2), patientName: "Paciente Dois", medications: [item("Tomar 1 a cada 12 horas."), item("Tomar meio.", dose: "100 mg"), item("Usar __ mL."), item("")]),
        ])
        #expect(own.uses(for: item()).map(\.count) == [2, 1])
        #expect(own.uses(for: item()).first?.plan.text == "tomar 1  ao dia.")
        #expect(own.uses(for: item(dose: "100 mg")).map(\.plan.text) == ["Tomar meio."])
        #expect(own.uses(for: item(form: "cápsula")).isEmpty && own.uses(for: item(name: "Valsartana")).isEmpty)
    }
    @Test func aTextThatNamesThePatientIsNotOfferedToOthers() {
        let own = OwnPosologies([.init(date: day(0), patientName: "Sintética da Silva", medications: [item("Dar 1 comprimido à dona Sintética.")])])
        #expect(own.uses(for: item()).isEmpty)
    }
    @Test func anEditedNameLosesTheChosenPresentation() throws {
        var medication = item(); medication.nome = "Outro medicamento"
        #expect(try PosologyKey(medication) != PosologyKey(item()))
        let entry = try #require(CockpitMedicationCatalog.load().entries.first { !$0.plans.isEmpty })
        var list = try UnifiedPrescription(patient: DocumentPatient(name: "Paciente Sintético"), text: "")
        try list.choose(entry, for: list.draft.medications[0].id)
        #expect(PosologySuggestion.all(for: list.draft.medications[0], own: nil, common: nil).map(\.plan) == entry.plans)
        list.draft.medications[0].concentracao = "999 mg"
        #expect(PosologySuggestion.all(for: list.draft.medications[0], own: nil, common: nil).isEmpty)
    }

    @Test func aClickReplacesOnlyWhatCameFromAnotherButton() throws {
        let own = OwnPosologies([.init(date: day(0), patientName: "Paciente Um", medications: [item("Tomar 1 comprimido por via oral às 7 h.")])])
        var medication = item()
        let all = PosologySuggestion.all(for: medication, own: own, common: try CommonPosologies.load())
        let mine = try #require(all.first), usual = try #require(all.first { !$0.isOwn && $0.plan.quantity != nil })
        #expect(mine.isOwn && mine.title == "1 comprimido às 7 h" && usual.title == usual.plan.label)
        #expect(!medication.asksBeforeUsing(usual, among: all)); medication.use(usual, among: all)
        #expect(medication.posologia == usual.plan.text && medication.quantidade == usual.plan.quantity.map(String.init))
        // Between buttons there is no question, and the quantity of the first does not stay.
        #expect(!medication.asksBeforeUsing(mine, among: all)); medication.use(mine, among: all)
        #expect(medication.posologia == mine.plan.text && medication.quantidade.isEmpty)
        medication.posologia += " Com água."
        #expect(medication.asksBeforeUsing(usual, among: all))
        #expect(PosologySuggestion.all(for: medication, own: own, common: nil, hidden: [mine.id]).isEmpty)
    }

    @Test func includedInstructionsStayWhenTheDosageChanges() throws {
        let entry = try #require(CockpitMedicationCatalog.load().entries.first { $0.recipeType == "RET" && $0.plans.count > 1 && $0.notes.count > 1 })
        var list = try UnifiedPrescription(patient: DocumentPatient(name: "Paciente Sintético"), text: "")
        try list.choose(entry, for: list.draft.medications[0].id)
        var medication = list.draft.medications[0]
        let all = PosologySuggestion.all(for: medication, own: nil, common: nil), notes = entry.notes
        // Before any dosage: the instruction alone is not something the doctor wrote.
        try medication.toggleInstruction(notes[1], recipeType: "RET")
        #expect(!medication.asksBeforeUsing(all[0], among: all)); medication.use(all[0], among: all)
        #expect(medication.posologia == all[0].plan.text + " " + notes[1] && medication.suggestion(among: all)?.id == all[0].id)
        try medication.toggleInstruction(notes[0], recipeType: "RET")
        #expect(!medication.asksBeforeUsing(all[1], among: all)); medication.use(all[1], among: all)
        #expect(medication.posologia == ([all[1].plan.text] + notes.prefix(2)).joined(separator: " "))
        #expect(medication.quantidade == all[1].plan.quantity.map(String.init))
        // Signed like this, it counts as the same dosage, not as another one.
        let own = OwnPosologies([.init(date: .now, patientName: "Paciente Sintético", medications: [medication])])
        #expect(PosologySuggestion.all(for: medication, own: own, common: nil).map(\.plan.text).sorted() == all.map(\.plan.text).sorted())
        for note in notes.prefix(2) { try medication.toggleInstruction(note, recipeType: "RET") }
        #expect(medication.posologia == all[1].plan.text)
        medication.posologia += " Texto do médico."
        #expect(medication.asksBeforeUsing(all[0], among: all))
        // Thalidomide keeps its instructions in their own field.
        try medication.toggleInstruction(notes[0], recipeType: "NRT"); #expect(medication.orientacoes == notes[0])
        try medication.toggleInstruction(notes[0], recipeType: "NRT"); #expect(medication.orientacoes.isEmpty)
    }

    /// What the sources state is checked again on the file that ships.
    @Test func everyCommonPosologyIsCoherent() throws {
        let common = try CommonPosologies.load()
        #expect(common.items.count > 300)
        for item in common.items {
            #expect(!item.substances.isEmpty && !item.plans.isEmpty && item.source.count == 9, "\(item.substances)")
            for strength in item.strengths { #expect(MedicationStrength(presentation: strength) != nil, "\(item.substances) \(strength)") }
            for plan in item.plans {
                #expect((15...300).contains(plan.text.count) && !plan.label.isEmpty, "\(item.substances) \(plan.text)")
                if let day = plan.perDay, let most = item.maxPerDay { #expect(day <= most + 0.001, "\(item.substances) \(plan.text)") }
                if let day = plan.perDay, let days = plan.days, let quantity = plan.quantity { #expect(quantity == Int((day * Double(days) - 0.0001).rounded(.up)), "\(item.substances) \(plan.text)") }
                if plan.text.contains("__") { #expect(plan.quantity == nil) }
            }
        }
    }
    /// Every substance, form and strength of the file is one the search offers.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OPENPEP_CMED_TEST_FILE"] != nil))
    func everyCommonPosologyIsReachedFromTheSearch() throws {
        let table = try MedicationCatalog(csv: String(contentsOfFile: ProcessInfo.processInfo.environment["OPENPEP_CMED_TEST_FILE"]!, encoding: .utf8))
        var offered: [String: Set<String>] = [:]
        for entry in table.entries {
            offered[MedicationSearchIndex.key(entry.substance) + "|" + MedicationForm.family(entry.presentation), default: []].insert(MedicationStrength(presentation: entry.presentation)?.key ?? "")
        }
        for item in try CommonPosologies.load().items {
            let doses = Set(item.substances.flatMap { offered[MedicationSearchIndex.key($0) + "|" + item.form] ?? [] })
            #expect(!doses.isEmpty, "\(item.substances) \(item.form)")
            for strength in item.strengths { #expect(doses.contains(MedicationStrength(presentation: strength)?.key ?? "?"), "\(item.substances) \(item.form) \(strength)") }
        }
    }
}
