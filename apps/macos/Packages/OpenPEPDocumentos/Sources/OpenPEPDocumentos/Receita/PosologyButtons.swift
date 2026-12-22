// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Where the list editor finds the dosages it offers.
public struct PosologySource {
    let suggestions: (CockpitPrescription.Medication) -> [PosologySuggestion]
    let hide: (PosologySuggestion) -> Void
    public init(suggestions: @escaping (CockpitPrescription.Medication) -> [PosologySuggestion], hide: @escaping (PosologySuggestion) -> Void) {
        self.suggestions = suggestions; self.hide = hide
    }
}

/// One click fills the dosage.
struct PosologyButtons: View {
    let medication: CockpitPrescription.Medication
    let suggestions: [PosologySuggestion]
    let onUse: (PosologySuggestion) -> Void
    let onHide: (PosologySuggestion) -> Void
    /// The whole text of the button under the pointer.
    let onPreview: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            group("Suas posologias", suggestions.filter(\.isOwn))
            group("Usuais", suggestions.filter { !$0.isOwn })
            if medication.posologia.contains("__") {
                Text("Complete os espaços __ na posologia antes de revisar.").font(.callout).foregroundStyle(.red)
            }
        }
    }
    @ViewBuilder private func group(_ title: String, _ items: [PosologySuggestion]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                MedicationFlow(spacing: 7) { ForEach(items) { button($0) } }
            }
        }
    }
    private func button(_ item: PosologySuggestion) -> some View {
        let on = medication.suggestion(among: suggestions)?.id == item.id
        return HStack(spacing: 0) {
            Button {
                onPreview(nil)
                onUse(item)
            } label: {
                Text(item.title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 11).padding(.vertical, 6).contentShape(Rectangle())
            }
            .help(item.plan.text).accessibilityLabel("Usar posologia: " + item.plan.text).accessibilityAddTraits(on ? .isSelected : [])
            .onHover { onPreview($0 ? item.plan.text : nil) }
            if item.isOwn {
                Divider()
                Button { onHide(item) } label: { Image(systemName: "xmark").font(.caption).padding(.horizontal, 9).frame(maxHeight: .infinity).contentShape(Rectangle()) }
                    .help("Não sugerir mais").accessibilityLabel("Não sugerir mais: " + item.plan.text)
            }
        }
        .buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)
        .background(on ? Color.green.opacity(0.25) : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(on || item.isOwn ? Color.green.opacity(on ? 0.9 : 0.55) : Color.primary.opacity(0.15)))
    }
}

extension PosologySuggestion {
    var isOwn: Bool { if case .own = origin { true } else { false } }
    /// The catalog's short label; the doctor's own text is shown whole, without the words every dosage has.
    var title: String {
        guard plan.label.isEmpty else { return plan.label }
        var text = plan.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("Tomar ") { text.removeFirst(6) }
        if let range = text.range(of: " por via oral") { text.removeSubrange(range) }
        if text.hasSuffix(".") { text.removeLast() }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

extension PosologySuggestion {
    /// The dose worked out from the weight, used like any other button.
    init(calculated plan: CockpitMedicationCatalog.Plan) { self.init(id: "calculo", plan: plan, origin: .catalog) }
}

extension CockpitPrescription.Medication {
    private var includedNotes: [String] { (assistance?.notes ?? []).filter(posologia.contains) }
    /// What is left of the text without the catalog's instructions.
    private var bareDosage: String {
        var text = posologia
        for note in includedNotes { text = text.replacingOccurrences(of: " " + note, with: "").replacingOccurrences(of: note, with: "") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// The suggestion the text came from, with or without instructions added to it.
    func suggestion(among all: [PosologySuggestion]) -> PosologySuggestion? {
        all.first { $0.plan.text == posologia } ?? { let bare = bareDosage; return bare.isEmpty ? nil : all.first { $0.plan.text == bare } }()
    }
    /// Going from one suggestion to another needs no question.
    func asksBeforeUsing(_ item: PosologySuggestion, among all: [PosologySuggestion]) -> Bool {
        let bare = bareDosage
        return !bare.isEmpty && bare != item.plan.text && posologia != item.plan.text && suggestion(among: all) == nil
    }
    /// The instructions already included stay.
    mutating func use(_ item: PosologySuggestion, among all: [PosologySuggestion]) {
        // A quantity or duration that came with the previous suggestion does not stay with the next one.
        if let old = suggestion(among: all), old.id != item.id {
            if let quantity = old.plan.quantity, quantidade == String(quantity) { quantidade = "" }
            if let time = old.plan.tempo, tempo == time { tempo = "" }
        }
        let notes = includedNotes.filter { !item.plan.text.contains($0) }
        apply(item.plan)
        posologia = ([posologia] + notes).joined(separator: " ")
    }
}
