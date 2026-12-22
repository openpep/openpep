// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Testing
@testable import OpenPEPDocumentos

struct PrescriptionRenewalTests {
    typealias Item = CockpitPrescription.Medication
    private func list() throws -> UnifiedPrescription { try UnifiedPrescription(patient: DocumentPatient(name: "Paciente Sintético"), text: "") }

    @Test func documentsOfADayAreOnePrescription() throws {
        let day = Date(timeIntervalSince1970: 1_790_000_000), a = Item(nome: "Losartana potássica", concentracao: "50 mg", forma: "comprimido", posologia: "Tomar 1.")
        var again = a; again.id = UUID()
        let days = PrescriptionRenewal.days([(day, [a]), (day.addingTimeInterval(60), [again, Item(nome: "Sinvastatina", posologia: "Tomar 1.")]), (day.addingTimeInterval(-86_400 * 40), [a]), (day, [Item()])])
        #expect(days.map(\.medications.count) == [2, 1] && days[0].date > days[1].date)
    }
    @Test func theReceituarioComesFromTodaysCatalog() throws {
        let catalog = try CockpitMedicationCatalog.load(), entry = try #require(catalog.entries.first { $0.recipeType == "NRB" })
        var composition = try list(); try composition.choose(entry, for: composition.draft.medications[0].id)
        composition.draft.medications[0].posologia = "Tomar 1."
        var old = composition.draft.medications[0]
        #expect(old.renewed(catalog: catalog).assistance == entry)
        // The entry left the catalog: the item goes through the check instead of keeping the old type.
        let without = CockpitMedicationCatalog(version: 1, entries: catalog.entries.filter { $0.id != entry.id && !$0.matches(old) })
        #expect(old.renewed(catalog: without).assistance == nil)
        old.recipeOverride = "SIMPLE"
        #expect(old.renewed(catalog: catalog).recipeOverride == "SIMPLE" && old.renewed(catalog: without).recipeOverride == nil)
    }
    @Test func aListAlreadyBeingIssuedIsNotChanged() throws {
        let catalog = try CockpitMedicationCatalog.load(); var composition = try list(); composition.locked = true
        #expect(throws: (any Error).self) { try composition.renew([Item(nome: "Item sintético")], catalog: catalog) }
    }
}
