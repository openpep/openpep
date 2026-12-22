// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPAssinador
import OpenPEPDocumentos
import SwiftUI

struct RxComposeView: View {
    @Bindable var model: RxModel
    static let sections: [ConsultationTextSection] = [.prescription, .certificate, .exams, .guidance, .custom]
    @State private var section = ConsultationTextSection.prescription
    @State private var showsDetails = false
    @State private var error: String?
    @State private var reviewing = false
    @State private var picking = false
    @State private var query = ""
    @State private var editing: RxPatient?
    @State private var naming = false
    @State private var templateName = ""
    @State private var confirmsClear = false
    @State private var renewing = false

    var body: some View {
        Group {
            if !model.reviewing.isEmpty { RxReviewView(model: model) } else { editor }
        }
        .navigationTitle(model.reviewing.isEmpty ? "Nova emissão" : "Revisar e assinar")
        .sheet(item: $editing) { patient in
            RxPatientEditor(model: model, patient: patient) { saved in
                editing = nil
                if let saved { choose(saved) }
            }
        }
    }
    private var editor: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { picking = true } label: {
                    Label(model.patient?.document.name ?? "Escolher paciente", systemImage: "person.crop.circle")
                }.controlSize(.large).popover(isPresented: $picking) { patientPicker }
                if let patient = model.patient { Text(RxPatientsView.subtitle(patient)).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                if let patient = model.patient, !model.renewals(of: patient.id).isEmpty, !renewing {
                    Button("Renovar receita…") { section = .prescription; renewing = true }
                }
                Button("Limpar") { confirmsClear = true }.disabled(model.composition == RxComposition())
                Button { review() } label: { Text("Revisar e assinar…") }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(reviewing || model.patient == nil || model.composition.isEmpty)
            }.padding(20)
            Picker("Documento", selection: $section) {
                ForEach(Self.sections) { item in Text(item.label + (hasText(item) ? " •" : "")).tag(item) }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20)
            if let error { Text(error).foregroundStyle(.red).padding(.horizontal, 20).padding(.top, 12) }
            ScrollView {
                Group {
                    if model.patient == nil {
                        ContentUnavailableView("Comece pelo paciente", systemImage: "person.crop.circle.badge.plus",
                            description: Text("Busque no cadastro ou inclua um novo em Escolher paciente.")).padding(.top, 60)
                    } else if section == .prescription { prescription } else { text }
                }.padding(20).frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity)
            }
            if reviewing { ProgressView("Montando os documentos…").controlSize(.small).padding(12) }
        }
        .confirmationDialog("Limpar esta emissão?", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("Limpar", role: .destructive) { model.clear(); error = nil; renewing = false }
        } message: { Text("O que foi escrito e ainda não foi assinado será descartado. Os documentos assinados continuam guardados.") }
        .alert("Salvar como modelo", isPresented: $naming) {
            TextField("Nome do modelo", text: $templateName)
            Button("Salvar") {
                do { try model.store.save(RxTemplate(section: section, name: templateName, title: section == .custom ? model.composition.customTitle : "", text: model.composition.texts[section] ?? "")) }
                catch { self.error = error.localizedDescription }
            }
            Button("Cancelar", role: .cancel) {}
        }
    }
    private func hasText(_ item: ConsultationTextSection) -> Bool {
        item == .prescription ? !(model.composition.prescription?.text ?? "").isEmpty : !(model.composition.texts[item] ?? "").isEmpty
    }
    private var patientPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Buscar por nome ou CPF", text: $query).textFieldStyle(.roundedBorder)
            List(model.store.patients(matching: query)) { patient in
                Button { choose(patient) } label: {
                    VStack(alignment: .leading) {
                        Text(patient.document.name)
                        Text(RxPatientsView.subtitle(patient)).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }.buttonStyle(.plain)
            }.frame(height: 260)
            Button("Cadastrar paciente…", systemImage: "plus") {
                picking = false
                editing = RxPatient(document: DocumentPatient(name: query.rangeOfCharacter(from: .decimalDigits) == nil ? query : ""))
            }
        }.padding(14).frame(width: 360)
    }
    private func choose(_ patient: RxPatient) {
        picking = false; query = ""; renewing = false
        do { try model.choose(patient); error = nil } catch { self.error = error.localizedDescription }
    }
    @ViewBuilder private var prescription: some View {
        if let patient = model.patient {
            PrescriptionRenewalPanel(renewals: model.renewals(of: patient.id), list: model.composition.prescription?.draft.medications ?? [],
                catalog: model.catalog, isOpen: $renewing) { try model.renew($0, keeping: $1) }
                .id(patient.id).padding(.bottom, 12)
        }
        if let shown = model.composition.prescription {
            // "Limpar" removes the prescription while the editor is still on screen: it reads the last one and writes nothing back.
            PrescriptionListEditor(composition: Binding(get: { model.composition.prescription ?? shown },
                set: { if model.composition.prescription != nil { model.composition.prescription = $0 } }),
                catalog: model.catalog, showsDetails: $showsDetails, error: $error,
                posologies: PosologySource(suggestions: model.suggestions, hide: model.hide))
            Text("Uma lista só: na revisão, cada medicamento vai para o receituário que a apresentação exige.").font(.callout).foregroundStyle(.secondary)
        }
    }
    private var sectionText: Binding<String> {
        Binding(get: { model.composition.texts[section] ?? "" }, set: { model.composition.texts[section] = $0 })
    }
    private var text: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Menu("Modelos") {
                    let own = model.store.templates.filter { $0.section == section }
                    ForEach(own) { template in Button(template.name) { use(template.text, title: template.title) } }
                    if !own.isEmpty { Divider() }
                    ForEach(ConsultationExampleTemplates.examples(for: section)) { example in Button(example.name) { use(example.text, title: section == .custom ? example.name : "") } }
                    if !own.isEmpty {
                        Divider()
                        Menu("Excluir modelo") {
                            ForEach(own) { template in Button(template.name, role: .destructive) { do { try model.store.removeTemplate(template.id) } catch { self.error = error.localizedDescription } } }
                        }
                    }
                }.fixedSize()
                Button("Salvar como modelo…") { templateName = ""; naming = true }.disabled(sectionText.wrappedValue.isEmpty)
            }
            if section == .certificate {
                CertificateWordingEditor(patientName: model.patient?.document.name ?? "", diagnoses: []) { text in use(text, title: "") }
            }
            if section == .custom {
                TextField("Título do documento", text: Binding(get: { model.composition.customTitle }, set: { model.composition.customTitle = $0 }))
                    .textFieldStyle(.roundedBorder).font(.title3.weight(.semibold))
            }
            TextEditor(text: sectionText).font(.body).frame(minHeight: 320).padding(6)
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(.separator) }
                .accessibilityLabel(section.label)
        }
    }
    /// Never writes over what is there: a template goes after it.
    private func use(_ text: String, title: String) {
        let current = sectionText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        sectionText.wrappedValue = current.isEmpty ? text : current + "\n\n" + text
        if section == .custom, model.composition.customTitle.isEmpty { model.composition.customTitle = title }
    }
    private func review() {
        reviewing = true; error = nil
        Task { @MainActor in
            defer { reviewing = false }
            do { try await model.review() } catch { self.error = error.localizedDescription }
        }
    }
}

/// Each document on its own: read it, approve it, sign it.
struct RxReviewView: View {
    @Bindable var model: RxModel
    @State private var selected: UUID?
    @State private var preview: Data?
    @State private var term: Data?
    @State private var approved: Set<UUID> = []
    @State private var issuing: RxIssuing?
    @State private var delivering: [RxRecord]?
    @State private var busy = false
    @State private var error: String?

    private var draft: RxDraft? { model.reviewing.first { $0.id == selected } ?? model.reviewing.first }
    private var signed: [RxRecord] { model.reviewing.compactMap(model.record) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Voltar", systemImage: "chevron.left") { model.leaveReview() }.disabled(busy)
                Spacer()
                if !signed.isEmpty { Button("Enviar…", systemImage: "paperplane") { delivering = signed } }
                if signed.count == model.reviewing.count {
                    Button("Concluir") { model.conclude() }.buttonStyle(.borderedProminent)
                }
            }.padding(16)
            Divider()
            HSplitView {
                List(model.reviewing, selection: Binding(get: { draft?.id }, set: { selected = $0 })) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.title)
                            Text(item.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        if model.record(item) != nil { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).accessibilityLabel("Assinado") }
                    }.tag(item.id)
                }.frame(minWidth: 220, idealWidth: 260, maxWidth: 340)
                if let draft { detail(draft) }
            }
        }
        .task(id: draft?.id) { await load() }
        .sheet(item: $issuing) { item in signing(item) }
        .sheet(isPresented: Binding(get: { delivering != nil }, set: { if !$0 { delivering = nil } })) {
            if let records = delivering { RxDeliveryView(model: model, records: records) { delivering = nil } }
        }
    }
    private func detail(_ draft: RxDraft) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let preview { ClinicalPDFPreview(data: preview).id(preview).frame(maxHeight: .infinity) }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            if model.kept.contains(draft.id) {
                Label("A lista mudou depois que este documento foi assinado ou recebeu número. Vale o que está aqui; para outro conteúdo, inutilize o número em Meus números ou inclua um novo medicamento.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            if term != nil { Text("Acompanha um termo de consentimento, guardado junto do documento.").font(.callout).foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red) }
            if let record = model.record(draft) {
                Label("Assinado e guardado" + (record.number.map { " · número " + $0 } ?? ""), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            } else {
                HStack {
                    Toggle("Conferi este documento", isOn: Binding(get: { approved.contains(draft.id) }, set: { if $0 { approved.insert(draft.id) } else { approved.remove(draft.id) } }))
                    Spacer()
                    if let type = draft.numberedType {
                        let count = model.available(type), waiting = model.pending.contains { $0.documentID == draft.id }
                        Text(waiting ? "Número já reservado" : count == 0 ? "Sem números deste tipo: veja Meus números" : "\(count) números disponíveis")
                            .font(.callout).foregroundStyle(count == 0 && !waiting ? .red : .secondary)
                    }
                    Button(draft.numberedType == nil ? "Assinar…" : "Reservar número e assinar…") { issue(draft) }
                        .buttonStyle(.borderedProminent).disabled(busy || !approved.contains(draft.id) || preview == nil)
                }
            }
        }.padding(16).frame(minWidth: 480, maxWidth: .infinity)
    }
    private func signing(_ item: RxIssuing) -> some View {
        var view = LocalDocumentSigningView(title: item.draft.title, pdf: item.pdf,
            subtitle: (item.number.map { "Número \($0) · " } ?? "") + (item.environment == .production ? "Produção" : "Ensaio, sem validade clínica"),
            onSigned: { try model.finish(item, signed: $0) },
            onClose: { issuing = nil; Task { await load() } })
        view.profile = item.profile
        view.onWillSign = { try model.willSign(item, with: $0) }
        return view.frame(width: 860, height: 760)
    }
    private func load() async {
        guard let draft else { return }
        preview = nil; term = nil; error = nil
        do {
            if let record = model.record(draft) { preview = try model.store.pdf(record); term = try model.store.term(record) }
            else {
                let result = try await model.composer.render(draft, number: nil, doctor: model.doctor, environment: model.environment)
                guard draft.id == self.draft?.id else { return }
                preview = result.pdf; term = result.term
            }
        } catch { self.error = error.localizedDescription }
    }
    private func issue(_ draft: RxDraft) {
        busy = true; error = nil
        Task { @MainActor in
            defer { busy = false }
            do { issuing = try await model.prepare(draft) } catch { self.error = error.localizedDescription }
        }
    }
}
