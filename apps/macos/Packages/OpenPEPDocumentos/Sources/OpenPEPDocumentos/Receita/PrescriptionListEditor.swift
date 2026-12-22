// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The editable list of a prescription: medications, doses and the data printed for patient and doctor.
public struct PrescriptionListEditor: View {
    @Binding public var composition: UnifiedPrescription
    public let catalog: CockpitMedicationCatalog?
    @Binding public var showsDetails: Bool
    @Binding public var error: String?
    @State private var searching: UUID?
    @State private var confirmingSimple: CockpitPrescription.Medication?
    @State private var pendingSelection: (UUID, CockpitMedicationCatalog.Entry)?

    public init(composition: Binding<UnifiedPrescription>, catalog: CockpitMedicationCatalog?, showsDetails: Binding<Bool>, error: Binding<String?>) {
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
                if let (id, entry) = pendingSelection {
                    Button("Trocar medicamento") { choose(entry, id: id); pendingSelection = nil }
                }
            }
        .confirmationDialog("Emitir \(confirmingSimple?.nome ?? "") em receita simples?", isPresented: Binding(
            get: { confirmingSimple != nil }, set: { if !$0 { confirmingSimple = nil } }), titleVisibility: .visible) {
                if let item = confirmingSimple {
                    Button("Usar receita simples") { medicationBinding(item.id).recipeOverride.wrappedValue = "SIMPLE"; error = nil; confirmingSimple = nil }
                }
            } message: { Text("Confirme que ele não exige retenção, notificação ou controle especial. A escolha vale só para este nome e pode ser desfeita em Mais opções.") }
    }
    /// "Receita simples" was chosen for a name; another name needs the check again.
    private func nameBinding(_ item: Binding<CockpitPrescription.Medication>) -> Binding<String> {
        Binding(get: { item.wrappedValue.nome }, set: { name in
            var next = item.wrappedValue
            if next.nome != name, next.recipeOverride == "SIMPLE" { next.recipeOverride = nil }
            next.nome = name; item.wrappedValue = next
        })
    }
    /// Shown after a review stopped: the way out is next to the medication, not only in "Mais opções".
    @ViewBuilder private func typeChoice(_ medication: CockpitPrescription.Medication) -> some View {
        if error != nil, let catalog {
            let names = UnifiedPrescription.lookalikes(of: medication, catalog: catalog)
            if !names.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("O nome tem uma palavra em comum com itens de receituário especial: " + names.prefix(3).joined(separator: "; ") + (names.count > 3 ? "; e outros \(names.count - 3)" : "") + ".")
                    HStack {
                        Button("Escolher apresentação…") { searching = medication.id }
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
    private func choose(_ entry: CockpitMedicationCatalog.Entry, id: UUID) {
        do { try composition.choose(entry, for: id); error = nil }
        catch { self.error = error.localizedDescription }
    }
    private func medicationRow(_ medication: CockpitPrescription.Medication) -> some View {
        let item = medicationBinding(medication.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("Medicamento", text: nameBinding(item), axis: .vertical).lineLimit(1...3).font(.title3.weight(.semibold))
                            .textFieldStyle(.roundedBorder).controlSize(.large)
                            .accessibilityLabel("Medicamento").onSubmit { searching = medication.id }
                        Button("Buscar medicamento e apresentação", systemImage: "magnifyingglass") { searching = medication.id }
                            .labelStyle(.iconOnly).controlSize(.large).help("Buscar medicamento e apresentação")
                            .popover(isPresented: Binding(get: { searching == medication.id }, set: { if !$0 { searching = nil } })) {
                                if let catalog {
                                    UnifiedMedicationSearch(query: medication.nome, catalog: catalog, onAssisted: { entry in
                                        searching = nil
                                        if !medication.posologia.isEmpty, medication.assistance?.id != entry.id { pendingSelection = (medication.id, entry) }
                                        else { choose(entry, id: medication.id) }
                                    }, onCatalog: { entry in
                                        // CMED selection creates a new item; never carry a dose to a different presentation.
                                        var next = CockpitPrescription.Medication(id: medication.id)
                                        next.nome = entry.prescriptionName; next.catalog = entry.metadata
                                        if medication.posologia.isEmpty { item.wrappedValue = next; searching = nil }
                                        else { error = "Adicione o novo medicamento em outra linha para preservar a posologia atual."; searching = nil }
                                    })
                                }
                            }
                    }
                    TextField("Posologia — escreva livremente ou use um atalho abaixo", text: item.posologia, axis: .vertical)
                        .lineLimit(3...12).textFieldStyle(.roundedBorder).controlSize(.large)
                        .accessibilityLabel("Posologia")
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Quantidade").font(.caption).foregroundStyle(.secondary)
                    TextField("Qtd.", text: item.quantidade).textFieldStyle(.roundedBorder).accessibilityLabel("Quantidade")
                    Text(medication.unidade).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if composition.draft.medications.count > 1 {
                        Button(role: .destructive) { composition.draft.medications.removeAll { $0.id == medication.id } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).accessibilityLabel("Remover " + medication.nome)
                    }
                }.frame(width: 95)
            }
            typeChoice(medication)
            if let catalog {
                CockpitMedicationAssistanceView(medication: item, catalog: catalog,
                    recipeType: medication.recipeOverride ?? medication.assistance?.recipeType ?? "SIMPLE",
                    keepsSelection: true, showsSearch: false, compact: true) { entry in choose(entry, id: medication.id) }
            }
            if !medication.concentracao.isEmpty || !medication.forma.isEmpty {
                Text([medication.concentracao, medication.forma].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Mais opções") {
                Form {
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
                }.frame(maxWidth: 420).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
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

private struct UnifiedMedicationSearch: View {
    @State var query: String
    let catalog: CockpitMedicationCatalog
    let onAssisted: (CockpitMedicationCatalog.Entry) -> Void
    let onCatalog: (MedicationCatalog.Entry) -> Void
    @State private var general: MedicationCatalog?
    @State private var catalogError: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Medicamento ou nome comercial", text: $query).textFieldStyle(.roundedBorder).controlSize(.large)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(catalog.search(query, type: "")) { entry in
                        Button { onAssisted(entry) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.name).font(.headline)
                                Text(entry.presentation).font(.callout)
                                Text(CockpitPrescription.names[entry.recipeType] ?? entry.recipeType).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                    ForEach(general?.search(query, includesHospital: false) ?? []) { entry in
                        Button { onCatalog(entry) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.name).font(.headline)
                                Text(entry.presentation).font(.callout)
                                Text(entry.substance).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                    if query.count < 2 { Text("Digite pelo menos duas letras para buscar.").foregroundStyle(.secondary) }
                    if let catalogError { Text(catalogError).font(.caption).foregroundStyle(.secondary) }
                }
            }.frame(height: 350)
        }.padding(16).frame(width: 520)
        .task {
            do { general = try await Task.detached { try await MedicationCatalog.load() }.value }
            catch { catalogError = "Catálogo geral indisponível. A busca assistida local continua disponível." }
        }
    }
}
