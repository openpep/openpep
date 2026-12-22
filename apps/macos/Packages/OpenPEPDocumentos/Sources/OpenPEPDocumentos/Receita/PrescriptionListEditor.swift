// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The editable list of a prescription: medications, doses and the data printed for patient and doctor.
public struct PrescriptionListEditor: View {
    @Binding public var composition: UnifiedPrescription
    public let catalog: CockpitMedicationCatalog?
    @Binding public var showsDetails: Bool
    @Binding public var error: String?
    private let posologies: PosologySource?
    @State private var pendingUse: (id: UUID, item: PosologySuggestion, all: [PosologySuggestion])?
    @State private var preview: (id: UUID, text: String)?
    @State private var requests: [UUID: Int] = [:]
    @State private var confirmingSimple: CockpitPrescription.Medication?
    @State private var pendingSelection: (UUID, Replacement)?

    private enum Replacement { case entry(CockpitMedicationCatalog.Entry), choice(MedicationChoice), typed(String) }

    public init(composition: Binding<UnifiedPrescription>, catalog: CockpitMedicationCatalog?, showsDetails: Binding<Bool>, error: Binding<String?>,
                posologies: PosologySource? = nil) {
        self.posologies = posologies
        _composition = composition; self.catalog = catalog; _showsDetails = showsDetails; _error = error
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !composition.legacyText.isEmpty {
                DisclosureGroup("Texto anterior — conferir medicamentos", isExpanded: .constant(true)) {
                    Text(composition.legacyText).textSelection(.enabled)
                    Button("Já incluí os medicamentos na lista") { composition.legacyText = "" }
                }
            }
            ForEach(composition.draft.medications) { medication in medicationRow(medication) }
            Button("Adicionar medicamento", systemImage: "plus") {
                composition.draft.medications.append(.init())
            }.disabled(composition.draft.medications.count >= 100)
            DisclosureGroup("Dados do paciente e do médico", isExpanded: $showsDetails) { details }
                .font(.callout)
        }
        .confirmationDialog("Trocar o medicamento e limpar a posologia anterior?", isPresented: Binding(
            get: { pendingSelection != nil }, set: { if !$0 { pendingSelection = nil } }), titleVisibility: .visible) {
                if let (id, replacement) = pendingSelection {
                    Button("Trocar medicamento") { apply(replacement, id: id); pendingSelection = nil }
                }
            }
        .confirmationDialog("Substituir o que você escreveu?", isPresented: Binding(get: { pendingUse != nil }, set: { if !$0 { pendingUse = nil } }), titleVisibility: .visible) {
            if let pending = pendingUse { Button("Substituir") { medicationBinding(pending.id).wrappedValue.use(pending.item, among: pending.all); pendingUse = nil } }
            Button("Manter", role: .cancel) { pendingUse = nil }
        } message: { if let pendingUse { Text(pendingUse.item.plan.text) } }
        .confirmationDialog("Emitir \(confirmingSimple?.printedName ?? "") em receita simples?", isPresented: Binding(
            get: { confirmingSimple != nil }, set: { if !$0 { confirmingSimple = nil } }), titleVisibility: .visible) {
                if let item = confirmingSimple {
                    Button("Usar receita simples") { medicationBinding(item.id).recipeOverride.wrappedValue = "SIMPLE"; error = nil; confirmingSimple = nil }
                }
            } message: { Text("Confirme que ele não exige retenção, notificação ou controle especial. A escolha vale só para este nome e pode ser desfeita em Mais opções.") }
    }
    /// Asks first only when the doctor wrote something else there.
    private func use(_ item: PosologySuggestion, for medication: CockpitPrescription.Medication, among all: [PosologySuggestion]) {
        if medication.asksBeforeUsing(item, among: all) { pendingUse = (medication.id, item, all) } else { medicationBinding(medication.id).wrappedValue.use(item, among: all) }
    }
    /// Shown after a review stopped: the way out is next to the medication, not only in "Mais opções".
    @ViewBuilder private func typeChoice(_ medication: CockpitPrescription.Medication) -> some View {
        if error != nil, let catalog {
            if let reason = UnifiedPrescription.pendingReason(for: medication, catalog: catalog) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(reason)
                    HStack {
                        Button("Escolher apresentação…") { requests[medication.id, default: 0] += 1 }
                        Button("Não é nenhum deles: receita simples…") { confirmingSimple = medication }
                    }
                }.font(.callout).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
    private func medicationBinding(_ id: UUID) -> Binding<CockpitPrescription.Medication> {
        Binding(get: { composition.draft.medications.first(where: { $0.id == id }) ?? .init(id: id) }, set: { value in
            guard let index = composition.draft.medications.firstIndex(where: { $0.id == id }) else { return }
            composition.draft.medications[index] = value
        })
    }
    private func apply(_ replacement: Replacement, id: UUID) {
        do {
            switch replacement {
            case let .entry(entry): try composition.choose(entry, for: id)
            case let .choice(choice): try composition.choose(choice, for: id)
            case let .typed(name): medicationBinding(id).wrappedValue = .init(id: id, nome: name)
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
    private func medicationRow(_ medication: CockpitPrescription.Medication) -> some View {
        let item = medicationBinding(medication.id)
        let suggestions = posologies?.suggestions(medication) ?? PosologySuggestion.all(for: medication, own: nil, common: nil)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    MedicationPicker(medication: item, catalog: catalog, request: requests[medication.id] ?? 0) { choice in
                        // Never carry a dose to a different presentation.
                        if UnifiedPrescription.replacesDosage(choice, in: medication) { pendingSelection = (medication.id, .choice(choice)) }
                        else { apply(.choice(choice), id: medication.id) }
                    } onType: { name in
                        if medication.posologia.isEmpty { apply(.typed(name), id: medication.id) } else { pendingSelection = (medication.id, .typed(name)) }
                    }
                    TextField("Posologia", text: item.posologia, prompt: Text(preview?.id == medication.id ? preview?.text ?? "" : "Posologia: escreva livremente ou escolha abaixo"), axis: .vertical)
                        .lineLimit(3...12).textFieldStyle(.roundedBorder).controlSize(.large)
                        .accessibilityLabel("Posologia")
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Quantidade").font(.caption).foregroundStyle(.secondary)
                    TextField("Qtd.", text: item.quantidade).textFieldStyle(.roundedBorder).accessibilityLabel("Quantidade")
                    Text(medication.unidade).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if composition.draft.medications.count > 1 {
                        Button(role: .destructive) { composition.draft.medications.removeAll { $0.id == medication.id } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).accessibilityLabel("Remover " + medication.printedName)
                    }
                }.frame(width: 95)
            }
            if !suggestions.isEmpty || medication.posologia.contains("__") {
                PosologyButtons(medication: medication, suggestions: suggestions, onUse: { use($0, for: medication, among: suggestions) },
                    onHide: { posologies?.hide($0) }, onPreview: { preview = $0.map { (medication.id, $0) } })
            }
            typeChoice(medication)
            if medication.assistance == nil, medication.catalog == nil, !medication.concentracao.isEmpty || !medication.forma.isEmpty {
                Text([medication.concentracao, medication.forma].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            MedicationSections(medication: item, recipeType: medication.recipeOverride ?? medication.assistance?.recipeType ?? "SIMPLE",
                onUse: { plan in use(PosologySuggestion(calculated: plan), for: medication, among: suggestions) }) {
                VStack(alignment: .leading, spacing: 12) { Form {
                    Picker("Receituário", selection: Binding(get: { medication.recipeOverride ?? "AUTO" }, set: { item.recipeOverride.wrappedValue = $0 == "AUTO" ? nil : $0 })) {
                        Text("Automático pela apresentação").tag("AUTO")
                        ForEach(["SIMPLE"] + SNCRNumbering.types, id: \.self) { Text(CockpitPrescription.names[$0] ?? $0).tag($0) }
                    }
                    TextField("Concentração", text: item.concentracao)
                    TextField("Forma farmacêutica", text: item.forma)
                    TextField("Unidade", text: item.unidade)
                    if medication.assistance?.recipeType == "NRT" || medication.recipeOverride == "NRT" {
                        TextField("Tempo de tratamento", text: item.tempo)
                        TextField("Outras orientações", text: item.orientacoes)
                    }
                }.frame(maxWidth: 420, alignment: .leading)
                    if let entry = medication.assistance, entry.matches(medication) { SuggestionSources(entry: entry) }
                }
            }.font(.callout)
            Divider()
        }
    }
    private func patientField(_ label: String, _ key: WritableKeyPath<CockpitPrescription.Person, String>) -> some View {
        TextField(label, text: Binding(get: { composition.draft.paciente[keyPath: key] }, set: { composition.draft.paciente[keyPath: key] = $0 }))
            .accessibilityLabel(label)
    }
    private var details: some View {
        Form {
            Section("Paciente") {
                patientField("Nome", \.nome)
                patientField("CPF", \.documento)
                patientField("Nascimento (AAAA-MM-DD)", \.nascimento)
                patientField("Endereço completo", \.endereco)
                patientField("Cidade", \.cidade)
                patientField("UF", \.uf)
                patientField("Sexo (F/M, quando exigido)", \.sexo)
                patientField("Telefone", \.telefone)
                patientField("CID, quando exigido", \.cid)
            }
            Section("Médico e consultório") {
                TextField("Nome do médico", text: draftField(\.prescriber.nome))
                TextField("CPF do médico", text: draftField(\.prescriber.cpf))
                TextField("CRM", text: draftField(\.prescriber.crm))
                TextField("UF do CRM", text: draftField(\.prescriber.uf))
                TextField("Endereço do consultório", text: draftField(\.emitente.endereco))
                TextField("Cidade", text: draftField(\.emitente.cidade))
                TextField("UF", text: draftField(\.emitente.uf))
                TextField("Telefone do consultório", text: draftField(\.emitente.telefone))
                if composition.draft.medications.contains(where: { ($0.recipeOverride ?? $0.assistance?.recipeType) == "NRT" }) {
                    TextField("Especialidade", text: draftField(\.emitente.especialidade))
                    TextField("Cadastro do prescritor de talidomida", text: draftField(\.emitente.cadastro))
                    Toggle("Incluir responsável", isOn: Binding(get: { composition.draft.includesGuardian }, set: { composition.draft.includesGuardian = $0 }))
                    if composition.draft.includesGuardian {
                        TextField("Nome do responsável", text: draftField(\.responsavel.nome))
                        TextField("Documento do responsável", text: draftField(\.responsavel.documento))
                        TextField("Endereço do responsável", text: draftField(\.responsavel.endereco))
                        TextField("Telefone do responsável", text: draftField(\.responsavel.telefone))
                    }
                }
            }
            Text("Ajustes aqui valem para esta emissão. O cadastro permanece como foi salvo.").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: 560).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
    }
    private func draftField(_ key: WritableKeyPath<CockpitPrescription, String>) -> Binding<String> {
        Binding(get: { composition.draft[keyPath: key] }, set: { composition.draft[keyPath: key] = $0 })
    }
}
