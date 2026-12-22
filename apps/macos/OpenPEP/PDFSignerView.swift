// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPAssinador
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OpenPEPDocumentos

/// The Assinador section: signs any PDF, personal documents included, with no patient. The signed copy is saved only
/// where the doctor chooses; "Enviar…" can then send it and, only when the doctor picks a patient and confirms, keep it in
/// that patient's record. It follows the OpenPEP Assinador: the whole area takes a dropped PDF, then the document fills
/// it with one bar below. The limits are the Assinador's.
struct PDFSignerView: View {
    private struct Chosen: Identifiable {
        let id = UUID()
        let name: String
        let data: Data
    }
    @State private var chosen: Chosen?
    @State private var error: String?
    @State private var dropping = false
    /// The copy saved last, which "Enviar…" attaches.
    @State private var saved: URL?
    @State private var sending = false
    /// Patients whose record already got the current signed copy.
    @State private var savedTo: Set<String> = []

    private var memory = SigningCertificateMemory.shared
    /// Active patients of the open record when it can be written; empty without one.
    private var patients: [PatientSummary] = []
    private var saveToRecord: (Data, String, PatientSummary) async -> String? = { _, _, _ in "Abra um prontuário." }
    @State private var signed: Data?

    init() {}
    init(patients: [PatientSummary], saveToRecord: @escaping (Data, String, PatientSummary) async -> String?) {
        self.patients = patients
        self.saveToRecord = saveToRecord
    }

    /// The patients "Enviar…" offers: active ones of the open record, by name, only when the record can be written.
    static func recordPatients(in summary: VaultSummary?) -> [PatientSummary] {
        guard let summary, summary.writingAllowed else { return [] }
        return summary.patients.filter { !$0.isArchived }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
    #if DEBUG
    /// Opens a synthetic PDF for hosting tests, as if it had been dropped, with their own certificate memory.
    init(previewName: String, previewPDF: Data, memory: SigningCertificateMemory) {
        _chosen = State(initialValue: Chosen(name: previewName, data: previewPDF))
        self.memory = memory
    }
    #endif

    var body: some View {
        Group {
            if let chosen {
                workspace(chosen).id(chosen.id)
            } else {
                welcome
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $sending) {
            if let saved, let chosen, let signed {
                SignedPDFSendView(file: saved, patients: patients, savedTo: savedTo,
                    onSaveToRecord: { patient in
                        let failure = await saveToRecord(signed, chosen.name, patient)
                        if failure == nil { savedTo.insert(patient.patientID) }
                        return failure
                    },
                    onClose: { sending = false })
            }
        }
        .onChange(of: chosen?.id) { _, _ in saved = nil; signed = nil; savedTo = [] }
    }

    private func workspace(_ chosen: Chosen) -> LocalDocumentSigningView {
        var view = LocalDocumentSigningView(title: chosen.name, pdf: chosen.data, layout: .workspace,
            onSigned: { data in
                self.signed = data
                saved = try Self.download(data, originalName: chosen.name)
            },
            onClose: { self.chosen = nil }, onAnother: choose)
        view.memory = memory
        view.onOpen = open
        view.onSend = { if saved != nil { sending = true } }
        return view
    }

    /// The whole area is the drop target; the steps appear once a PDF is open.
    private var welcome: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.badge.arrow.up").font(.system(size: 52, weight: .light)).foregroundStyle(.secondary)
            Text("Arraste um PDF para cá").font(.title2.weight(.semibold))
            Text("Para qualquer documento, inclusive pessoal. Nada é ligado a um paciente nem gravado no prontuário, a menos que você escolha um ao enviar.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button("Escolher arquivo…", action: choose).controlSize(.large).padding(.top, 4)
            Text("Até 20 MB e 50 páginas, sem senha. PDFs já assinados não são aceitos.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380).padding(.top, 6)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(dropping ? Color.accentColor : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .background(RoundedRectangle(cornerRadius: 18).fill(dropping ? Color.accentColor.opacity(0.08) : .clear))
                .padding(24)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.pathExtension.lowercased() == "pdf" else { return false }
            open(url)
            return true
        } isTargeted: { dropping = $0 }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Assinar PDF"
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    private func open(_ url: URL) {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= LoosePDFSigning.maximumBytes else { throw LocalSignerError.message("Escolha um PDF de até 20 MB.") }
            let data = try Data(contentsOf: url)
            if let refusal = LoosePDFSigning.refusal(for: data) { throw LocalSignerError.message(refusal) }
            error = nil
            chosen = Chosen(name: url.lastPathComponent, data: data)
        } catch {
            // A refused file replaces nothing: the open document, if any, stays.
            if chosen == nil { self.error = error.localizedDescription }
            else { NSAlert(error: error).runModal() }
        }
    }

    /// Asks where to save the signed copy, Downloads first. Cancelling keeps the copy on screen to save later.
    @MainActor static func download(_ signed: Data, originalName: String) throws -> URL {
        let panel = NSSavePanel()
        panel.title = "Salvar PDF assinado"
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = SignedPDFStaging.signedName(for: originalName)
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { throw LocalSignerError.message("Salve quando quiser.") }
        try signed.write(to: url, options: .atomic)
        return url
    }
}
