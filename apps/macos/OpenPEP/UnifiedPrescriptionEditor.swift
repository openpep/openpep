// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import OpenPEPDocumentos

struct UnifiedPrescriptionEditor: View {
    static let bundledCatalog = try? CockpitMedicationCatalog.load()
    @Binding var text: String
    let patient: PatientSummary
    let encounterID: String?
    let authorizationURL: URL?
    let onArchive: (PreparedClinicalDocument) throws -> URL
    /// Whose finalized consultations give the doctor's own dosages.
    let posologyPatients: [PatientSummary]
    private static let commonPosologies = try? CommonPosologies.load()
    private static let hiddenPosologiesKey = "openpep.posologies.hidden"
    @State private var ownPosologies: OwnPosologies?
    @State private var hiddenPosologies = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenPosologiesKey) ?? [])
    @State private var composition: UnifiedPrescription?
    @State private var catalog: CockpitMedicationCatalog?
    @State private var error: String?
    @State private var documents: [CockpitPrescription] = []
    @State private var selectedDocument = 0
    @State private var reviewing = false
    @State private var reviewID = UUID()
    @State private var visited: Set<UUID> = []
    @State private var showsDetails = false
    @State private var lastWritten = ""
    @State private var files: [UUID: URL] = [:]
    @State private var delivering = false
    @State private var emitting = false
    @State private var pending: [SNCRRegistry.Number] = []
    @State private var preparing = false
    @State private var preflightRenderer = CockpitPDFRenderer()

    init(text: Binding<String>, patient: PatientSummary, encounterID: String?, authorizationURL: URL?, posologyPatients: [PatientSummary] = [],
         onArchive: @escaping (PreparedClinicalDocument) throws -> URL) {
        _text = text; self.patient = patient; self.encounterID = encounterID
        self.authorizationURL = authorizationURL; self.onArchive = onArchive
        self.posologyPatients = posologyPatients
        _composition = State(initialValue: try? UnifiedPrescription(patient: patient, text: text.wrappedValue))
        _catalog = State(initialValue: Self.bundledCatalog)
        _lastWritten = State(initialValue: text.wrappedValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if reviewing {
                HStack {
                    Button("Voltar à lista", systemImage: "chevron.left") { reviewing = false }.disabled(emitting)
                    Spacer()
                    if !files.isEmpty { Button("Enviar PDFs guardados…") { delivering = true } }
                }
                Text("Receitas organizadas automaticamente").font(.headline)
                Picker("Documento para revisar", selection: $selectedDocument) {
                    ForEach(documents.indices, id: \.self) { index in
                        Text(label(documents[index])).tag(index)
                    }
                }.disabled(emitting)
            }
            // Keep review instances alive while navigating: a reservation or signature is never replayed.
            if !documents.isEmpty {
                ForEach(Array(documents.enumerated()), id: \.element.id) { index, document in
                    if visited.contains(document.id) { CockpitPrescriptionView(patient: patient, encounterID: encounterID, authorizationURL: authorizationURL,
                        initialDraft: document, onArchive: { prepared in
                            let url = try onArchive(prepared); files[prepared.id] = url; return url
                        }, onClose: { reviewing = false }, embedded: true, onFreeze: { composition?.locked = true }, onReviewError: { message in
                            error = message; reviewing = false; showsDetails = true
                        }, onBusy: { emitting = $0 })
                    .frame(height: reviewing && selectedDocument == index ? nil : 0)
                    .opacity(reviewing && selectedDocument == index ? 1 : 0).clipped()
                    .allowsHitTesting(reviewing && selectedDocument == index)
                    .accessibilityHidden(!reviewing || selectedDocument != index) }
                }.id(reviewID)
            }
            if !reviewing, let composition {
                if composition.text.isEmpty && !pending.isEmpty {
                    Menu("Retomar emissão pendente") {
                        ForEach(pending) { number in
                            Button("\(CockpitPrescription.names[number.type] ?? number.type) · \(number.id)") { resume(number) }
                        }
                    }
                }
                if composition.locked {
                    Text("Esta lista já iniciou a emissão. Continue a revisão para guardar os documentos pendentes.").font(.callout)
                }
                if let list = Binding($composition) {
                    PrescriptionListEditor(composition: list, catalog: catalog, showsDetails: $showsDetails, error: $error,
                        posologies: PosologySource(suggestions: {
                            PosologySuggestion.all(for: $0, own: ownPosologies, common: Self.commonPosologies, hidden: hiddenPosologies)
                        }, hide: { item in
                            hiddenPosologies.insert(item.id)
                            UserDefaults.standard.set(hiddenPosologies.sorted(), forKey: Self.hiddenPosologiesKey)
                        }))
                        .disabled(composition.locked || preparing)
                }
                HStack {
                    Text("\(composition.draft.medications.count) medicamento(s) · separação automática por receituário")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if preparing { ProgressView("Conferindo documentos…").controlSize(.small) }
                    Button("Revisar receitas") { review() }.buttonStyle(.borderedProminent).disabled(catalog == nil || preparing)
                }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
        .task { loadPending(); if composition == nil { load() }; if catalog == nil { do { catalog = try CockpitMedicationCatalog.load() } catch { self.error = error.localizedDescription } } }
        .task {
            // Reading every finalized consultation takes a while in a large vault.
            let patients = posologyPatients
            ownPosologies = await Task.detached(priority: .utility) { OwnPosologies(patients: patients) }.value
        }
        .onChange(of: selectedDocument) { _, index in
            if documents.indices.contains(index) { visited.insert(documents[index].id) }
        }
        .onChange(of: composition) { _, value in
            guard let value else { return }
            lastWritten = value.text
            if text != lastWritten { text = lastWritten }
        }
        .onChange(of: text) { _, value in
            guard value != lastWritten else { return }
            if composition?.locked == true {
                text = composition?.text ?? value
                error = "A lista já iniciou a emissão. Termine a revisão antes de substituir seu conteúdo."
            } else { load(); documents = []; files = [:]; reviewing = false }
        }
        .sheet(isPresented: $delivering) {
            DocumentDeliveryView(files: files.values.sorted { $0.path < $1.path }, patient: patient,
                onClose: { delivering = false }, onCompleted: { delivering = false })
        }
    }
    private func loadPending() {
        let granted = authorizationURL?.startAccessingSecurityScopedResource() ?? false
        defer { if granted { authorizationURL?.stopAccessingSecurityScopedResource() } }
        do {
            let root = patient.url.deletingLastPathComponent().deletingLastPathComponent()
            let vault = try VaultReader().open(root)
            let ledger = try SNCRRegistryStore(vaultURL: root, vaultID: vault.manifest.vaultID).read()
            pending = ledger.numbers.filter { $0.state == "reserved" && $0.patientID == patient.patientID && $0.encounterID == encounterID && $0.draft != nil }
        } catch { pending = [] }
    }
    private func resume(_ number: SNCRRegistry.Number) {
        guard composition?.text.isEmpty == true, let draft = number.draft else { return }
        composition?.draft = draft; composition?.locked = true; composition?.resumedDocumentID = draft.id
        documents = [draft]; selectedDocument = 0; reviewID = UUID(); visited = [draft.id]; reviewing = true
    }
    private func load() {
        do { composition = try UnifiedPrescription(patient: patient, text: text); lastWritten = text; error = nil }
        catch { composition = nil; self.error = error.localizedDescription }
    }
    private func label(_ document: CockpitPrescription) -> String {
        let name = CockpitPrescription.names[document.tipo] ?? document.tipo
        return name + " · " + (document.tipo == "SIMPLE" ? "\(document.medications.count) medicamento(s)" : (document.medications.first?.printedName ?? ""))
    }
    private func review() {
        guard let composition, let catalog else { return }
        preparing = true; error = nil
        Task { @MainActor in
            defer { preparing = false }
            do {
                let proposed = try await composition.reviewedDocuments(catalog: catalog, renderer: preflightRenderer)
                if !composition.locked {
                    guard self.composition == composition else { throw CockpitError.message("A lista mudou durante a conferência. Revise novamente.") }
                    documents = proposed; files = [:]; selectedDocument = 0; reviewID = UUID(); visited = []
                } else if documents.isEmpty { documents = proposed }
                if documents.indices.contains(selectedDocument) { visited.insert(documents[selectedDocument].id) }
                reviewing = true
            } catch { self.error = error.localizedDescription; showsDetails = true }
        }
    }
}
