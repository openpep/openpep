// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

@MainActor
struct PatientQuestionService {
    typealias Request = @MainActor (String, String) async throws -> OpenAITextResult
    /// Input, instructions, tools, limits and the reading counter, for a record read with tools.
    typealias ToolRequest = @MainActor (String, String, [OpenAITextTool], OpenAIToolLoopLimits,
                                        OpenAITextService.ToolProgress?) async throws -> OpenAIToolLoopResult

    /// `onText` shows the answer while it is written; it is a preview until this returns.
    /// `live` is the consultation being recorded for this same patient; it goes after the records.
    /// With `readsLargeRecords`, a record that does not fit one request is read by the model with
    /// read-only tools over this patient only; `onReading` receives the number of reads so far.
    /// A record that fits always goes in the single request, unchanged.
    func answer(question: String, context: PatientHistoryContext, selected: Set<String>? = nil,
                live: AssistantLiveConsultation? = nil, request: Request? = nil,
                readsLargeRecords: Bool = false, toolRequest: ToolRequest? = nil,
                onReading: OpenAITextService.ToolProgress? = nil,
                onText progress: OpenAITextService.Progress? = nil) async throws -> PatientAIAnswer {
        let request = request ?? { input, instructions in
            try await AITextSettings.configuredRequest(input: input, instructions: instructions, onText: progress)
        }
        guard question.count <= 4_000 else { throw PatientAIIssue.tooLong }
        if let live, live.patientID != context.patientID { throw PatientAIIssue.changed }
        let prepared: Prepared
        do {
            prepared = try await prepare(question: question, context: context, selected: selected, live: live)
        } catch PatientAIIssue.tooLong where readsLargeRecords {
            return try await answerWithTools(question: question, context: context, selected: selected, live: live,
                                             toolRequest: toolRequest, onReading: onReading)
        }
        let (loaded, chosen, reading, input) = (prepared.loaded, prepared.chosen, prepared.reading, prepared.input)
        let prompt = AIPromptCatalog.patientHistoryOpenAI
        let response = try await request(input, prompt.instructions)
        try Task.checkCancellation()
        try Self.checkCitations(response.text, sourceCount: chosen.count)
        try await Self.revalidate(loaded: loaded, reading: reading, context: context)
        try Task.checkCancellation()
        return PatientAIAnswer(result: response, generationID: "gen_" + (try UUIDv7.generate(at: Date())),
            promptVersion: prompt.id, sourceText: input, sourceFingerprint: loaded.fingerprint,
            entries: chosen, corrections: loaded.corrections, wikiReadingSnapshot: reading,
            liveConsultationThrough: live?.through)
    }

    private struct Prepared {
        let loaded: Loaded
        let chosen: [PatientHistoryEntry]
        let reading: PatientWikiReadingSnapshot
        let input: String
    }

    /// Everything before the single request. `tooLong` here means the record does not fit it.
    private func prepare(question: String, context: PatientHistoryContext, selected: Set<String>?,
                         live: AssistantLiveConsultation?) async throws -> Prepared {
        let loaded = try await Task.detached { try Self.load(context) }.value
        try Task.checkCancellation()
        let chosen = loaded.entries.filter { selected?.contains($0.id) ?? true }
        // A first visit has no finalized record yet; the consultation in progress is enough.
        guard !chosen.isEmpty || live != nil else { throw PatientAIIssue.noSources }
        let source = try PatientAIContext.make(patient: loaded.patient, entries: chosen, corrections: loaded.corrections)
        // Preserve the existing clinical-source boundary; registration added by
        // the wiki reader is never implicitly added to a remote question.
        let selectedIDs = Set(chosen.map(\.id))
        let reading = try await Task.detached {
            try PatientWikiReadingSnapshot.load(context: context, selectedSourceIDs: selectedIDs)
        }.value
        try Task.checkCancellation()
        let verifiedSource = try PatientAIContext.make(patient: reading.patient, entries: reading.entries,
                                                       corrections: reading.corrections)
        guard reading.hasClinicalSources || live != nil, reading.patient.record == loaded.patient.record,
              verifiedSource.input == source.input else { throw PatientAIIssue.changed }
        var input = "Pergunta do médico: " + (question.isEmpty ? "Resuma este paciente." : question)
            + "\nFontes excluídas ou sem texto: \(loaded.excludedCount). Rascunhos não foram consultados."
            + (live == nil ? "" : " A consulta em andamento vem à parte, no fim.")
            + "\n\n" + source.input + "\n\n" + Self.derivedContext(reading)
        if let live {
            guard let block = live.input(maximumCharacters: PatientAIContext.maximumCharacters - input.count - 2) else {
                throw PatientAIIssue.tooLong
            }
            input += "\n\n" + block
        }
        guard input.count <= PatientAIContext.maximumCharacters else { throw PatientAIIssue.tooLong }
        try await Self.revalidate(loaded: loaded, reading: reading, context: context)
        try Task.checkCancellation()
        return Prepared(loaded: loaded, chosen: chosen, reading: reading, input: input)
    }

    /// The model receives the question, the professional's corrections and the consultation in
    /// progress, and reads the sources and this patient's wiki with tools loaded beforehand. The
    /// same [F#] numbering and the same citation check as the single request apply.
    private func answerWithTools(question: String, context: PatientHistoryContext, selected: Set<String>?,
                                 live: AssistantLiveConsultation?, toolRequest: ToolRequest?,
                                 onReading: OpenAITextService.ToolProgress?) async throws -> PatientAIAnswer {
        let toolRequest = toolRequest ?? { input, instructions, tools, limits, progress in
            try await AITextSettings.configuredToolRequest(input: input, instructions: instructions, tools: tools,
                                                           limits: limits, onToolCall: progress)
        }
        let loaded = try await Task.detached { try Self.loadLarge(context) }.value
        try Task.checkCancellation()
        let chosen = loaded.record.entries.filter { selected?.contains($0.id) ?? true }
        guard !chosen.isEmpty || live != nil else { throw PatientAIIssue.noSources }
        // Wiki pages quote every source; with part of them selected, the wiki stays out.
        let offersWiki = chosen.count == loaded.record.entries.count
        let patient = loaded.record.patient, wiki = loaded.wiki
        let tools = await Task.detached {
            PatientReadTools.make(patient: patient, entries: chosen, wiki: offersWiki ? wiki : nil)
        }.value
        try Task.checkCancellation()
        var input = "Pergunta do médico: " + (question.isEmpty ? "Resuma este paciente." : question)
            + "\nO prontuário não cabe em uma única leitura: \(chosen.count) fontes, de [F1] a [F\(chosen.count)], "
            + "acessíveis pelas ferramentas."
            + "\nFontes excluídas ou sem texto: \(loaded.record.excludedCount). Rascunhos não foram consultados."
            + (offersWiki ? "" : " A wiki não está disponível porque só parte das fontes foi selecionada.")
            + (live == nil ? "" : " A consulta em andamento vem à parte, no fim.")
            + "\n\nCorreções humanas (preservar):\n" + loaded.record.corrections
        if let live {
            guard let block = live.input(maximumCharacters: PatientAIContext.maximumCharacters - input.count - 2) else {
                throw PatientAIIssue.tooLong
            }
            input += "\n\n" + block
        }
        guard input.count <= PatientAIContext.maximumCharacters else { throw PatientAIIssue.tooLong }
        try await Self.revalidateLarge(loaded, context: context, checksWiki: offersWiki)
        try Task.checkCancellation()
        let prompt = AIPromptCatalog.patientQuestionTools
        let limits = OpenAIToolLoopLimits(maximumTotalOutputCharacters: PatientAIContext.maximumCharacters)
        let run = try await toolRequest(input, prompt.instructions, tools.tools, limits, onReading)
        try Task.checkCancellation()
        try Self.checkCitations(run.result.text, sourceCount: chosen.count)
        try await Self.revalidateLarge(loaded, context: context, checksWiki: offersWiki)
        try Task.checkCancellation()
        let reads = await tools.log.snapshot
        return PatientAIAnswer(result: run.result, generationID: "gen_" + (try UUIDv7.generate(at: Date())),
            promptVersion: prompt.id, sourceText: input, sourceFingerprint: loaded.record.fingerprint,
            entries: chosen, corrections: loaded.legacyCorrections, liveConsultationThrough: live?.through,
            toolRun: PatientQuestionToolRun(promptID: prompt.id, model: run.result.model, rounds: run.rounds,
                calls: run.calls, readSourceIDs: reads.readSourceIDs, foundSourceIDs: reads.foundSourceIDs,
                wikiPages: reads.wikiPages, usage: run.result.usage))
    }

    /// Every [F#] in the answer must name one of the sources of this question.
    nonisolated private static func checkCitations(_ text: String, sourceCount: Int) throws {
        let references = try NSRegularExpression(pattern: #"\[F(\d+)\]"#)
        let string = text as NSString
        for match in references.matches(in: text, range: NSRange(location: 0, length: string.length)) {
            guard let index = Int(string.substring(with: match.range(at: 1))), (1...max(sourceCount, 1)).contains(index),
                  sourceCount > 0 else {
                throw OpenAITextIssue.invalidResponse
            }
        }
    }

    nonisolated private static func derivedContext(_ reading: PatientWikiReadingSnapshot) -> String {
        let state: String
        switch reading.freshness {
        case .current: state = "atual para as fontes disponíveis"
        case .outdated: state = "desatualizada; síntese antiga não incluída"
        case .missing: state = "ausente"
        case .invalid: state = "indisponível; síntese inválida não incluída"
        }
        var lines = ["Leitura auxiliar derivada; as evidências são as fontes originais [F#] acima.",
                     "Wiki: " + state + ". Atualidade documental não confirma situação clínica atual.",
                     reading.exclusions.description]
        if !reading.wikiParagraphs.isEmpty {
            lines.append("Síntese da wiki de IA, restrita às fontes selecionadas:")
            lines.append(contentsOf: reading.wikiParagraphs.map(\.text))
        }
        lines.append("Visão IPS: somente extrações aceitas com evidência ainda correspondente às fontes selecionadas.")
        if let issue = reading.reviewsIssue { lines.append(issue) }
        if reading.acceptedIPS.isEmpty { lines.append("Nenhuma extração aceita elegível neste recorte; isso não prova ausência clínica.") }
        for accepted in reading.acceptedIPS {
            let description = PatientWikiExport.factDescription(accepted.fact, note: accepted.note)
                .replacingOccurrences(of: #"\[F[0-9]+\]"#, with: "", options: .regularExpression)
            let conflict = reading.conflictingAcceptedIDs.contains(accepted.fact.id)
                ? "Conflito documental pendente: " : "Extração aceita: "
            lines.append(conflict + description + " [F\(accepted.sourceNumber)]")
            let quote = accepted.fact.draft.quote
                .replacingOccurrences(of: #"\[F[0-9]+\]"#, with: "", options: .regularExpression)
            lines.append("Trecho da evidência [F\(accepted.sourceNumber)]: " + quote)
        }
        if !reading.outdatedAcceptedIDs.isEmpty {
            lines.append("Aceites anteriores excluídos por evidência alterada ou indisponível: \(reading.outdatedAcceptedIDs.count).")
        }
        return lines.joined(separator: "\n\n")
    }

    nonisolated private static func revalidate(loaded: Loaded, reading: PatientWikiReadingSnapshot,
                                             context: PatientHistoryContext) async throws {
        try await Task.detached {
            let current = try Self.load(context)
            guard current.fingerprint == loaded.fingerprint, current.patient.record == loaded.patient.record,
                  current.corrections == loaded.corrections else { throw PatientAIIssue.changed }
            try reading.revalidate(context: context)
        }.value
    }
    private struct Loaded: Sendable {
        let patient: PatientSummary
        let entries: [PatientHistoryEntry]
        let corrections: String
        let fingerprint: String
        let excludedCount: Int
    }
    nonisolated private static func load(_ context: PatientHistoryContext) throws -> Loaded {
        let granted = context.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
        let base = try PatientAIContext.load(context: context, corrections: "", includeDrafts: false)
        let wiki = try PatientWikiStore().load(for: base.patient)
        guard wiki.correctionsIssue == nil else { throw PatientAIIssue.changed }
        let corrections = wiki.corrections?.markdown ?? ""
        let data = try PatientAIContext.load(context: context, corrections: corrections, includeDrafts: false)
        return Loaded(patient: data.patient, entries: data.entries, corrections: corrections,
                      fingerprint: data.fingerprint, excludedCount: data.excludedCount)
    }

    /// The same eligible sources and corrections as `load`, without the size limit of one request,
    /// and this patient's wiki as read at the same time.
    private struct LoadedLarge: Sendable {
        let record: PatientAIContext
        let legacyCorrections: String
        let wiki: PatientWikiSnapshot
    }
    nonisolated private static func loadLarge(_ context: PatientHistoryContext) throws -> LoadedLarge {
        let granted = context.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
        let base = try PatientAIContext.load(context: context, corrections: "", includeDrafts: false, enforcesLimit: false)
        let wiki = try PatientWikiStore().load(for: base.patient)
        guard wiki.correctionsIssue == nil else { throw PatientAIIssue.changed }
        let corrections = wiki.corrections?.markdown ?? ""
        let record = try PatientAIContext.load(context: context, corrections: corrections, includeDrafts: false,
                                               enforcesLimit: false)
        guard record.patient.patientID == context.patientID else { throw PatientAIIssue.changed }
        return LoadedLarge(record: record, legacyCorrections: corrections, wiki: wiki)
    }
    nonisolated private static func revalidateLarge(_ loaded: LoadedLarge, context: PatientHistoryContext,
                                                  checksWiki: Bool) async throws {
        try await Task.detached {
            let current = try Self.loadLarge(context)
            guard current.record.fingerprint == loaded.record.fingerprint,
                  current.record.patient.record == loaded.record.patient.record,
                  current.legacyCorrections == loaded.legacyCorrections,
                  !checksWiki || current.wiki == loaded.wiki else { throw PatientAIIssue.changed }
        }.value
    }
}
