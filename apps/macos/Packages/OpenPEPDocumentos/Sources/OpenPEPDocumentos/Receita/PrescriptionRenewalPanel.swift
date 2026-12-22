// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Earlier prescriptions of the patient: choose the day, uncheck what stops, and the rest joins the list being written.
public struct PrescriptionRenewalPanel: View {
    let renewals: [PrescriptionRenewal]
    let list: [CockpitPrescription.Medication]
    let catalog: CockpitMedicationCatalog
    @Binding var isOpen: Bool
    let onRenew: (PrescriptionRenewal, Set<UUID>) throws -> Void
    @State private var selected: String?
    @State private var dropped: Set<UUID> = []
    @State private var message: String?
    @State private var error: String?

    public init(renewals: [PrescriptionRenewal], list: [CockpitPrescription.Medication], catalog: CockpitMedicationCatalog,
                isOpen: Binding<Bool>, onRenew: @escaping (PrescriptionRenewal, Set<UUID>) throws -> Void) {
        self.renewals = renewals; self.list = list; self.catalog = catalog; _isOpen = isOpen; self.onRenew = onRenew
    }

    private var current: PrescriptionRenewal? { renewals.first { $0.id == selected } ?? renewals.first }
    private static func day(_ renewal: PrescriptionRenewal) -> String { renewal.date.formatted(date: .numeric, time: .omitted) }

    public var body: some View {
        if let current {
            VStack(alignment: .leading, spacing: 12) {
                if isOpen { sheet(current) }
                else if !list.contains(where: { !$0.nome.isEmpty || !$0.posologia.isEmpty }), let last = renewals.first { offer(last) }
                if let message, !isOpen { Text(message).font(.callout).foregroundStyle(.green) }
            }
            .onChange(of: isOpen) { _, open in if open { selected = nil; dropped = []; error = nil; message = nil } }
        }
    }

    private func offer(_ last: PrescriptionRenewal) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Última receita: " + Self.day(last)).font(.headline)
                Text(last.medications.map(Self.name).joined(separator: ", ")).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button("Renovar…") { isOpen = true }.buttonStyle(.borderedProminent)
        }.padding(14).background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func sheet(_ renewal: PrescriptionRenewal) -> some View {
        let open = Self.open(renewal, list: list), chosen = open.subtracting(dropped)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Renovar receita anterior").font(.headline)
                Text("Desmarque o que não deve continuar. A posologia pode ser mudada depois.").font(.callout).foregroundStyle(.secondary)
                days(renewal)
            }.padding(14)
            ForEach(renewal.medications) { item in
                Divider()
                row(item, isOpen: open.contains(item.id))
            }
            Divider()
            if let error { Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal, 14).padding(.top, 10) }
            HStack {
                Button(chosen.isEmpty ? "Marcar todos" : "Desmarcar todos") { dropped = chosen.isEmpty ? [] : open }
                    .buttonStyle(.link).disabled(open.isEmpty)
                Spacer()
                Button("Cancelar") { isOpen = false }
                Button(Self.action(chosen.count)) { renew(renewal, chosen) }.buttonStyle(.borderedProminent).disabled(chosen.isEmpty)
            }.padding(14)
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
    }

    private func days(_ renewal: PrescriptionRenewal) -> some View {
        HStack {
            ForEach(renewals.prefix(4)) { item in
                Toggle(Self.day(item), isOn: Binding(get: { item.id == renewal.id }, set: { _ in choose(item) })).toggleStyle(.button)
            }
            if renewals.count > 4 {
                Menu(renewals.prefix(4).contains(renewal) ? "Mais antigas" : Self.day(renewal)) {
                    ForEach(renewals.dropFirst(4)) { item in Button(Self.day(item)) { choose(item) } }
                }.fixedSize()
            }
        }
    }

    private func row(_ item: CockpitPrescription.Medication, isOpen: Bool) -> some View {
        let on = !isOpen || !dropped.contains(item.id)
        return HStack(alignment: .top, spacing: 12) {
            Toggle(isOn: Binding(get: { on }, set: { if $0 { dropped.remove(item.id) } else { dropped.insert(item.id) } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.name(item)).fontWeight(.semibold).strikethrough(!on)
                    if !item.posologia.isEmpty { Text(item.posologia).font(.callout).foregroundStyle(.secondary).strikethrough(!on) }
                }.opacity(on && isOpen ? 1 : 0.6).padding(.leading, 6)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.toggleStyle(.checkbox).disabled(!isOpen)
            if isOpen {
                let type = Self.type(of: item, catalog: catalog)
                Text(type.label).font(.caption).padding(.horizontal, 7).padding(.vertical, 2)
                    .background((type.isSimple ? Color.green : .orange).opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
            } else { Text("já na lista").font(.caption).foregroundStyle(.secondary) }
        }.padding(.horizontal, 14).padding(.vertical, 9)
    }

    private func choose(_ item: PrescriptionRenewal) { selected = item.id; dropped = []; error = nil }
    private func renew(_ renewal: PrescriptionRenewal, _ chosen: Set<UUID>) {
        do {
            try onRenew(renewal, chosen)
            isOpen = false
            message = "\(chosen.count) \(chosen.count == 1 ? "medicamento renovado" : "medicamentos renovados") da receita de \(Self.day(renewal)). Confira antes de assinar."
        } catch { self.error = error.localizedDescription }
    }

    static func action(_ count: Int) -> String { count == 0 ? "Renovar" : "Renovar \(count) \(count == 1 ? "medicamento" : "medicamentos")" }
    static func name(_ item: CockpitPrescription.Medication) -> String { [item.printedName, item.printedStrength].filter { !$0.isEmpty }.joined(separator: " ") }
    /// Items the list does not have yet.
    static func open(_ renewal: PrescriptionRenewal, list: [CockpitPrescription.Medication]) -> Set<UUID> {
        Set(renewal.medications.filter { item in !list.contains { $0.isTheSameDrug(as: item) } }.map(\.id))
    }
    /// The receituário of today's tables, as the renewed item will have it.
    static func type(of item: CockpitPrescription.Medication, catalog: CockpitMedicationCatalog) -> (label: String, isSimple: Bool) {
        guard let type = try? UnifiedPrescription.type(for: item.renewed(catalog: catalog), catalog: catalog) else { return ("Conferir receituário", false) }
        return (CockpitPrescription.names[type] ?? type, type == "SIMPLE")
    }
}
