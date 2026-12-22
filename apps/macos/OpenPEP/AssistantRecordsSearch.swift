// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

/// What a question about many patients sends: every active patient's name and birth date,
/// and the consolidated entries that contain one of the search terms. Each patient is `[P#]`
/// and each entry `[F#]`, so the answer can be checked against what was actually sent.
struct AssistantRecordsSource: Sendable {
    struct Patient: Sendable {
        let label: String
        let patient: PatientSummary
        let entries: [(label: String, entry: PatientHistoryEntry)]
    }

    let input: String
    let patients: [Patient]
    let activeCount: Int
    /// Patients whose matching entries did not all fit in the request.
    let truncatedCount: Int
    /// Patients whose files could not be read.
    let unreadableCount: Int
    let sentEntryCount: Int

    static let maximumCharacters = PatientAIContext.maximumCharacters

    /// Search terms from the interpreter: lowercase, without accents, at least two letters.
    static func terms(_ query: String) -> [String] {
        Array(Set(PatientSearch.normalize(query).split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).filter { $0.count >= 2 })).sorted()
    }

    static func make(question: String, query: String,
                     histories: [(patient: PatientSummary, entries: [PatientHistoryEntry]?)]) -> Self {
        let terms = terms(query)
        let active = histories.filter { !$0.patient.isArchived && $0.patient.record != nil }
            .sorted { $0.patient.displayName.localizedStandardCompare($1.patient.displayName) == .orderedAscending }
        var header = "Pergunta do médico: \(question)\n"
        header += terms.isEmpty ? "Sem termos de busca: apenas a lista de pacientes ativos foi enviada.\n"
            : "Termos buscados nos registros: \(terms.joined(separator: ", ")).\n"
        header += "Rascunhos, arquivados e documentos sem texto não foram consultados.\n"
        var body = ""
        var patients: [Patient] = []
        var truncated = 0, unreadable = 0, sourceNumber = 0
        for (index, item) in active.enumerated() {
            let label = "P\(index + 1)"
            let record = item.patient.record
            var block = "\n[\(label)] \(item.patient.displayName) · nascimento \(record?.birthDate ?? "não informado")\n"
            var kept: [(label: String, entry: PatientHistoryEntry)] = []
            if let entries = item.entries {
                let matching = terms.isEmpty ? [] : entries.filter { entry in
                    let text = PatientSearch.normalize(entry.title + " " + entry.text)
                    return terms.contains { text.contains($0) }
                }
                var omitted = false
                for entry in matching {
                    let entryLabel = "F\(sourceNumber + 1)"
                    let piece = "[\(entryLabel)] \(entry.title) · \(entry.timestamp) · \(entry.status)\n"
                        + UnifiedPrescription.clinicalText(entry.text) + "\n"
                    guard header.count + body.count + block.count + piece.count <= maximumCharacters - 2_000 else {
                        omitted = true; continue
                    }
                    sourceNumber += 1
                    block += piece
                    kept.append((entryLabel, entry))
                }
                if omitted { truncated += 1; block += "(Há registros com os termos que não couberam nesta pergunta.)\n" }
                if !terms.isEmpty && matching.isEmpty { block += "(Nenhum registro com os termos.)\n" }
            } else {
                unreadable += 1
                block += "(Registros não puderam ser lidos.)\n"
            }
            guard header.count + body.count + block.count <= maximumCharacters else { truncated += 1; continue }
            body += block
            patients.append(Patient(label: label, patient: item.patient, entries: kept))
        }
        let coverage = "Pacientes ativos: \(active.count). Enviados nesta pergunta: \(patients.count)."
        return Self(input: header + coverage + "\n" + body, patients: patients, activeCount: active.count,
                    truncatedCount: truncated, unreadableCount: unreadable, sentEntryCount: sourceNumber)
    }

    /// Reads every patient's consolidated history from one verified opening of the vault.
    static func load(question: String, query: String, vaultURL: URL, authorizationURL: URL) throws -> Self {
        let granted = authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { authorizationURL.stopAccessingSecurityScopedResource() } }
        let vault = try VaultReader().open(vaultURL)
        let reader = PatientHistoryReader()
        let histories = try vault.patients.filter { !$0.isArchived && $0.record != nil }.map { patient in
            try Task.checkCancellation()
            let entries: [PatientHistoryEntry]? = (try? reader.load(patient: patient, includeDrafts: false))
                .flatMap { try? PatientAIContext.make(patient: patient, entries: $0.entries, corrections: "").entries }
            return (patient: patient, entries: entries)
        }
        return make(question: question, query: query, histories: histories)
    }
}

/// An answer about many patients. Each row names a patient the app sent and only that
/// patient's sources; names come from the app's own records, never from the model.
struct AssistantRecordsAnswer: Sendable {
    struct Row: Identifiable, Sendable {
        let id: Int
        let patientID: String
        let patientName: String
        let text: String
        let sources: [PatientHistoryEntry]
    }

    let summary: String
    let rows: [Row]
    let coverage: String
    let model: String
    let promptVersion: String

    static func decode(_ result: OpenAITextResult, source: AssistantRecordsSource, promptVersion: String) throws -> Self {
        struct Payload: Decodable {
            struct Row: Decodable { let patient: String; let text: String; let sources: [String] }
            let summary: String
            let rows: [Row]
        }
        guard result.text.utf8.count <= 400_000,
              let payload = try? JSONDecoder().decode(Payload.self, from: Data(result.text.utf8)) else {
            throw OpenAITextIssue.invalidResponse
        }
        let byLabel = Dictionary(uniqueKeysWithValues: source.patients.map { ($0.label, $0) })
        let rows = try payload.rows.enumerated().map { index, row in
            guard let patient = byLabel[row.patient.trimmingCharacters(in: .whitespaces)] else {
                throw OpenAITextIssue.invalidResponse
            }
            let entries = Dictionary(uniqueKeysWithValues: patient.entries.map { ($0.label, $0.entry) })
            // A source of another patient means the row cannot be trusted.
            let sources = try row.sources.map { label -> PatientHistoryEntry in
                guard let entry = entries[label.trimmingCharacters(in: .whitespaces)] else { throw OpenAITextIssue.invalidResponse }
                return entry
            }
            let text = clean(row.text)
            guard !text.isEmpty else { throw OpenAITextIssue.invalidResponse }
            return Row(id: index, patientID: patient.patient.patientID, patientName: patient.patient.displayName,
                       text: text, sources: sources)
        }
        return Self(summary: clean(payload.summary), rows: rows, coverage: coverage(source), model: result.model,
                    promptVersion: promptVersion)
    }

    /// Says what was and was not consulted, so "nobody" is never read as a full search.
    static func coverage(_ source: AssistantRecordsSource) -> String {
        var parts = ["Consultei \(source.patients.count) de \(source.activeCount) pacientes ativos"]
        if source.sentEntryCount > 0 { parts[0] += " e \(source.sentEntryCount) registros com os termos" }
        if source.truncatedCount > 0 { parts.append("\(source.truncatedCount) com registros que não couberam") }
        if source.unreadableCount > 0 { parts.append("\(source.unreadableCount) com arquivos que não puderam ser lidos") }
        return parts.joined(separator: "; ") + ". Rascunhos, arquivados e documentos sem texto ficaram de fora."
    }

    private static func clean(_ text: String) -> String {
        AssistantAnswerPresentation.plainText(text.replacingOccurrences(of: #"\[P\d+\]"#, with: "", options: .regularExpression))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
