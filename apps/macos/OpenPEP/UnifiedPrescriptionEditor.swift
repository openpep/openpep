// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import OpenPEPDocumentos
import OpenPEPRx

struct UnifiedPrescriptionEditor: View {
    static let bundledCatalog = try? CockpitMedicationCatalog.load()
    @Binding var text: String
    let patient: PatientSummary
    let encounterID: String?
    let authorizationURL: URL?
    /// A reason the review could not start, found in this list.
    @Binding var issue: String?
    /// Opens the review of a pending emission taken up again.
    let onResume: (UnifiedPrescription) -> Void
    /// Whose finalized consultations give the doctor's own dosages.
    let posologyPatients: [PatientSummary]
    private static let commonPosologies = try? CommonPosologies.load()
    private static let hiddenPosologiesKey = "openpep.posologies.hidden"
    @State private var ownPosologies: OwnPosologies?
    @State private var hiddenPosologies = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenPosologiesKey) ?? [])
    @State private var composition: UnifiedPrescription?
    @State private var catalog: CockpitMedicationCatalog?
    @State private var error: String?
    @State private var showsDetails = false
    @State private var lastWritten = ""
    /// Numbers set apart in this consultation, in the vault or in the record's old registry.
    private struct Pending: Identifiable { let id: String, draft: CockpitPrescription }
    @State private var pending: [Pending] = []

    init(text: Binding<String>, patient: PatientSummary, encounterID: String?, authorizationURL: URL?, posologyPatients: [PatientSummary] = [],
         issue: Binding<String?> = .constant(nil), onResume: @escaping (UnifiedPrescription) -> Void = { _ in }) {
        _text = text; self.patient = patient; self.encounterID = encounterID
        self.authorizationURL = authorizationURL; _issue = issue; self.onResume = onResume
        self.posologyPatients = posologyPatients
        _composition = State(initialValue: try? UnifiedPrescription(patient: patient, text: text.wrappedValue))
        _catalog = State(initialValue: Self.bundledCatalog)
        _lastWritten = State(initialValue: text.wrappedValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let composition {
                if composition.text.isEmpty && !pending.isEmpty {
                    Menu("Retomar emissão pendente") {
                        ForEach(pending) { number in
                            Button("\(CockpitPrescription.names[number.draft.tipo] ?? number.draft.tipo) · \(number.id)") { resume(number) }
                        }
                    }
                }
                if composition.locked {
                    Text("Esta lista já iniciou a emissão. Use Revisar documentos para continuar.").font(.callout)
                }
                if let list = Binding($composition) {
                    PrescriptionListEditor(composition: list, catalog: catalog, showsDetails: $showsDetails, error: $error,
                        posologies: PosologySource(suggestions: {
                            PosologySuggestion.all(for: $0, own: ownPosologies, common: Self.commonPosologies, hidden: hiddenPosologies)
                        }, hide: { item in
                            hiddenPosologies.insert(item.id)
                            UserDefaults.standard.set(hiddenPosologies.sorted(), forKey: Self.hiddenPosologiesKey)
                        }))
                        .disabled(composition.locked)
                }
                Text("\(composition.draft.medications.count) medicamento(s) · separação automática por receituário")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
        .task { loadPending(); if composition == nil { load() }; if catalog == nil { do { catalog = try CockpitMedicationCatalog.load() } catch { self.error = error.localizedDescription } } }
        .task {
            // Reading every finalized consultation takes a while in a large vault.
            let patients = posologyPatients
            ownPosologies = await Task.detached(priority: .utility) { OwnPosologies(patients: patients) }.value
        }
        .onChange(of: issue) { _, value in
            guard let value else { return }
            error = value; showsDetails = true; issue = nil
        }
        .onChange(of: composition) { _, value in
            guard let value else { return }
            lastWritten = value.text
            if text != lastWritten { text = lastWritten }
        }
        .onChange(of: text) { _, value in
            guard value != lastWritten else { return }
            // The same items may come back as other documents, after a number was given up.
            if let composition, composition.locked, (try? UnifiedPrescription(patient: patient, text: value))?.succeeds(composition, OpenPEPNumbers.existing) != true {
                text = composition.text
                error = "A lista já iniciou a emissão. Termine a revisão antes de substituir seu conteúdo."
            } else { load() }
        }
    }
    private func loadPending() {
        let granted = authorizationURL?.startAccessingSecurityScopedResource() ?? false
        defer { if granted { authorizationURL?.stopAccessingSecurityScopedResource() } }
        do {
            let root = patient.url.deletingLastPathComponent().deletingLastPathComponent()
            let vault = try VaultReader().open(root)
            let ledger = try SNCRRegistryStore(vaultURL: root, vaultID: vault.manifest.vaultID).read()
            pending = ledger.numbers.filter { $0.state == "reserved" && $0.patientID == patient.patientID && $0.encounterID == encounterID }
                .compactMap { number in number.draft.map { Pending(id: number.id, draft: $0) } }
        } catch { pending = [] }
        guard let desk = OpenPEPNumbers.existing, let id = RxDraft.patient(patient.patientID) else { return }
        pending += desk.pending.filter { $0.draft?.patientID == id && $0.draft?.encounterID == encounterID }
            .compactMap { number in number.prescription.map { Pending(id: number.id, draft: $0) } }
    }
    private func resume(_ number: Pending) {
        guard var value = composition, value.text.isEmpty else { return }
        let draft = number.draft
        value.draft = draft; value.locked = true; value.resumedDocumentID = draft.id
        composition = value; lastWritten = value.text; text = value.text
        onResume(value)
    }
    private func load() {
        do { composition = try UnifiedPrescription(patient: patient, text: text); lastWritten = text; error = nil }
        catch { composition = nil; self.error = error.localizedDescription }
    }
}
