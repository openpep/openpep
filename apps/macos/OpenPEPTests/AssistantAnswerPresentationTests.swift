// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Testing
@testable import OpenPEP

struct AssistantAnswerPresentationTests {
    @Test func preservesClinicalValuesWhileRemovingMarkdownAndSourceMarkers() {
        let input = "## Resultado\n**Creatinina:** 1,0 mg/dL em 01/09/2026 [F1].\n- *Ureia:* 35 mg/dL [F2].\n> Sem data em outra fonte.\n```text\nNão calcular TFG.\n```"
        let text = AssistantAnswerPresentation.plainText(input)
        #expect(AssistantAnswerPresentation.plainText("- 1,0 mmol/L [F1]") == "- 1,0 mmol/L")
        #expect(text == "Resultado\nCreatinina: 1,0 mg/dL em 01/09/2026.\n• Ureia: 35 mg/dL.\nSem data em outra fonte.\nNão calcular TFG.")
    }
    @Test func onlyExistingCitationsAreSelectedWithoutRenumbering() {
        let original = syntheticAssistantAnswer()
        let answer = PatientAIAnswer(result: .init(text: "Valor [F2], repetido [F2]; inválido [F99].", model: "synthetic", responseID: "synthetic"),
            generationID: original.generationID, promptVersion: original.promptVersion, sourceText: original.sourceText,
            sourceFingerprint: original.sourceFingerprint, entries: [original.entries[0], original.entries[0]], corrections: "")
        #expect(answer.citedSourceNumbers == [2])
    }

    @Test func paragraphsKeepBoldAndCodeButNotItalicOrLinks() throws {
        let input = ":::writing{variant=\"standard\"}\n**Creatinina:** 1,0 mg/dL [F1].\nUse `TFG` com cautela.\n\n- *Ureia:* 35 mg/dL [F2].\n[portal](https://example.invalid) sem link.\n:::"
        let paragraphs = AssistantAnswerPresentation.paragraphs(input)
        #expect(paragraphs.map { String($0.characters) } == [
            "Creatinina: 1,0 mg/dL.\nUse TFG com cautela.", "• Ureia: 35 mg/dL.\nportal sem link."])
        let first = try #require(paragraphs.first), second = try #require(paragraphs.last)
        let bold = first.runs.first { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        #expect(bold.map { String(first[$0.range].characters) } == "Creatinina:")
        let code = first.runs.first { $0.inlinePresentationIntent?.contains(.code) == true }
        #expect(code.map { String(first[$0.range].characters) } == "TFG")
        #expect(!second.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
        #expect(!(paragraphs.flatMap { Array($0.runs) }).contains { $0.link != nil })
    }

    @Test func clinicalValuesSurviveInlineFormatting() {
        let values = "PA 130/85 mmHg; creatinina 1,0 mg/dL; razão 3:1; PCR <5 mg/L; leucócitos 2*10^9/L; cod_interno_a_b."
        #expect(AssistantAnswerPresentation.paragraphs(values).map { String($0.characters) } == [values])
        #expect(AssistantAnswerPresentation.previewParagraphs("Pressão **130/85").map { String($0.characters) } == ["Pressão"])
    }

    @Test func providerLayoutDirectivesAreRemoved() {
        let input = ":::writing{variant=\"standard\"}\nResumo sintético: creatinina 1,0 mg/dL [F1].\n:::"
        #expect(AssistantAnswerPresentation.plainText(input) == "Resumo sintético: creatinina 1,0 mg/dL.")
        #expect(AssistantAnswerPresentation.plainText(":::writing{variant=\"standard\"}Pressão 120/80 [F2].") == "Pressão 120/80.")
        #expect(AssistantAnswerPresentation.plainText("Razão 3:1 mantida.") == "Razão 3:1 mantida.")
    }
    @Test func runsOfSourceMarkersLeaveAsOneUnit() {
        let plain = AssistantAnswerPresentation.plainText
        #expect(plain("Hipertensão em acompanhamento [F1] [F4] [F3].") == "Hipertensão em acompanhamento.")
        #expect(plain("Pressão 130/85 [F1], [F2]; glicemia 98 mg/dL [F3].") == "Pressão 130/85; glicemia 98 mg/dL.")
        #expect(plain("[F2] Losartana 50 mg ao dia.\n  - Retorno em 30 dias [F1]") == "Losartana 50 mg ao dia.\n• Retorno em 30 dias")
        #expect(plain("Valor [F99] mantido.") == "Valor mantido.")
    }
    @Test func previewHoldsBackAMarkerOrDirectiveStillBeingWritten() {
        let preview = AssistantAnswerPresentation.previewText
        #expect(preview("Creatinina 1,0 mg/dL [F") == "Creatinina 1,0 mg/dL")
        #expect(preview("Creatinina 1,0 mg/dL [F1") == "Creatinina 1,0 mg/dL")
        #expect(preview("Creatinina 1,0 mg/dL [F1]") == "Creatinina 1,0 mg/dL")
        #expect(preview(":::writing{var").isEmpty)
        #expect(preview(":::writing{variant=\"standard\"}\nResumo: pressão 120/80") == "Resumo: pressão 120/80")
        #expect(preview("Pressão: 120") == "Pressão: 120")
    }
    @Test func previewHoldsBackEmphasisStillOpen() {
        let preview = AssistantAnswerPresentation.previewText
        #expect(preview("**Creatinina:").isEmpty)
        #expect(preview("**Creatinina:** 1,0 mg/dL e *Ure") == "Creatinina: 1,0 mg/dL e")
        #expect(preview("Resumo\n- **Pressão") == "Resumo\n-")
        #expect(preview("Valor `1,0") == "Valor")
        #expect(preview("**Creatinina:** 1,0 mg/dL") == "Creatinina: 1,0 mg/dL")
    }
    @Test func removingMarkersLeavesNoEmptyRemainder() {
        let plain = AssistantAnswerPresentation.plainText
        #expect(plain("Hipertensão ([F1]).") == "Hipertensão.")
        #expect(plain("Hipertensão (desde 2020 [F2]).") == "Hipertensão (desde 2020).")
        #expect(plain("Dados recentes.\nFontes: [F1], [F2].") == "Dados recentes.")
        #expect(plain("Dados recentes. Fontes: [F1].") == "Dados recentes.")
        #expect(plain("Fontes: prontuário e exames de 2026.") == "Fontes: prontuário e exames de 2026.")
    }
}
