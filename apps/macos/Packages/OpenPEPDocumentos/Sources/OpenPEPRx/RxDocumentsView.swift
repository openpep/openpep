// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPAssinador
import OpenPEPDocumentos
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct RxDocumentsView: View {
    @Bindable var model: RxModel
    let onCompose: () -> Void
    @State private var query = ""
    private var records: [RxRecord] {
        let words = PatientSearch.normalize(query).split(separator: " ")
        return model.store.records.filter { record in
            let text = PatientSearch.normalize([record.draft.patient.name, record.draft.title, record.draft.summary, record.number ?? ""].joined(separator: " "))
            return words.allSatisfy { text.contains($0) }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Buscar por paciente, documento, medicamento ou número", text: $query).textFieldStyle(.roundedBorder)
            if !model.store.unreadable.isEmpty {
                Label("\(model.store.unreadable.count) documento(s) guardado(s) não puderam ser lidos e foram preservados no disco.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            RxRecordList(model: model, records: records, showsPatient: true, onCompose: onCompose)
        }.padding(20).navigationTitle("Documentos")
    }
}

struct RxRecordList: View {
    @Bindable var model: RxModel
    let records: [RxRecord]
    let showsPatient: Bool
    let onCompose: () -> Void
    @State private var opened: RxRecord?
    @State private var delivering: RxRecord?

    var body: some View {
        if records.isEmpty { Text("Nenhum documento assinado.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
        else {
            List(records) { record in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.draft.title + (showsPatient ? " · " + record.draft.patient.name : ""))
                        Text([record.signedAt.formatted(date: .numeric, time: .shortened), record.number.map { "nº " + $0 } ?? "",
                              record.environment == .production ? "" : "ensaio", record.format.map { $0 == SignatureProfile.Format.pades.rawValue ? "PAdES" : "CMS" } ?? "", record.draft.summary].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("Abrir") { opened = record }
                    Button("Enviar…") { delivering = record }
                    Button("Repetir") { do { try model.repeatDocument(record); onCompose() } catch { model.message = error.localizedDescription } }
                        .help("Começar outra emissão com o mesmo conteúdo. Receitas controladas recebem outro número.")
                }.padding(.vertical, 4)
            }
            .sheet(item: $opened) { record in RxRecordView(model: model, record: record) { opened = nil } }
            .sheet(item: $delivering) { record in RxDeliveryView(model: model, records: [record]) { delivering = nil } }
        }
    }
}

struct RxRecordView: View {
    let model: RxModel
    let record: RxRecord
    let onClose: () -> Void
    @State private var data: Data?
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(record.draft.title).font(.title2); Spacer(); Button("Fechar", action: onClose).keyboardShortcut(.cancelAction) }
            if let data { ClinicalPDFPreview(data: data) } else { Spacer() }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                if record.termSHA256 != nil { Button("Salvar termo…") { do { try Self.save(model.store.term(record), name: "Termo - " + record.draft.title) } catch { self.error = error.localizedDescription } } }
                Button("Imprimir…") { print() }.disabled(data == nil)
                Button("Salvar cópia…") { do { try Self.save(data, name: record.draft.title) } catch { self.error = error.localizedDescription } }.disabled(data == nil)
            }
        }.padding(20).frame(width: 820, height: 760)
        .task { do { data = try model.store.pdf(record) } catch { self.error = error.localizedDescription } }
    }
    static func save(_ data: Data?, name: String) throws {
        guard let data else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.pdf]; panel.nameFieldStringValue = name + ".pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try data.write(to: url, options: .atomic)
    }
    private func print() {
        guard let data, let document = PDFDocument(data: data),
              let operation = document.printOperation(for: .shared, scalingMode: .pageScaleDownToFit, autoRotate: true) else { return }
        operation.run()
    }
}

/// Handoff only: the person completes sending in their own app.
struct RxDeliveryView: View {
    let model: RxModel
    let records: [RxRecord]
    let onClose: () -> Void
    @State private var message = "Olá, seguem os documentos da sua consulta. Em caso de dúvida, entre em contato com o consultório."
    @State private var service: NSSharingService?
    @State private var error: String?
    private var patient: RxPatient? { model.store.patient(records.first?.draft.patientID) }
    private var phone: String? { ContactDestination.whatsApp(patient?.document.phone ?? "") }
    private var email: String? { ContactDestination.email(patient?.email ?? "") }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("Enviar documentos").font(.title2); Spacer(); Button("Fechar", action: onClose).keyboardShortcut(.cancelAction) }
            Text(records.map(\.draft.title).joined(separator: ", ")).foregroundStyle(.secondary)
            if records.contains(where: { $0.environment == .homologation }) { Label("Há documento de ensaio, sem validade clínica.", systemImage: "testtube.2").foregroundStyle(.orange) }
            TextField("Mensagem", text: $message, axis: .vertical).lineLimit(3...6).textFieldStyle(.roundedBorder)
            Text("O e-mail abre com os PDFs anexados. O WhatsApp abre com a mensagem, e os PDFs aparecem no Finder para você anexar. Quem envia é você.")
                .font(.callout).foregroundStyle(.secondary)
            if email == nil || phone == nil { Text("Sem \(email == nil ? "e-mail" : "telefone")\(email == nil && phone == nil ? " e telefone" : "") no cadastro, você escolhe o destinatário no próprio aplicativo.").font(.callout).foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Abrir WhatsApp") { open { try DocumentHandoff.whatsApp(to: phone, files: $0, message: message) } }
                Button("Abrir e-mail") { open { service = try DocumentHandoff.email(to: email, files: $0, message: message, subject: "Documentos da consulta") } }.buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width: 520)
    }
    private func open(_ work: ([URL]) throws -> Void) {
        do { try work(model.deliveryFiles(records)); error = nil } catch { self.error = error.localizedDescription }
    }
}
