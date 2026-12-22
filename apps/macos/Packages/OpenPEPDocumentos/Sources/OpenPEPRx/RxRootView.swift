// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPAssinador
import OpenPEPDocumentos
import SwiftUI

public struct RxRootView: View {
    enum Place: Hashable { case compose, patients, documents, numbers, signer }
    @Bindable var model: RxModel
    @State private var place: Place? = .compose
    public init(model: RxModel) { self.model = model }
    init(model: RxModel, place: Place) { self.model = model; _place = State(initialValue: place) }

    public var body: some View {
        NavigationSplitView {
            List(selection: $place) {
                Label("Nova emissão", systemImage: "square.and.pencil").tag(Place.compose)
                Label("Pacientes", systemImage: "person.2").tag(Place.patients)
                Label("Documentos", systemImage: "doc.text").tag(Place.documents)
                Label("Meus números", systemImage: "number").badge(model.pending.count).tag(Place.numbers)
                Label("Assinador", systemImage: "signature").tag(Place.signer)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    HStack {
                        Text(model.doctor.displayName.isEmpty ? "Seus dados" : model.doctor.displayName).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 8)
                        SettingsLink { Label("Ajustes", systemImage: "gearshape") }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Ajustes (⌘,)")
                    }.padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            VStack(spacing: 0) {
                // The Assinador signs any PDF for real, with nothing of the prescriber or of the rehearsal.
                if place != .signer, model.environment == .homologation {
                    Label("Ensaio: os documentos saem marcados e não têm validade clínica.", systemImage: "testtube.2")
                        .font(.callout).frame(maxWidth: .infinity).padding(.vertical, 7).background(Color.orange.opacity(0.14))
                }
                if place != .signer, !model.prescriber.isComplete {
                    HStack {
                        Text("Preencha seus dados para começar a emitir.")
                        SettingsLink { Text("Abrir Ajustes…") }
                    }.font(.callout).frame(maxWidth: .infinity).padding(.vertical, 7).background(Color.accentColor.opacity(0.1))
                }
                switch place ?? .compose {
                case .compose: RxComposeView(model: model)
                case .patients: RxPatientsView(model: model) { place = .compose }
                case .documents: RxDocumentsView(model: model) { place = .compose }
                case .numbers: NumbersView(desk: model.desk, prescriber: model.prescriber, cnpjPlace: "Ajustes › Emissão",
                    pendingHelp: "O número já está separado para cada receita. Continue de onde parou ou inutilize.",
                    onResume: { model.resume($0); place = .compose }, onGiveUp: { try model.giveUp($0) })
                case .signer: AssinadorView(note: "Para qualquer documento, inclusive pessoal. Nada é ligado a um paciente nem guardado em Documentos.")
                }
            }
        }
        .frame(minWidth: 980, minHeight: 680)
        .alert("OpenPEP Rx", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: { Text(model.message ?? "") }
    }
}

public struct RxSettingsView: View {
    @Bindable var model: RxModel
    @AppStorage private var cnpj: String
    @AppStorage private var format: String
    @State private var confirms: SNCREnvironment?
    @State private var error: String?
    enum Pane { case doctor, issuing }
    @State private var pane: Pane
    @State private var doctor: DoctorProfile
    @AppStorage private var findsAddress: Bool
    @State private var confirmsClosing = false
    @Environment(\.dismiss) private var dismiss
    public init(model: RxModel) { self.init(model: model, pane: .doctor) }
    init(model: RxModel, pane: Pane) {
        self.model = model; _pane = State(initialValue: pane); _doctor = State(initialValue: model.doctor)
        _findsAddress = AppStorage(wrappedValue: false, RxModel.postalCodeKey, store: model.defaults)
        _cnpj = AppStorage(wrappedValue: "", NumbersView.cnpjKey, store: model.defaults)
        _format = AppStorage(wrappedValue: SignatureProfile.Format.cms.rawValue, RxModel.formatKey, store: model.defaults)
    }
    public var body: some View {
        TabView(selection: $pane) {
            Tab("Dados do médico", systemImage: "person.text.rectangle", value: Pane.doctor) {
                closable { ScrollView { DoctorProfileSettingsView(defaults: model.defaults, postalCodeSearch: PostalCodeLookup.fetch, postalCodeAllowed: $findsAddress,
                    draft: $doctor, onSave: model.doctorSaved).padding(24) } }
            }
            Tab("Emissão", systemImage: "checkmark.seal", value: Pane.issuing) {
                closable { Form {
                    Section("Ambiente") {
                        Picker("Documentos", selection: Binding(get: { model.environment }, set: { if $0 != model.environment { confirms = $0 } })) {
                            Text("Ensaio").tag(SNCREnvironment.homologation)
                            Text("Produção").tag(SNCREnvironment.production)
                        }.pickerStyle(.segmented)
                        Text("Em ensaio, os documentos saem marcados e os números são de homologação. Em produção, exigem cadastro completo e certificado ICP-Brasil conferido.")
                            .font(.callout).foregroundStyle(.secondary)
                        if let error { Text(error).foregroundStyle(.red) }
                    }
                    Section("Assinatura") {
                        Picker("Formato", selection: $format) {
                            Text("CMS (padrão)").tag(SignatureProfile.Format.cms.rawValue)
                            Text("PAdES AD-RB").tag(SignatureProfile.Format.pades.rawValue)
                        }
                        Text("Nos dois formatos, o PDF leva a identificação de documento de saúde e não aceita alterações depois de assinado. Confira um PDF seu em validar.iti.gov.br antes de adotar um formato.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Section("SNCR") {
                        TextField("CNPJ do mantenedor da ferramenta", text: $cnpj, prompt: Text("00.000.000/0000-00"))
                        Text("A Anvisa pede este CNPJ só nas faixas de controle especial e de retenção.").font(.callout).foregroundStyle(.secondary)
                    }
                }.formStyle(.grouped) }
            }
        }
        .frame(width: 760, height: 680)
        .confirmationDialog("Fechar sem salvar os dados do médico?", isPresented: $confirmsClosing, titleVisibility: .visible) {
            Button("Descartar alterações", role: .destructive) {
                doctor = model.doctor
                // The window refuses to close while this question is still attached to it.
                Task { try? await Task.sleep(for: .milliseconds(400)); dismiss() }
            }
            Button("Continuar editando", role: .cancel) { pane = .doctor }
        } message: { Text("Há alterações em Dados do médico que ainda não foram salvas.") }
        .confirmationDialog(confirms == .production ? "Ativar a produção neste Mac?" : "Voltar ao ensaio?",
            isPresented: Binding(get: { confirms != nil }, set: { if !$0 { confirms = nil } }), titleVisibility: .visible) {
            Button(confirms == .production ? "Ativar produção" : "Usar ensaio") {
                if let next = confirms { do { try model.use(next); error = nil } catch { self.error = error.localizedDescription } }
                confirms = nil
            }
        } message: {
            Text(confirms == .production ? "Os documentos passam a sair sem a marca de ensaio e os números do SNCR são reais. A responsabilidade pela emissão é do profissional."
                : "Os documentos voltam a sair marcados como ensaio. Os números de produção continuam guardados.")
        }
    }
    /// macOS closes this window by its red button only; "Fechar" also protects what was not saved.
    private func closable(_ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            content().frame(maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button("Fechar") { if doctor == model.doctor { dismiss() } else { confirmsClosing = true } }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 20).padding(.vertical, 12)
        }
    }
}
