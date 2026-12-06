// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// An earlier turn of the conversation as the assistant resends it: the professional's request, the
/// patient on screen when it was asked and the text of the answer shown, without source markers.
struct AssistantHistoryTurn: Equatable, Sendable {
    let request: String
    let screenPatientID: String?
    let answer: String
}

/// A source an answer cites, with its patient named by the app, never by the model.
struct AssistantCitedSource: Identifiable, Sendable {
    let number: Int
    let patientID: String
    let patientName: String
    let entry: PatientHistoryEntry
    var id: Int { number }
}

/// One assistant question answered by reading the vault with tools, as kept for review: ids, paths,
/// counts and tokens, no clinical text and no search terms. It lives with the answer only; no file
/// records it yet.
struct AssistantToolRun: Equatable, Sendable {
    let promptID: String
    let model: String
    let rounds: Int
    let calls: [OpenAIToolCallRecord]
    let reads: VaultReadToolsLog
    /// Earlier turns sent before the question.
    let historyTurns: Int
    let usage: OpenAITextUsage?

    var refusedCalls: Int { calls.filter { $0.outcome != .completed && $0.outcome != .truncated }.count }

    var summary: String {
        let patients = reads.patients.count, sources = reads.readSourceCount, pages = reads.wikiPageCount
        var parts = ["\(calls.count) \(calls.count == 1 ? "leitura" : "leituras") em \(rounds) \(rounds == 1 ? "rodada" : "rodadas")",
                     "\(patients) \(patients == 1 ? "paciente lido" : "pacientes lidos")",
                     "\(sources) \(sources == 1 ? "fonte lida" : "fontes lidas")"]
        if pages > 0 { parts.append("\(pages) \(pages == 1 ? "página" : "páginas") de resumo") }
        if !reads.conceptPages.isEmpty {
            parts.append("\(reads.conceptPages.count) \(reads.conceptPages.count == 1 ? "condição" : "condições")")
        }
        if historyTurns > 0 { parts.append("\(historyTurns) \(historyTurns == 1 ? "turno anterior" : "turnos anteriores")") }
        if refusedCalls > 0 { parts.append("\(refusedCalls) \(refusedCalls == 1 ? "chamada recusada" : "chamadas recusadas")") }
        parts.append(usage.map { "tokens: entrada \($0.inputTokens) · saída \($0.outputTokens)" } ?? "tokens não informados")
        return "Leitura em etapas: " + parts.joined(separator: " · ")
    }
}

struct AssistantToolAnswer: Sendable {
    let result: OpenAITextResult
    let promptVersion: String
    /// The patient the question was resolved to, when it named or meant one.
    let focusPatientID: String?
    /// Every source the text cites, by number, each with its patient.
    let sources: [AssistantCitedSource]
    let run: AssistantToolRun
    var liveConsultationThrough: Date? = nil

    var text: String { result.text }

    /// True when nothing beyond the question's own patient was read: only such an answer may offer a
    /// line for that patient's notes.
    var readsOnlyFocusPatient: Bool {
        guard let focusPatientID else { return false }
        return run.reads.conceptPages.isEmpty && run.reads.patients.allSatisfy { $0.patientID == focusPatientID }
            && sources.allSatisfy { $0.patientID == focusPatientID }
    }
}

/// The assistant's questions about the records, read by the model with the vault tools. Only the
/// question, the screen context, the earlier turns and, for the recorded patient, the consultation in
/// progress go in the input; everything else comes through the tools, on the model's request.
@MainActor
struct AssistantToolQuestionService {
    typealias ToolRequest = @MainActor (_ input: String, _ instructions: String, _ history: [OpenAIConversationTurn],
                                        _ tools: [OpenAITextTool], _ limits: OpenAIToolLoopLimits,
                                        _ progress: OpenAITextService.ToolProgress?) async throws -> OpenAIToolLoopResult

    func answer(question: String, vault: VaultSummary, authorizationURL: URL, focusPatientID: String?,
                screenPatientID: String?, history: [AssistantHistoryTurn], live: AssistantLiveConsultation? = nil,
                toolRequest: ToolRequest? = nil,
                onReading: OpenAITextService.ToolProgress? = nil) async throws -> AssistantToolAnswer {
        let toolRequest = toolRequest ?? { input, instructions, history, tools, limits, progress in
            try await AITextSettings.configuredToolRequest(input: input, instructions: instructions, tools: tools,
                                                           limits: limits, history: history, onToolCall: progress)
        }
        guard question.count <= 4_000 else { throw PatientAIIssue.tooLong }
        let tools = VaultReadTools(vault: vault, authorizationURL: authorizationURL)
        let focus = try focusPatientID.map { id in
            guard let row = tools.row(patientID: id) else { throw PatientAIIssue.changed }
            return row
        }
        if let live, live.patientID != focusPatientID { throw PatientAIIssue.changed }
        let input = try Self.input(question: question, tools: tools, focus: focus,
                                   screen: screenPatientID.flatMap(tools.row(patientID:)), live: live)
        let conversation = Self.conversation(history, tools: tools)
        let prompt = AIPromptCatalog.assistantTools
        let limits = OpenAIToolLoopLimits(maximumTotalOutputCharacters: PatientAIContext.maximumCharacters)
        let run = try await toolRequest(input, prompt.instructions, conversation, tools.tools, limits, onReading)
        try Task.checkCancellation()
        let sources = try await Self.citedSources(run.result.text, tools: tools)
        try await tools.revalidate()
        try Task.checkCancellation()
        let reads = await tools.state.log()
        return AssistantToolAnswer(result: run.result, promptVersion: prompt.id, focusPatientID: focusPatientID,
            sources: sources, run: AssistantToolRun(promptID: prompt.id, model: run.result.model, rounds: run.rounds,
                calls: run.calls, reads: reads, historyTurns: conversation.count, usage: run.result.usage),
            liveConsultationThrough: live?.through)
    }

    static func input(question: String, tools: VaultReadTools, focus: VaultReadTools.Patient?,
                      screen: VaultReadTools.Patient?, live: AssistantLiveConsultation?) throws -> String {
        var lines = ["Pergunta do médico: " + question,
                     screen.map { "Paciente na tela: \(VaultReadTools.name($0))." } ?? "Nenhum paciente na tela."]
        if let focus {
            lines.append(focus.patient.patientID == screen?.patient.patientID
                ? "A pergunta é sobre o paciente na tela."
                : "Paciente da pergunta, escolhido pelo aplicativo a partir do pedido: \(VaultReadTools.name(focus)).")
        }
        lines.append("Pacientes ativos no prontuário: \(tools.patients.count). Nada do prontuário vem nesta entrada: "
            + "leia com as ferramentas." + (live == nil ? "" : " A consulta em andamento vem à parte, no fim."))
        var input = lines.joined(separator: "\n")
        if let live {
            guard let block = live.input(maximumCharacters: PatientAIContext.maximumCharacters - input.count - 2) else {
                throw PatientAIIssue.tooLong
            }
            input += "\n\n" + block
        }
        return input
    }

    /// Each earlier request is tagged with the patient then on screen, named only while still active.
    static func conversation(_ history: [AssistantHistoryTurn], tools: VaultReadTools) -> [OpenAIConversationTurn] {
        history.map { turn in
            let screen = turn.screenPatientID.map { id in
                tools.row(patientID: id).map { "paciente na tela: \(VaultReadTools.name($0))" }
                    ?? "paciente na tela fora dos pacientes ativos"
            } ?? "nenhum paciente na tela"
            return OpenAIConversationTurn(user: "[Turno anterior · \(screen)]\n" + turn.request, assistant: turn.answer)
        }
    }

    /// Every [F#] must name a source of a patient opened in this run (by a tool that showed that
    /// patient's sources, wiki pages or passages); the patient comes from the app's own map.
    static func citedSources(_ text: String, tools: VaultReadTools) async throws -> [AssistantCitedSource] {
        var numbers = Set<Int>()
        for match in text.matches(of: /\[F(\d+)\]/) {
            guard let number = Int(match.1) else { throw OpenAITextIssue.invalidResponse }
            numbers.insert(number)
        }
        var sources: [AssistantCitedSource] = []
        for number in numbers.sorted() {
            guard let source = await tools.state.source(number), let row = tools.row(patientID: source.patientID) else {
                throw OpenAITextIssue.invalidResponse
            }
            sources.append(AssistantCitedSource(number: number, patientID: source.patientID,
                                                patientName: row.patient.displayName, entry: source.entry))
        }
        return sources
    }
}
