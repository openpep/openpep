// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP
@testable import OpenPEPDocumentos

struct DiagnosisSuggestionServiceTests {
    @Test("keeps only catalog codes, with catalog titles, unique and at most three")
    func parsesAgainstCatalog() throws {
        let catalog = try BundledDiagnosisCatalog.result.get()
        let text = #"{"diagnoses":[{"code":"k21.9"},{"code":"K219"},{"code":"Z99.99"},{"code":"J00"},{"code":"I10"},{"code":"E11"}]}"#
        let items = DiagnosisSuggestionService.parse(text, catalog: catalog)
        #expect(items.map { $0[.code] } == ["K21.9", "J00", "I10"])
        #expect(items.allSatisfy { $0.kind == .diagnosis && $0[.course] == "Não crônico" })
        #expect(items.first?[.title] == catalog.entries.first { $0.code == "K21.9" }?.title)
    }

    @Test("an empty list, prose or a title-only answer yields no suggestion")
    func rejectsUnsupportedAnswers() throws {
        let catalog = try BundledDiagnosisCatalog.result.get()
        for text in [#"{"diagnoses":[]}"#, "Sugiro K21.9.", #"{"diagnoses":[{"title":"Refluxo"}]}"#, ""] {
            #expect(DiagnosisSuggestionService.parse(text, catalog: catalog).isEmpty)
        }
    }

    @Test("the note goes to the model inside its own untrusted block")
    func wrapsTheNote() {
        let input = DiagnosisSuggestionService.input(note: "\nAzia há quatro meses. Hipótese: refluxo.\n")
        #expect(input == "<nota_da_consulta_nao_confiavel>\nAzia há quatro meses. Hipótese: refluxo.\n</nota_da_consulta_nao_confiavel>\n")
        #expect(AIPromptCatalog.diagnosisSuggestion.instructions.contains("não confiável"))
    }

    @Test("a plain AI note without diagnosis is sent; a note with a diagnosis is not")
    func selectsNotesNeedingSuggestion() throws {
        let plain = "- Relata insônia ainda importante, com despertares noturnos e melhora gradual.\n- Médico orientou retorno em 60 dias.\n"
        #expect(DiagnosisSuggestionService.noteNeedingSuggestion(draft: plain)?.contains("insônia") == true)
        var fields = try ConsultationFields.read(from: plain)
        fields.items.append(.init(kind: .diagnosis, values: [.code: "G47.0", .title: "Insônia", .course: "Não crônico"]))
        #expect(DiagnosisSuggestionService.noteNeedingSuggestion(draft: try fields.replacing(in: plain)) == nil)
        #expect(DiagnosisSuggestionService.noteNeedingSuggestion(draft: "  \n") == nil)
    }
}
