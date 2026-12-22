// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// What was prescribed to one patient on one day, whatever the number of documents it was split into.
public struct PrescriptionRenewal: Identifiable, Equatable, Sendable {
    public let id: String
    public let date: Date
    public let medications: [CockpitPrescription.Medication]

    public init(id: String, date: Date, medications: [CockpitPrescription.Medication]) {
        self.id = id; self.date = date; self.medications = medications
    }

    /// Most recent day first. The same item signed twice on a day appears once.
    public static func days(_ documents: [(date: Date, medications: [CockpitPrescription.Medication])], calendar: Calendar = .current) -> [Self] {
        Dictionary(grouping: documents) { calendar.startOfDay(for: $0.date) }.compactMap { day, documents in
            var medications: [CockpitPrescription.Medication] = []
            for item in documents.sorted(by: { $0.date < $1.date }).flatMap(\.medications) where !item.nome.isEmpty {
                if !medications.contains(where: { $0.id == item.id || $0.says(theSameAs: item) }) { medications.append(item) }
            }
            return medications.isEmpty ? nil : Self(id: day.formatted(.iso8601), date: documents.map(\.date).max() ?? day, medications: medications)
        }.sorted { $0.date > $1.date }
    }
}

extension CockpitPrescription.Medication {
    func says(theSameAs other: Self) -> Bool { isTheSameDrug(as: other) && posologia == other.posologia && quantidade == other.quantidade && orientacoes == other.orientacoes && tempo == other.tempo }
    func isTheSameDrug(as other: Self) -> Bool {
        func text(_ item: Self) -> [String] { [MedicationSearchIndex.key(item.nome), item.printedStrength.lowercased(), item.forma.lowercased()] }
        return text(self) == text(other)
    }
    /// The same prescription as a new item: its receituário comes from today's catalog, never from the old document.
    func renewed(catalog: CockpitMedicationCatalog) -> Self {
        var copy = self; copy.id = UUID()
        guard let old = assistance else { return copy }
        copy.assistance = catalog.entries.first { $0.id == old.id }
            ?? catalog.entries.first { $0.matches(self) && $0.dose == old.dose && $0.device == old.device }
        // "Receita simples" was confirmed for the type of that time.
        if copy.assistance?.recipeType != old.recipeType { copy.recipeOverride = nil }
        return copy
    }
}

extension UnifiedPrescription {
    /// Adds the chosen items to the list being written, which is never replaced. Returns those left out because the list already has the drug.
    @discardableResult public mutating func renew(_ items: [CockpitPrescription.Medication], catalog: CockpitMedicationCatalog) throws -> [CockpitPrescription.Medication] {
        guard !locked, resumedDocumentID == nil else { throw CockpitError.message("Esta lista já iniciou a emissão. Conclua a revisão antes de renovar outra receita.") }
        var list = draft.medications.filter { !$0.nome.isEmpty || !$0.posologia.isEmpty }, repeated: [CockpitPrescription.Medication] = []
        for item in items {
            if list.contains(where: { $0.isTheSameDrug(as: item) }) { repeated.append(item) } else { list.append(item.renewed(catalog: catalog)) }
        }
        guard list.count <= 100 else { throw CockpitError.message("A lista aceita até 100 medicamentos.") }
        if !list.isEmpty { draft.medications = list }
        return repeated
    }
}
