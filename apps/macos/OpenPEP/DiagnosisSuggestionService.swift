// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

/// Asks the model for CID-10 codes the finished note supports. The model returns codes only;
/// each one is checked against the offline catalog, which supplies the title. Suggestions are
/// proposals: they reach the note only when the professional clicks them.
enum DiagnosisSuggestionService {
    static let limit = 3

    static func input(note: String) -> String {
        "<nota_da_consulta_nao_confiavel>\n\(note.trimmingCharacters(in: .whitespacesAndNewlines))\n</nota_da_consulta_nao_confiavel>\n"
    }

    /// The note text to send, or nil when the draft already has a diagnosis or no text.
    static func noteNeedingSuggestion(draft: String) -> String? {
        guard let fields = try? ConsultationFields.read(from: draft),
              !fields.items.contains(where: { $0.kind == .diagnosis }) else { return nil }
        let note = ((try? LinearConsultationPage(body: draft).consultation) ?? draft)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return note.isEmpty ? nil : note
    }

    static func parse(_ text: String, catalog: LocalDiagnosisCatalog) -> [ConsultationFieldItem] {
        struct Payload: Decodable {
            struct Item: Decodable { let code: String }
            let diagnoses: [Item]
        }
        guard let data = text.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return [] }
        var seen = Set<String>()
        var result: [ConsultationFieldItem] = []
        for item in payload.diagnoses {
            let code = BundledDiagnosisCatalog.normalizedCode(item.code)
            guard !code.isEmpty, seen.insert(code).inserted,
                  let entry = catalog.entries.first(where: { BundledDiagnosisCatalog.normalizedCode($0.code) == code })
            else { continue }
            result.append(.init(kind: .diagnosis, values: [.code: entry.code, .title: entry.title, .course: "Não crônico"]))
            if result.count == limit { break }
        }
        return result
    }

    /// Uses the consultation summary consent and model: the note is sent only when sending the
    /// consultation text to OpenAI is allowed.
    @MainActor
    static func suggest(note: String) async throws -> [ConsultationFieldItem] {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 20_000 else { return [] }
        let catalog = try BundledDiagnosisCatalog.result.get()
        let result = try await AITextSettings.configuredConsultationSummaryRequest(
            input: input(note: text),
            instructions: AIPromptCatalog.diagnosisSuggestion.instructions,
            responseFormat: .diagnosisSuggestions
        )
        return parse(result.text, catalog: catalog)
    }
}
