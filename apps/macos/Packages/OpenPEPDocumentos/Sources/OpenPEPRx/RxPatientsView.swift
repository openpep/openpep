// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPDocumentos
import SwiftUI

struct RxPatientsView: View {
    @Bindable var model: RxModel
    let onCompose: () -> Void
    @State private var query = ""
    @State private var selected: UUID?
    @State private var editing: RxPatient?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                TextField("Buscar por nome ou CPF", text: $query).textFieldStyle(.roundedBorder).padding(12)
                List(model.store.patients(matching: query), selection: $selected) { patient in
                    VStack(alignment: .leading) {
                        Text(patient.document.name)
                        Text(RxPatientsView.subtitle(patient)).font(.caption).foregroundStyle(.secondary)
                    }.tag(patient.id)
                }
            }.frame(minWidth: 240, idealWidth: 280, maxWidth: 380)
            Group {
                if let patient = model.store.patient(selected) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(patient.document.name).font(.title2.weight(.semibold))
                            Spacer()
                            Button("Editar…") { editing = patient }
                            Button("Nova emissão") { compose(patient) }.buttonStyle(.borderedProminent)
                        }
                        Text([RxPatientsView.subtitle(patient), patient.document.phone, patient.email].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                        Divider()
                        Text("Documentos").font(.headline)
                        RxRecordList(model: model, records: model.store.records(of: patient.id), showsPatient: false, onCompose: onCompose)
                    }.padding(24)
                } else {
                    ContentUnavailableView("Nenhum paciente selecionado", systemImage: "person.2",
                        description: Text("Escolha um paciente na lista ou cadastre um novo."))
                }
            }.frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Pacientes")
        .toolbar { Button("Novo paciente", systemImage: "person.badge.plus") { editing = RxPatient() }.labelStyle(.titleAndIcon) }
        .sheet(item: $editing) { patient in RxPatientEditor(model: model, patient: patient) { saved in selected = saved?.id ?? selected; editing = nil } }
    }
    private func compose(_ patient: RxPatient) {
        do { try model.choose(patient); onCompose() } catch { model.message = error.localizedDescription }
    }
    static func subtitle(_ patient: RxPatient) -> String {
        let birth = PatientDateText.displayValue(fromStorage: patient.document.birthDate)
        return [patient.document.cpf.isEmpty ? "" : "CPF " + patient.document.cpf, birth.isEmpty ? "" : "nascimento " + birth].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct RxPatientEditor: View {
    let model: RxModel
    @State var patient: RxPatient
    let onClose: (RxPatient?) -> Void
    @State private var birth: String
    @State private var error: String?
    init(model: RxModel, patient: RxPatient, onClose: @escaping (RxPatient?) -> Void) {
        self.model = model; _patient = State(initialValue: patient); self.onClose = onClose
        _birth = State(initialValue: PatientDateText.displayValue(fromStorage: patient.document.birthDate))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.store.patient(patient.id) == nil ? "Novo paciente" : "Editar paciente").font(.title2)
            Form {
                TextField("Nome completo", text: $patient.document.name)
                TextField("CPF", text: formatted($patient.document.cpf, PatientInputText.cpf))
                TextField("Nascimento", text: formatted($birth, PatientInputText.date), prompt: Text("dd/mm/aaaa"))
                Picker("Sexo", selection: $patient.document.sex) {
                    Text("Não informado").tag("")
                    Text("Feminino").tag("F")
                    Text("Masculino").tag("M")
                }
                TextField("Telefone", text: formatted($patient.document.phone, PatientInputText.brazilianPhone))
                TextField("E-mail", text: $patient.email)
                TextField("Endereço", text: $patient.document.address, prompt: Text("rua, número, complemento e bairro"))
                TextField("Cidade", text: $patient.document.city)
                Picker("UF", selection: $patient.document.state) {
                    Text("").tag("")
                    ForEach(CockpitPrescription.states, id: \.self) { Text($0).tag($0) }
                }
            }
            Text("Só o nome é obrigatório aqui. Alguns receituários pedem mais; o app avisa na revisão.").font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancelar") { onClose(nil) }.keyboardShortcut(.cancelAction)
                Button("Salvar") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 520)
    }
    private func formatted(_ text: Binding<String>, _ format: @escaping (String) -> String) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { text.wrappedValue = format($0) })
    }
    private func save() {
        do {
            if birth.isEmpty { patient.document.birthDate = "" }
            else {
                guard let stored = PatientDateText.storageValue(fromDisplay: birth) else { throw CockpitError.message("Confira a data de nascimento.") }
                patient.document.birthDate = stored
            }
            try model.save(patient); onClose(patient)
        } catch { self.error = error.localizedDescription }
    }
}
