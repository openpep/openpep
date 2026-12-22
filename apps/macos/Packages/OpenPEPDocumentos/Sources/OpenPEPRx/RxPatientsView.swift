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
    @AppStorage private var findsAddress: Bool
    @FocusState private var nameFocused: Bool
    @State private var error: String?
    init(model: RxModel, patient: RxPatient, onClose: @escaping (RxPatient?) -> Void) {
        self.model = model; _patient = State(initialValue: patient); self.onClose = onClose
        _findsAddress = AppStorage(wrappedValue: false, RxModel.postalCodeKey, store: model.defaults)
        _birth = State(initialValue: PatientDateText.displayValue(fromStorage: patient.document.birthDate))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.store.patient(patient.id) == nil ? "Novo paciente" : "Editar paciente").font(.title2)
            DoctorProfileField("Nome completo", text: $patient.document.name).focused($nameFocused)
            HStack(alignment: .top, spacing: 16) {
                DoctorProfileField("CPF", text: $patient.document.cpf, prompt: "000.000.000-00", formatter: PatientInputText.cpf, issue: DoctorProfileInput.cpfIssue(patient.document.cpf))
                DoctorProfileField("Nascimento", text: $birth, prompt: "dd/mm/aaaa", formatter: PatientInputText.date)
                // Text, like UF: with the keyboard navigation of macOS as it comes, Tab skips menus.
                DoctorProfileField("Sexo", text: $patient.document.sex, prompt: "F ou M", formatter: { String($0.uppercased().filter { "FM".contains($0) }.suffix(1)) }).frame(maxWidth: 80)
            }
            HStack(alignment: .top, spacing: 16) {
                DoctorProfileField("Telefone", text: $patient.document.phone, prompt: "(00) 00000-0000", formatter: PatientInputText.brazilianPhone)
                DoctorProfileField("E-mail", text: $patient.email, prompt: "nome@exemplo.com")
            }
            PostalAddressFields(address: $patient.postal, search: PostalCodeLookup.fetch, allowed: $findsAddress)
            Text("Só o nome é obrigatório aqui. Alguns receituários pedem mais; o app avisa na revisão.").font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancelar") { onClose(nil) }.keyboardShortcut(.cancelAction)
                Button("Salvar") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 640).onAppear { nameFocused = true }
    }
    private func save() {
        do {
            if birth.isEmpty { patient.document.birthDate = "" }
            else {
                guard let stored = PatientDateText.storageValue(fromDisplay: birth) else { throw CockpitError.message("Confira a data de nascimento.") }
                patient.document.birthDate = stored
            }
            if let issue = DoctorProfileInput.stateIssue(patient.postal.state) ?? DoctorProfileInput.cepIssue(patient.postal.postalCode) { throw CockpitError.message(issue + ".") }
            try model.save(patient); onClose(patient)
        } catch { self.error = error.localizedDescription }
    }
}
