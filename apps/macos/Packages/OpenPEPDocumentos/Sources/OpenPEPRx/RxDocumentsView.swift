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

struct RxDeliveryView: View {
    let model: RxModel
    let records: [RxRecord]
    let onClose: () -> Void
    private var contacts: [DeliveryContact] {
        let patient = model.store.patient(records.first?.draft.patientID)
        return [DeliveryContact(channel: .email, registered: patient?.email ?? ""),
                DeliveryContact(channel: .whatsApp, registered: patient?.document.phone ?? "")].compactMap { $0 }
    }
    var body: some View {
        DocumentDeliverySheet(patientName: records.first?.draft.patient.name, documents: records.map(\.draft.title).joined(separator: ", "),
            notice: records.contains { $0.environment == .homologation } ? "Há documento de ensaio, sem validade clínica." : nil,
            contacts: contacts, requiresContact: false, files: { try model.deliveryFiles(records) }, onClose: onClose)
    }
}
