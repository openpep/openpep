// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Replaced in tests, so that no test downloads the CMED table.
    @Entry var medicationSearch = MedicationSearchStore.shared
}

/// The medication field with its list: active ingredient first, every brand below, doses one click away.
/// The keyboard focus never leaves the field, so typing always goes on; the arrows move a selection in the list.
struct MedicationPicker: View {
    @Binding var medication: CockpitPrescription.Medication
    let catalog: CockpitMedicationCatalog?
    /// Changes when the list has to open for this medication.
    let request: Int
    let onChoose: (MedicationChoice) -> Void
    /// Replaces a chosen presentation by a typed name.
    let onType: (String) -> Void

    @Environment(\.medicationSearch) private var store
    @State private var query = ""
    @State private var editing = false
    @State private var open = false
    @State private var results = MedicationSearchIndex.Results.empty
    @State private var index: MedicationSearchIndex?
    @State private var tableError = false
    @State private var selection: Selection?
    @State private var keyboard = false
    @State private var pointer = CGPoint.zero
    @State private var missing: (choice: MedicationChoice, doses: [MedicationSearchIndex.Dose])?
    @FocusState private var focused: Bool

    struct Selection: Equatable {
        var row: String; var dose: Int?
        /// The same line and the same dose in a new list. The position alone could come to mean another dose when the table arrives.
        func carried(from old: MedicationSearchIndex.Results, to new: MedicationSearchIndex.Results) -> Selection? {
            func doses(_ results: MedicationSearchIndex.Results) -> [MedicationSearchIndex.Dose]? { results.hits.lazy.flatMap(\.rows).first { $0.id == row }?.doses }
            guard row != MedicationPicker.raw else { return self }
            guard let now = doses(new) else { return nil }
            guard let dose, let before = doses(old), before.indices.contains(dose) else { return Selection(row: row) }
            return Selection(row: row, dose: now.firstIndex { $0.form == before[dose].form && $0.label == before[dose].label })
        }
    }
    nonisolated static let raw = "typed"

    private var isChosen: Bool { medication.assistance != nil || medication.catalog != nil }
    private var text: String { isChosen ? query : medication.nome }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isChosen && !editing { chosen } else {
                field
                if open, !text.trimmingCharacters(in: .whitespaces).isEmpty { list }
                else if let missing, !isChosen, medication.nome == missing.choice.printedName { missingDose(missing.choice, missing.doses) }
            }
        }
        .onChange(of: request) { edit() }
        .onChange(of: isChosen) { _, chosen in if chosen { close() } }
        .onChange(of: medication.assistance?.id) { close() }
        .task(id: Search(text: text, open: open, complete: index?.isComplete == true)) { await search() }
        .task(id: open) { if open { await loadTable() } }
    }

    // MARK: Field and choice

    private var field: some View {
        TextField("Medicamento", text: Binding(get: { text }, set: { value in
            guard value != text else { return }
            if isChosen { query = value } else { medication.typedName = value }
            selection = nil; missing = nil; open = true
        }), prompt: Text("Princípio ativo ou marca"))
            .font(.title3.weight(.semibold)).textFieldStyle(.roundedBorder).controlSize(.large)
            .accessibilityLabel("Medicamento").focused($focused)
            .onKeyPress(keys: [.downArrow, .upArrow, .leftArrow, .rightArrow], phases: [.down, .repeat]) { press in move(press.key) }
            .onKeyPress(.escape) { escape() }
            .onSubmit { accept() }
            .onChange(of: focused) { _, now in if !now { DispatchQueue.main.async { if !focused { selection = nil } } } }
    }
    private var chosen: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text([medication.printedName, medication.printedStrength].filter { !$0.isEmpty }.joined(separator: " ")).font(.title3.weight(.semibold))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if !medication.forma.isEmpty { Text(medication.forma).foregroundStyle(.secondary) }
                    if let tag { MedicationTag(text: tag) }
                }.font(.callout)
                if !otherBrands.isEmpty {
                    Text("Marcas com esta apresentação: " + otherBrands.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button("Trocar") { edit() }.accessibilityLabel("Trocar " + medication.printedName)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .task { if index == nil, let catalog { index = await store.local(catalog) } }
    }
    private var tag: String? {
        guard let catalog else { return nil }
        if let type = try? UnifiedPrescription.type(for: medication, catalog: catalog) { return type == "SIMPLE" ? nil : CockpitPrescription.names[type] }
        return MedicationSearchIndex.unknown
    }
    private var otherBrands: [String] {
        if let index, index.isComplete { return index.brands(with: medication) }
        // Reopened without the table: the pens of the catalog carry their brands.
        guard medication.brand == nil, let entry = medication.assistance, !entry.device.isEmpty else { return [] }
        return entry.brands
    }
    private func missingDose(_ choice: MedicationChoice, _ doses: [MedicationSearchIndex.Dose]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(doses.isEmpty ? "Escreva a dose na receita." : "Falta a dose:").font(.callout).foregroundStyle(.secondary)
            chips(doses, selected: nil) { onChoose(MedicationChoice(ingredient: choice.ingredient, brand: choice.brand, dose: $0)) }
        }.padding(.top, 2)
    }

    // MARK: List

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(results.hits) { hit in
                            // A tall first row would cover its own brands, so it scrolls with them.
                            let pins = Set(hit.rows[0].doses.map(\.form)).count <= 2 && hit.rows[0].doses.count <= 8
                            Section {
                                ForEach(pins ? Array(hit.rows.dropFirst()) : hit.rows) { row(hit, $0) }
                            } header: { if pins { row(hit, hit.rows[0]) } }
                        }
                        if results.hits.isEmpty {
                            Text(index == nil ? "Preparando a busca…" : "Nada parecido no catálogo.").foregroundStyle(.secondary).padding(14)
                        }
                    }
                }
                .frame(height: min(400, max(60, CGFloat(results.hits.reduce(0) { $0 + $1.rows.count }) * 56)))
                .onChange(of: selection?.row) { _, id in if keyboard, let id { proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.5)) } }
            }
            Divider()
            HStack {
                Button("Usar “\(text)” como digitei") { useTyped() }.buttonStyle(.link).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(selection?.row == Self.raw ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 5))
                Spacer()
                Text("↑ ↓ medicamento   ← → dose   Enter escolhe").foregroundStyle(.secondary).lineLimit(1)
            }.font(.caption).padding(.horizontal, 10).padding(.vertical, 8)
            if index?.isComplete != true {
                Text(tableError ? "Tabela CMED indisponível: a lista mostra só os itens de receituário especial." : "Carregando a tabela CMED: por enquanto, só itens de receituário especial.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
        .background(Color(nsColor: .textBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)) }
        .accessibilityElement(children: .contain).accessibilityLabel("Medicamentos encontrados")
    }
    private func row(_ hit: MedicationSearchIndex.Hit, _ row: MedicationSearchIndex.Row) -> some View {
        let isSelected = selection?.row == row.id, ingredient = row.brand == nil
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.brand ?? hit.group.name).font(ingredient ? .body.weight(.bold) : .body.weight(.medium)).lineLimit(3)
                    .padding(.horizontal, hit.matchedBrands.contains(row.id) ? 3 : 0)
                    .background(hit.matchedBrands.contains(row.id) ? Color.yellow.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 3))
                if ingredient, hit.group.tag != nil || hit.isApproximate {
                    HStack(spacing: 4) {
                        if let tag = hit.group.tag { MedicationTag(text: tag) }
                        if hit.isApproximate { MedicationTag(text: "Grafia parecida", color: .secondary) }
                    }
                }
                Text(row.detail).font(.caption).foregroundStyle(.secondary)
                if ingredient, let note = hit.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }.frame(width: 210, alignment: .leading)
            chips(row.doses, selected: isSelected ? selection?.dose : nil) { choose(hit, row, $0) }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background { if isSelected { Color.accentColor.opacity(0.22) } else if ingredient { Color.green.opacity(0.10) } }
        .background(Color(nsColor: .textBackgroundColor))
        .contentShape(Rectangle())
        .onTapGesture { choose(hit, row, results.typedDose(of: row)) }
        .onContinuousHover(coordinateSpace: .global) { phase in
            guard case .active = phase else { if !keyboard, selection?.row == row.id { selection = nil }; return }
            // The list also moves under a still pointer: only a real movement takes the selection from the keyboard.
            let now = NSEvent.mouseLocation
            guard !keyboard || now != pointer else { return }
            keyboard = false; pointer = now
            if selection?.row != row.id { selection = Selection(row: row.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel((row.brand ?? hit.group.name) + ", " + row.detail)
        .accessibilityAction { choose(hit, row, results.typedDose(of: row)) }
        .id(row.id)
    }
    private func chips(_ doses: [MedicationSearchIndex.Dose], selected: Int?, action: @escaping (MedicationSearchIndex.Dose) -> Void) -> some View {
        let forms = doses.map(\.form).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
        return MedicationFlow(spacing: 6) {
            ForEach(forms, id: \.self) { form in
                Text(form).font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
                ForEach(Array(doses.enumerated()).filter { $0.element.form == form }, id: \.offset) { offset, dose in
                    DoseChip(label: dose.label, isSelected: selected == offset, isTyped: results.matches(dose)) { action(dose) }
                        .accessibilityLabel(form + " " + dose.label)
                }
            }
        }
    }

    // MARK: Actions

    private struct Search: Equatable { let text: String; let open: Bool; let complete: Bool }
    private func search() async {
        guard open, let catalog else { return }
        if index == nil { index = await store.local(catalog) }
        guard let index, !Task.isCancelled else { return }
        let text = text, found = await Task.detached(priority: .userInitiated) { index.search(text) }.value
        guard !Task.isCancelled else { return }
        selection = selection?.carried(from: results, to: found)
        results = found
    }
    private func loadTable() async {
        guard let catalog, index?.isComplete != true else { return }
        do { index = try await store.full(catalog); tableError = false } catch { tableError = true }
    }
    private func edit() {
        if isChosen { query = medication.brand ?? medication.nome }
        editing = true; open = true; selection = nil; missing = nil
        DispatchQueue.main.async { focused = true }
    }
    private func close() { editing = false; open = false; selection = nil; missing = nil }

    private var rows: [(hit: MedicationSearchIndex.Hit, row: MedicationSearchIndex.Row)] { results.hits.flatMap { hit in hit.rows.map { (hit, $0) } } }
    private func move(_ key: KeyEquivalent) -> KeyPress.Result {
        guard !text.isEmpty else { return .ignored }
        let rows = rows, stops = rows.map(\.row.id) + [Self.raw]
        if key == .downArrow || key == .upArrow {
            guard open else { if key == .downArrow { open = true }; return .handled }
            let at = selection.flatMap { stops.firstIndex(of: $0.row) }, next = key == .downArrow ? (at ?? -1) + 1 : (at ?? 0) - 1
            take(next < 0 ? nil : Selection(row: stops[min(next, stops.count - 1)]))
            return .handled
        }
        guard open, let selection, let doses = rows.first(where: { $0.row.id == selection.row })?.row.doses, !doses.isEmpty else { return .ignored }
        let next = key == .rightArrow ? (selection.dose ?? -1) + 1 : (selection.dose ?? 0) - 1
        take(Selection(row: selection.row, dose: next < 0 ? nil : min(next, doses.count - 1)))
        return .handled
    }
    private func take(_ next: Selection?) {
        keyboard = true; pointer = NSEvent.mouseLocation; selection = next
        guard let next else { return }
        let found = rows.first { $0.row.id == next.row }
        let spoken = found.map { [$0.row.brand ?? $0.hit.group.name, next.dose.map { index in found!.row.doses[index].form + " " + found!.row.doses[index].label } ?? $0.row.detail].joined(separator: ", ") }
        AccessibilityNotification.Announcement(spoken ?? "Usar como digitei").post()
    }
    private func escape() -> KeyPress.Result {
        if selection != nil { selection = nil; return .handled }
        guard open || editing else { return .ignored }
        close(); return .handled
    }
    private func accept() {
        guard open else { if !text.isEmpty { open = true }; return }
        guard let selection else {
            // Enter in the field goes to the first line instead of choosing something nobody looked at.
            if !rows.isEmpty { take(Selection(row: rows[0].row.id)) }
            return
        }
        if selection.row == Self.raw { useTyped(); return }
        guard let found = rows.first(where: { $0.row.id == selection.row }) else { return }
        choose(found.hit, found.row, selection.dose.map { found.row.doses[$0] } ?? results.typedDose(of: found.row))
    }
    private func choose(_ hit: MedicationSearchIndex.Hit, _ row: MedicationSearchIndex.Row, _ dose: MedicationSearchIndex.Dose?) {
        let choice = MedicationChoice(ingredient: hit.group.name, brand: row.brand, dose: dose)
        close(); results = .empty
        if dose == nil { missing = (choice, row.doses) }
        onChoose(choice)
    }
    private func useTyped() {
        let typed = text
        let replaces = isChosen
        close()
        if replaces { onType(typed) }
    }
}

struct MedicationTag: View {
    let text: String
    var color: Color = .orange
    var body: some View {
        Text(text).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 4)).fixedSize()
    }
}

private struct DoseChip: View {
    let label: String
    let isSelected: Bool
    /// Whether it is the dose typed; nil when none was.
    let isTyped: Bool?
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Text(label).font(.callout).lineLimit(3).padding(.horizontal, 8).padding(.vertical, 3)
                .foregroundStyle(isSelected || hovered ? Color.black : .primary)
                .background(isSelected || hovered ? Color.yellow : isTyped == true ? Color.yellow.opacity(0.30) : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(isTyped == true ? 0.45 : 0.15)) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).focusable(false).opacity(isTyped == false && !isSelected && !hovered ? 0.5 : 1).onHover { hovered = $0 }
    }
}

/// Lines of chips, breaking where the width ends.
private struct MedicationFlow: Layout {
    let spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(proposal.width ?? 400, subviews)
        return CGSize(width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            defer { x += size.width + spacing; line = max(line, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
