// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The whole line opens the section, not only the arrow.
public struct WholeRowDisclosureStyle: DisclosureGroupStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @State private var hovered = false
        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Button { configuration.isExpanded.toggle() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).rotationEffect(.degrees(configuration.isExpanded ? 90 : 0)).accessibilityHidden(true)
                        configuration.label
                        Spacer(minLength: 0)
                    }.padding(.vertical, 5).padding(.horizontal, 6).contentShape(Rectangle())
                        .background(Color.primary.opacity(hovered ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain).onHover { hovered = $0 }.padding(.horizontal, -6)
                .accessibilityValue(configuration.isExpanded ? "Aberta" : "Fechada")
                if configuration.isExpanded { configuration.content }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// What may be opened under a medication, side by side: only what it has.
struct MedicationSections<More: View>: View {
    private enum Section: Hashable { case weight, instructions, more }
    @Binding var medication: CockpitPrescription.Medication
    let recipeType: String
    let onUse: (CockpitMedicationCatalog.Plan) -> Void
    @ViewBuilder let more: () -> More
    @State private var open: Section?
    @State private var error: String?

    private var entry: CockpitMedicationCatalog.Entry? { medication.assistance.flatMap { $0.matches(medication) ? $0 : nil } }

    var body: some View {
        let entry = entry, included = entry.map { medication.instructions(from: $0.notes, recipeType: recipeType).count } ?? 0
        VStack(alignment: .leading, spacing: 8) {
            MedicationFlow(spacing: 7) {
                if entry?.calculator != nil { button("Calcular por peso", .weight) }
                if let notes = entry?.notes, !notes.isEmpty {
                    button("Orientações", .instructions, badge: included == 0 ? "\(notes.count)" : "\(included) \(included == 1 ? "incluída" : "incluídas")", isOn: included > 0)
                }
                button("Mais opções", .more)
            }
            switch open {
            case .weight: if let entry, let calculator = entry.calculator { box { WeightCalculator(calculator: calculator, entry: entry, onUse: onUse).padding(12) } }
            case .instructions: if let entry, !entry.notes.isEmpty { box { instructions(entry.notes) } }
            case .more: box { more().padding(12) }
            case nil: EmptyView()
            }
        }
        .onChange(of: medication.assistance?.id) { _, _ in open = nil; error = nil }
    }
    private func box(@ViewBuilder _ content: () -> some View) -> some View {
        content().frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.15)))
    }
    private func button(_ title: String, _ section: Section, badge: String? = nil, isOn: Bool = false) -> some View {
        let shown = open == section
        return Button { open = shown ? nil : section; error = nil } label: {
            HStack(spacing: 7) {
                Text(title)
                if let badge {
                    Text(badge).font(.caption.weight(.semibold)).foregroundStyle(isOn ? Color.white : .primary)
                        .padding(.horizontal, 7).padding(.vertical, 1).background(isOn ? Color(red: 0.13, green: 0.47, blue: 0.33) : Color.primary.opacity(0.15), in: Capsule())
                }
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).rotationEffect(.degrees(shown ? 90 : 0)).accessibilityHidden(true)
            }.padding(.horizontal, 11).padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.primary.opacity(shown ? 0.17 : 0), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.primary.opacity(shown ? 0.45 : 0.2)))
        .accessibilityLabel([title, badge].compactMap(\.self).joined(separator: ", ")).accessibilityValue(shown ? "Aberta" : "Fechada")
    }
    private func instructions(_ notes: [String]) -> some View {
        let included = medication.instructions(from: notes, recipeType: recipeType)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(notes, id: \.self) { note in
                if note != notes.first { Divider() }
                InstructionRow(note: note, isOn: included.contains(note)) {
                    do { try medication.toggleInstruction(note, recipeType: recipeType); error = nil }
                    catch { self.error = error.localizedDescription }
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).padding(12) }
        }
    }
}

private struct InstructionRow: View {
    let note: String, isOn: Bool, toggle: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square").foregroundStyle(isOn ? Color.green : .secondary).accessibilityHidden(true)
                Text(note).font(.callout).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Text(isOn ? "Retirar" : "Incluir").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }.padding(.horizontal, 12).padding(.vertical, 8).contentShape(Rectangle())
                .background { Rectangle().fill(isOn ? Color.green.opacity(hovered ? 0.22 : 0.14) : Color.primary.opacity(hovered ? 0.07 : 0)) }
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityLabel((isOn ? "Retirar orientação: " : "Incluir orientação: ") + note).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct WeightCalculator: View {
    let calculator: CockpitMedicationCatalog.Calculator
    let entry: CockpitMedicationCatalog.Entry
    let onUse: (CockpitMedicationCatalog.Plan) -> Void
    @State private var weight = ""
    @State private var perKg: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Peso em kg", text: $weight).textFieldStyle(.roundedBorder).frame(maxWidth: 170)
            if calculator.mgPorUnidade != nil {
                Picker("Dose proposta (mg/kg/dia)", selection: Binding(get: { perKg ?? calculator.mgKgDia }, set: { perKg = $0 })) {
                    ForEach(calculator.steps, id: \.self) { Text($0.formatted(.number.locale(Locale(identifier: "pt_BR")))).tag($0) }
                }
            }
            if let kg = Double(weight.replacingOccurrences(of: ",", with: ".")),
               let result = try? calculator.calculate(weight: kg, perKg: perKg, unit: entry.unit) {
                Text(result.explanation).font(.callout)
                Text(result.plan.text).font(.callout).foregroundStyle(.secondary)
                Button("Usar cálculo na posologia") { onUse(result.plan) }
            } else if !weight.isEmpty { Text("Confira o peso e os limites de cálculo da apresentação.").font(.callout).foregroundStyle(.secondary) }
        }.onChange(of: entry.id) { _, _ in weight = ""; perKg = nil }
    }
}

/// Where the curated suggestions come from.
struct SuggestionSources: View {
    let entry: CockpitMedicationCatalog.Entry
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.publication).font(.caption)
            ForEach(entry.sources, id: \.self) { source in
                if let url = URL(string: source), ["https", "http"].contains(url.scheme) { Link(url.host ?? "Consultar fonte", destination: url).font(.caption) }
            }
            Text("Sugestões do catálogo para revisão profissional; não avaliam indicação, contraindicação ou ajustes para este paciente.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

extension CockpitPrescription.Medication {
    /// The instructions already in the text, in the order of the catalog.
    func instructions(from notes: [String], recipeType: String) -> [String] {
        let text = recipeType == "NRT" ? orientacoes : posologia
        return notes.filter(text.contains)
    }
    mutating func toggleInstruction(_ note: String, recipeType: String) throws {
        guard !instructions(from: [note], recipeType: recipeType).isEmpty else { return try appendInstruction(note, recipeType: recipeType) }
        func without(_ text: String) -> String {
            text.replacingOccurrences(of: " " + note, with: "").replacingOccurrences(of: note, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if recipeType == "NRT" { orientacoes = without(orientacoes) } else { posologia = without(posologia) }
    }
}
