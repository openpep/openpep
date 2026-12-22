// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPAssinador
import SwiftUI

/// The Assinador section of OpenPEP: the module's screen, plus "Enviar…", which can send the saved copy and, only when the
/// doctor picks a patient and confirms, keep it in that patient's record.
struct PDFSignerView: View {
    private static let note = "Para qualquer documento, inclusive pessoal. Nada é ligado a um paciente nem gravado no prontuário, a menos que você escolha um ao enviar."
    @State private var saved: AssinadorView.Saved?
    @State private var sending = false
    /// Patients whose record already got the current signed copy.
    @State private var savedTo: Set<String> = []
    /// Active patients of the open record when it can be written; empty without one.
    private var patients: [PatientSummary] = []
    private var saveToRecord: (Data, String, PatientSummary) async -> String? = { _, _, _ in "Abra um prontuário." }
    private var preview: (name: String, pdf: Data, memory: SigningCertificateMemory)?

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
    init(previewName: String, previewPDF: Data, memory: SigningCertificateMemory) { preview = (previewName, previewPDF, memory) }
    #endif

    var body: some View {
        signer.sheet(isPresented: $sending) {
            if let saved {
                SignedPDFSendView(file: saved.file, patients: patients, savedTo: savedTo,
                    onSaveToRecord: { patient in
                        let failure = await saveToRecord(saved.data, saved.name, patient)
                        if failure == nil { savedTo.insert(patient.patientID) }
                        return failure
                    },
                    onClose: { sending = false })
            }
        }
    }
    private var signer: AssinadorView {
        let send: (AssinadorView.Saved) -> Void = { saved = $0; sending = true }
        if let preview { return AssinadorView(note: Self.note, previewName: preview.name, previewPDF: preview.pdf, memory: preview.memory, onSend: send) }
        return AssinadorView(note: Self.note, onOpened: { saved = nil; savedTo = [] }, onSend: send)
    }
}
