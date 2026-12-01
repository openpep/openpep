// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The consultation being recorded, as a question to the assistant may carry it: the
/// professional's notes, the live summary on screen and the transcript so far. It goes only
/// with a question about the patient of that recording.
struct AssistantLiveConsultation: Equatable, Sendable {
    let patientID: String
    let notes: String
    let summary: String
    let transcript: String
    /// When the transcript last changed: the answer says it considered the consultation until then.
    let through: Date

    init?(patientID: String, notes: String, summary: String, transcript: String, through: Date) {
        let notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let transcript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !(notes.isEmpty && summary.isEmpty && transcript.isEmpty) else { return nil }
        self.patientID = patientID; self.notes = notes; self.summary = summary
        self.transcript = transcript; self.through = through
    }

    var timeLabel: String { Self.timeLabel(through) }

    static func timeLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR"); formatter.dateFormat = "HH'h'mm"
        return formatter.string(from: date)
    }

    /// The block added after the records. When it does not fit, the oldest part of the
    /// transcript leaves first; nil when even the notes and summary do not fit.
    func input(maximumCharacters: Int) -> String? {
        var head = "Consulta em andamento, ainda não registrada no prontuário (até \(timeLabel)):"
        if !notes.isEmpty { head += "\n\nAnotações do médico (prevalecem sobre a transcrição e o resumo):\n" + notes }
        if !summary.isEmpty { head += "\n\nResumo ao vivo gerado por IA:\n" + summary }
        guard !transcript.isEmpty else { return head.count <= maximumCharacters ? head : nil }
        let label = "\n\nTranscrição automática até agora, sujeita a erros de reconhecimento:\n"
        let omitted = "(início da transcrição omitido por tamanho) "
        if head.count + label.count + transcript.count <= maximumCharacters { return head + label + transcript }
        let room = maximumCharacters - head.count - label.count - omitted.count
        guard room > 0 else { return head.count <= maximumCharacters ? head : nil }
        return head + label + omitted + String(transcript.suffix(room))
    }
}
