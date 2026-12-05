// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Observation

enum AssistantIntent: Equatable, Sendable {
    case openPatient(String)
    case openHistory(String)
    case askPatient(String)
    case prepareDocument(String)
    /// A question about many patients; the query holds the terms to look for in the records.
    case searchRecords(String)
    /// A general medical question answered with a web search; nothing from the records is sent.
    case searchWeb
    /// A question about when patients were seen, answered on this Mac from the vault.
    case searchVisits(AssistantVisitQuery)

    var query: String {
        switch self { case let .openPatient(query), let .openHistory(query), let .askPatient(query), let .prepareDocument(query), let .searchRecords(query): query; case .unsupported, .searchWeb, .searchVisits: "" }
    }
    var opensHistory: Bool { if case .openHistory = self { true } else { false } }
    case unsupported

    static func decode(_ text: String) throws -> Self {
        guard text.utf8.count <= 8_192,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              Set(object.keys) == ["action", "query"],
              let action = object["action"] as? String,
              let query = object["query"] as? String else { throw OpenAITextIssue.invalidResponse }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch action {
        case "askPatient" where term.isEmpty: return .askPatient("")
        case "openHistory" where term.isEmpty: return .openHistory("")
        case "prepareDocument" where term.isEmpty: return .prepareDocument("")
        case "searchWeb":
            guard term.isEmpty else { throw OpenAITextIssue.invalidResponse }
            return .searchWeb
        case "searchVisits":
            guard term.count <= 60 else { throw OpenAITextIssue.invalidResponse }
            return .searchVisits(try AssistantVisitQuery.parse(term))
        case "searchRecords":
            guard term.count <= 300,
                  !term.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw OpenAITextIssue.invalidResponse
            }
            return .searchRecords(term)
        case "openPatient", "openHistory", "askPatient", "prepareDocument":
            guard (2...200).contains(term.count),
                  !term.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw OpenAITextIssue.invalidResponse
            }
            if action == "askPatient" { return .askPatient(term) }
            if action == "prepareDocument" { return .prepareDocument(term) }
            return action == "openHistory" ? .openHistory(term) : .openPatient(term)
        case "unsupported":
            guard term.isEmpty else { throw OpenAITextIssue.invalidResponse }
            return .unsupported
        default: throw OpenAITextIssue.invalidResponse
        }
    }
}

/// Professional-supplied text; the interpreter never supplies document content.
struct AssistantDocumentDraft: Equatable, Sendable {
    let title: String
    let text: String

    var isComplete: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func composerBody() throws -> String {
        guard isComplete else { throw ConsultationFieldsError.emptyDocument }
        guard title.count <= 200, text.count <= 20_000 else { throw ConsultationFieldsError.tooLarge }
        return try LinearConsultationPage(body: "").replacing(.custom, text: text, title: title)
    }
}

struct AssistantPatientMatches: Sendable {
    let patients: [PatientSummary]
    let approximate: Bool
    var unambiguousPatient: PatientSummary? { patients.count == 1 && !approximate ? patients.first : nil }

    static func resolve(_ query: String, in patients: [PatientSummary]) -> Self {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Self(patients: [], approximate: false)
        }
        let active = patients.filter { !$0.isArchived && $0.record != nil }
        let exact = active.filter { PatientSearch.matches($0, query: query) }
        if !exact.isEmpty { return Self(patients: exact, approximate: false) }
        // A spelling suggestion always requires a choice, even when unique.
        let term = PatientSearch.normalize(query)
        guard term.count >= 5 else { return Self(patients: [], approximate: false) }
        let suggested = active.filter { patient in
            [patient.record?.fullName, patient.record?.preferredName].compactMap { $0 }.contains {
                differsByOneEdit(term, PatientSearch.normalize($0))
            }
        }
        return Self(patients: suggested, approximate: !suggested.isEmpty)
    }

    static func contextual(patientID: String?, in patients: [PatientSummary]) throws -> Self {
        guard let patientID else { throw AssistantIssue.missingPatient }
        guard let patient = patients.first(where: { $0.patientID == patientID && !$0.isArchived && $0.record != nil }) else {
            throw AssistantIssue.changed
        }
        return Self(patients: [patient], approximate: false)
    }

    private static func differsByOneEdit(_ a: String, _ b: String) -> Bool {
        let a = Array(a), b = Array(b)
        guard abs(a.count - b.count) <= 1 else { return false }
        var i = 0, j = 0, edits = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if a.count >= b.count { i += 1 }
            if b.count >= a.count { j += 1 }
        }
        return edits + (a.count - i) + (b.count - j) == 1
    }
}

struct AssistantPatientFilter: Equatable {
    let query: String
    let patientIDs: Set<String>
    let approximate: Bool
    let expandedPatientID: String?
    let opensHistory: Bool

    init(query: String, matches: AssistantPatientMatches, opensHistory: Bool = false) {
        self.query = query
        self.opensHistory = opensHistory
        patientIDs = Set(matches.patients.map(\.patientID))
        approximate = matches.approximate
        expandedPatientID = matches.unambiguousPatient?.patientID
    }

    func includes(_ patient: PatientSummary) -> Bool {
        !patient.isArchived && patientIDs.contains(patient.patientID)
    }
}

enum AssistantIssue: LocalizedError {
    case unavailable, changed, formOpen, saveFailed, missingPatient, recordsSearchOff, webSearchOff
    var errorDescription: String? {
        switch self {
        case .webSearchOff: "Para perguntas gerais respondidas com pesquisa na web, ative a pesquisa na web em Configurações › Assistência de IA."

        case .recordsSearchOff: "Para perguntas sobre vários pacientes, ative a busca em todos os pacientes em Configurações › Assistência de IA."
        case .missingPatient: "Qual paciente? Informe o nome ou abra seu cartão antes de fazer o pedido."
        case .unavailable: "Ative IA de texto e a interpretação de pedidos do Assistente em Configurações."
        case .changed: "O contexto mudou. Faça o pedido novamente."
        case .formOpen: "Conclua ou cancele a tela aberta antes de navegar. Depois, abra o Assistente novamente."
        case .saveFailed: "O rascunho ainda não foi salvo. Confira o aviso na consulta antes de navegar."
        }
    }
}

/// The patient on screen when a request was sent. It goes with that request only, so a
/// later change of screen never makes an earlier result look like it is about someone else.
struct AssistantRequestContext: Equatable, Sendable {
    let patientID: String?
    let patientName: String?
}

/// One request and what came back, kept only in memory for the session. Only a question answered
/// by reading the vault with tools resends earlier turns, as text: requests and answers shown, never
/// what the tools read. Every other request goes alone, with the screen patient's context.
struct AssistantTurn: Identifiable {
    let id = UUID()
    let request: String
    let context: AssistantRequestContext?
    var startedAt: Date
    var finishedAt: Date?
    /// What the turn showed when the next request started. Lists to choose from and
    /// document forms are not kept: an earlier turn can no longer act.
    var answer: PatientAIAnswer?
    var answerPatientName: String?
    var answerPatientID: String?
    var records: AssistantRecordsAnswer?
    var tool: AssistantToolAnswer?
    var web: AssistantWebAnswer?
    var visits: AssistantVisitsAnswer?
    var reading: PatientWikiReadingSnapshot?
    var message: String?
    var note: String?

    var duration: Duration? {
        finishedAt.map { .milliseconds(Int64(($0.timeIntervalSince(startedAt) * 1000).rounded())) }
    }
}

/// The clinician's conversation with the assistant. Closures keep navigation and local data
/// in the owning window. The last turn is live; earlier turns are read-only.
@MainActor @Observable
final class AssistantSession {
    static let turnLimit = 50
    /// Typing never changes the last result: a new request replaces it only when sent.
    var prompt = ""
    /// Earlier turns, oldest first. The live turn is `currentTurn`.
    private(set) var turns: [AssistantTurn] = []
    private(set) var currentTurn: AssistantTurn?
    private(set) var answer: PatientAIAnswer? {
        didSet { noteLine = answer.map { Self.suggestedNoteLine($0.result.text) }; noteLineIncluded = false }
    }
    /// The line offered for the professional's notes while a capture runs. It enters the
    /// notes only when the professional confirms it, as shown or edited.
    var noteLine: String?
    private(set) var noteLineIncluded = false
    private(set) var answerPatientName: String?
    private(set) var answerPatientID: String?
    var answerPatient: (id: String, name: String)? {
        guard let answerPatientID, let answerPatientName else { return nil }
        return (answerPatientID, answerPatientName)
    }
    /// An answer about many patients. It never has a patient of its own, so it never offers
    /// a line for the notes.
    private(set) var recordsAnswer: AssistantRecordsAnswer?
    /// An answer read from the vault with tools. It offers a line for the notes only when it read
    /// nothing beyond its own patient.
    private(set) var toolAnswer: AssistantToolAnswer? {
        didSet {
            noteLine = toolAnswer.flatMap { $0.readsOnlyFocusPatient ? Self.suggestedNoteLine($0.text) : nil }
            noteLineIncluded = false
        }
    }
    /// Reads so far while the model reads the vault; nil otherwise.
    private(set) var readingCount: Int?
    /// A general answer from a web search. It has no patient and never offers a line for the notes.
    private(set) var webAnswer: AssistantWebAnswer?
    private(set) var isSearchingWeb = false
    /// Patients found by the dates of their consultations. No patient of its own, no line for the notes.
    private(set) var visitsAnswer: AssistantVisitsAnswer?
    /// The question names someone other than the patient on screen: nothing about that
    /// person is sent until the professional confirms.
    private(set) var confirmsOtherPatient = false
    /// Text of the answer being written: a preview, replaced by the validated answer or
    /// removed when the request fails or is cancelled.
    private(set) var streamingText: String?
    /// The screen context of the request whose result is shown.
    private(set) var requestContext: AssistantRequestContext?
    private(set) var localReading: PatientWikiReadingSnapshot?
    private(set) var isReadingWiki = false
    var source: PatientHistoryEntry?
    private(set) var candidates: [PatientSummary] = []
    private var pendingQuestion: String?
    private var answerRequest: Answer?
    private var toolsRequest: AskWithTools?
    private(set) var documentPatient: PatientSummary?
    var documentTitle = "" { didSet { if documentTitle != oldValue { cancel() } } }
    var documentText = "" { didSet { if documentText != oldValue { cancel() } } }
    private var pendingDocument = false
    private var preparationRequest: Prepare?
    var canOpenDocumentComposer: Bool {
        documentPatient != nil && AssistantDocumentDraft(title: documentTitle, text: documentText).isComplete
    }
    private(set) var isBusy = false
    /// The request is applying its own navigation, which may change the screen patient.
    private(set) var isNavigating = false
    private(set) var message: String?
    private var requestID = UUID()
    private var task: Task<Void, Never>?

    typealias Answer = @MainActor (String, PatientSummary, @escaping OpenAITextService.Progress) async throws -> PatientAIAnswer
    typealias Interpret = @MainActor (String) async throws -> AssistantIntent
    typealias Resolve = @MainActor (String) async throws -> AssistantPatientMatches
    typealias Navigate = @MainActor (AssistantIntent, AssistantPatientMatches) async throws -> Void
    typealias Prepare = @MainActor (AssistantDocumentDraft, PatientSummary) async throws -> Void
    typealias ReadWiki = @MainActor () async throws -> PatientWikiReadingSnapshot
    typealias SearchRecords = @MainActor (String, String) async throws -> AssistantRecordsAnswer
    typealias SearchWeb = @MainActor (String, @escaping OpenAITextService.Progress) async throws -> AssistantWebAnswer
    typealias SearchVisits = @MainActor (AssistantVisitQuery) async throws -> AssistantVisitsAnswer
    /// A question about the records read with the vault tools: the question, the patient it is about
    /// (nil when none), the earlier turns and the reading counter.
    typealias AskWithTools = @MainActor (String, PatientSummary?, [AssistantHistoryTurn],
                                         @escaping OpenAITextService.ToolProgress) async throws -> AssistantToolAnswer

    static let historyTurnLimit = 10
    static let historyAnswerCharacters = 4_000
    static let historyCharacters = 24_000

    /// The earlier turns a question read with tools resends: the last ten with an answer in text,
    /// oldest first, each answer without source markers and cut at 4,000 characters, and the oldest
    /// dropped until all fit in 24,000. Navigation, local readings and errors are not resent.
    var history: [AssistantHistoryTurn] {
        var result = turns.compactMap { turn -> AssistantHistoryTurn? in
            guard let answer = Self.historyAnswer(turn) else { return nil }
            return AssistantHistoryTurn(request: turn.request, screenPatientID: turn.context?.patientID,
                                        answer: answer.count > Self.historyAnswerCharacters
                                            ? String(answer.prefix(Self.historyAnswerCharacters)) + " […]" : answer)
        }.suffix(Self.historyTurnLimit).map { $0 }
        while result.reduce(0, { $0 + $1.request.count + $1.answer.count }) > Self.historyCharacters, !result.isEmpty {
            result.removeFirst()
        }
        return result
    }

    private static func historyAnswer(_ turn: AssistantTurn) -> String? {
        let text: String
        if let tool = turn.tool {
            text = AssistantAnswerPresentation.plainText(tool.text)
        } else if let answer = turn.answer {
            text = AssistantAnswerPresentation.plainText(answer.result.text)
        } else if let records = turn.records {
            text = ([records.summary] + records.rows.map { "- \($0.patientName): \($0.text)" }).joined(separator: "\n")
        } else if let visits = turn.visits {
            text = ([visits.criterion, visits.summary] + visits.rows.map { "- \($0.patientName)" }).joined(separator: "\n")
        } else if let web = turn.web {
            text = AssistantAnswerPresentation.plainText(web.text)
        } else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func interpretConfigured(_ input: String) async throws -> AssistantIntent {
        guard UserDefaults.standard.bool(forKey: AITextSettings.assistantEnabledKey) else {
            throw AssistantIssue.unavailable
        }
        let response = try await AITextSettings.configuredRequest(input: input,
            instructions: AIPromptCatalog.assistantIntent.instructions, responseFormat: .assistantIntent)
        guard UserDefaults.standard.bool(forKey: AITextSettings.assistantEnabledKey) else {
            throw AITextSettingsIssue.changed
        }
        return try AssistantIntent.decode(response.text)
    }

    func submit(interpret: @escaping Interpret, resolve: @escaping Resolve, navigate: @escaping Navigate, answer: Answer? = nil, prepare: Prepare? = nil,
                searchRecords: SearchRecords? = nil, searchWeb: SearchWeb? = nil, searchVisits: SearchVisits? = nil,
                askWithTools: AskWithTools? = nil, context: AssistantRequestContext? = nil) {
        guard !isBusy else { return }
        let input = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        guard prompt.count <= 4_000 else {
            message = "Use um pedido de até 4.000 caracteres. Nenhum texto foi enviado."
            return
        }
        cancel()
        beginTurn(request: input, context: context)
        prompt = ""
        answerRequest = answer
        toolsRequest = askWithTools
        preparationRequest = prepare
        isBusy = true
        let id = requestID
        task = Task { [weak self] in
            guard let self else { return }
            defer { if self.requestID == id { self.isBusy = false; self.isNavigating = false; self.isSearchingWeb = false; self.streamingText = nil; self.readingCount = nil; self.task = nil; self.finishTurn() } }
            do {
                let intent = try await interpret(input)
                guard self.isCurrent(id) else { return }
                guard intent != .unsupported else {
                    self.message = "Por enquanto, posso buscar pacientes, abrir seu histórico, responder perguntas sobre um paciente ou sobre todos, encontrar pacientes pela data das consultas e pela agenda, pesquisar na web e preparar documentos personalizados para revisão. Experimente: ‘Quem não volta há 3 meses?’."
                    return
                }
                if case let .searchVisits(query) = intent {
                    guard let searchVisits else { throw AssistantIssue.unavailable }
                    let result = try await searchVisits(query)
                    guard self.isCurrent(id) else { return }
                    self.visitsAnswer = result
                    return
                }
                if intent == .searchWeb {
                    guard let searchWeb else { throw AssistantIssue.webSearchOff }
                    self.isSearchingWeb = true
                    let result = try await searchWeb(input, self.preview(for: id))
                    guard self.isCurrent(id) else { return }
                    self.streamingText = nil; self.webAnswer = result
                    return
                }
                if case let .searchRecords(terms) = intent {
                    if let askWithTools {
                        try await self.readWithTools(askWithTools, question: input, patient: nil, id: id)
                        return
                    }
                    guard let searchRecords else { throw AssistantIssue.recordsSearchOff }
                    let result = try await searchRecords(input, terms)
                    guard self.isCurrent(id) else { return }
                    self.recordsAnswer = result
                    return
                }
                // A follow-up with no patient named nor on screen is read from the vault as a whole.
                if case .askPatient("") = intent, context?.patientID == nil, let askWithTools {
                    try await self.readWithTools(askWithTools, question: input, patient: nil, id: id)
                    return
                }
                let matches = try await resolve(intent.query)
                guard self.isCurrent(id) else { return }
                if matches.patients.isEmpty {
                    self.message = "Nenhum paciente encontrado entre os cadastros ativos."
                } else if case .prepareDocument = intent {
                    guard prepare != nil else { throw AssistantIssue.unavailable }
                    if let patient = matches.unambiguousPatient {
                        self.documentPatient = patient
                        self.message = "Informe a finalidade ou título e o texto do documento. O compositor será aberto para revisão."
                    } else {
                        self.candidates = matches.patients; self.pendingDocument = true
                        self.message = "Escolha o paciente para preparar o documento."
                    }
                } else if case .askPatient = intent {
                    guard let answer else { throw AssistantIssue.unavailable }
                    if let patient = matches.unambiguousPatient, let screenID = context?.patientID,
                       screenID != patient.patientID {
                        self.candidates = [patient]; self.pendingQuestion = input; self.confirmsOtherPatient = true
                        self.message = "Você está no prontuário de \(context?.patientName ?? "outro paciente"). Responder sobre \(patient.displayName)?"
                    } else if let patient = matches.unambiguousPatient, let askWithTools {
                        try await self.readWithTools(askWithTools, question: input, patient: patient, id: id)
                    } else if let patient = matches.unambiguousPatient {
                        self.answerPatientName = patient.displayName; self.answerPatientID = patient.patientID
                        let result = try await answer(input, patient, self.preview(for: id))
                        guard self.isCurrent(id) else { return }
                        self.streamingText = nil; self.answer = result
                    } else {
                        self.candidates = matches.patients
                        self.pendingQuestion = input
                        self.message = "Escolha o paciente para responder à pergunta."
                    }
                } else {
                    self.isNavigating = true
                    try await navigate(intent, matches)
                    guard self.isCurrent(id) else { return }
                    self.currentTurn?.note = intent.opensHistory ? "Abri o histórico na tela."
                        : (matches.unambiguousPatient.map { "Abri \($0.displayName) na tela." } ?? "Mostrei os pacientes encontrados na lista.")
                }
            } catch is CancellationError {
                // Cancellation is silent and never publishes a late result.
            } catch {
                if self.isCurrent(id) { self.message = error.localizedDescription }
            }
        }
    }

    func choose(_ patient: PatientSummary) {
        guard !isBusy, let selected = candidates.first(where: { $0.patientID == patient.patientID }) else { return }
        if pendingDocument {
            documentPatient = selected; candidates = []; pendingDocument = false
            message = "Informe a finalidade ou título e o texto do documento. O compositor será aberto para revisão."
            return
        }
        guard let question = pendingQuestion, let answerRequest else { return }
        let toolsRequest = toolsRequest
        cancel(); isBusy = true; message = nil; confirmsOtherPatient = false
        currentTurn?.startedAt = Date(); currentTurn?.finishedAt = nil; currentTurn?.note = nil
        answerPatientName = patient.displayName; answerPatientID = patient.patientID
        let id = requestID
        task = Task { [weak self] in
            guard let self else { return }
            defer { if self.requestID == id { self.isBusy = false; self.streamingText = nil; self.readingCount = nil; self.task = nil; self.finishTurn() } }
            do {
                if let toolsRequest {
                    try await self.readWithTools(toolsRequest, question: question, patient: patient, id: id)
                    guard self.isCurrent(id) else { return }
                    self.candidates = []; self.pendingQuestion = nil
                    return
                }
                let result = try await answerRequest(question, patient, self.preview(for: id))
                guard self.isCurrent(id) else { return }
                self.answer = result
                self.candidates = []; self.pendingQuestion = nil
            } catch {
                if self.isCurrent(id) { self.message = error.localizedDescription }
            }
        }
    }

    func openDocumentComposer() {
        guard !isBusy, let patient = documentPatient, let preparationRequest else { return }
        let draft = AssistantDocumentDraft(title: documentTitle, text: documentText)
        do { _ = try draft.composerBody() } catch { message = error.localizedDescription; return }
        cancel(); isBusy = true; message = nil
        let id = requestID
        task = Task { [weak self] in
            guard let self else { return }
            defer { if self.requestID == id { self.isBusy = false; self.task = nil } }
            do {
                try await preparationRequest(draft, patient)
                guard self.isCurrent(id) else { return }
                self.clearPreparation()
                self.currentTurn?.note = "Abri o compositor para revisão."
            } catch is CancellationError {
            } catch { if self.isCurrent(id) { self.message = error.localizedDescription } }
        }
    }

    /// Nothing about the other patient is sent; the question goes back to the field.
    func declineOtherPatient() {
        guard confirmsOtherPatient, !isBusy else { return }
        if prompt.isEmpty, let question = pendingQuestion { prompt = question }
        candidates = []; pendingQuestion = nil; confirmsOtherPatient = false; message = nil
        currentTurn?.note = "Pedido cancelado. Nada foi enviado sobre outro paciente."
    }

    /// Drops the document being prepared; the conversation stays.
    func cancelPreparation() {
        cancel(); clearPreparation(); message = nil
        currentTurn?.note = "Preparação cancelada."
    }

    private func clearPreparation() {
        documentPatient = nil; documentTitle = ""; documentText = ""; pendingDocument = false; preparationRequest = nil
    }

    /// One line, without source markers or formatting; clinical values are kept as written.
    static func suggestedNoteLine(_ text: String) -> String { oneLine(AssistantAnswerPresentation.plainText(text)) }

    /// The same line while the answer is still being written, shown before it can be included.
    static func previewNoteLine(_ partial: String) -> String { oneLine(AssistantAnswerPresentation.previewText(partial)) }

    private static func oneLine(_ plain: String) -> String {
        plain.components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: #"^\s*•\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Adds the offered line through `insert`, which refuses it when the capture ended or
    /// belongs to another patient. The answer itself never changes.
    func includeNoteLine(using insert: (String) -> Bool) {
        guard !isBusy, answer != nil || toolAnswer != nil, !noteLineIncluded, let line = noteLine else { return }
        if insert(line) {
            noteLineIncluded = true
        } else {
            message = "Não incluí: a gravação terminou, é de outro paciente ou a linha passou de 1.000 caracteres."
        }
    }

    func declineNoteLine() { noteLine = nil }

    /// The local reading action never invokes the interpreter or a text provider.
    func readWiki(using read: @escaping ReadWiki, context: AssistantRequestContext? = nil) {
        guard !isBusy else { return }
        cancel()
        beginTurn(request: "Wiki e IPS", context: context)
        isBusy = true; isReadingWiki = true
        let id = requestID
        task = Task { [weak self] in
            guard let self else { return }
            defer { if self.requestID == id { self.isBusy = false; self.isReadingWiki = false; self.task = nil; self.finishTurn() } }
            do {
                let snapshot = try await read()
                guard self.isCurrent(id) else { return }
                self.localReading = snapshot
            } catch is CancellationError {
            } catch { if self.isCurrent(id) { self.message = error.localizedDescription } }
        }
    }

    static let staleReadingMessage = "Consulte novamente a wiki e o IPS para conferir as fontes atuais."

    /// A reading is a projection of the files when it was made. After a clinical change, or
    /// when the app returns to the foreground, no reading stays on screen, earlier turns included.
    func invalidateLocalReading() {
        for index in turns.indices where turns[index].reading != nil {
            turns[index].reading = nil; turns[index].message = Self.staleReadingMessage
        }
        guard localReading != nil || isReadingWiki else { return }
        if isReadingWiki { cancel() }
        localReading = nil; source = nil
        message = Self.staleReadingMessage
    }

    var hasLocalReading: Bool { localReading != nil || isReadingWiki || turns.contains { $0.reading != nil } }

    func showMessage(_ text: String?) { message = text }

    /// True only when the screen shows a patient other than the one the answer is about.
    /// Home has no screen patient, and an answer about a named patient is not a mismatch there.
    func answerIsAboutAnotherPatient(screenPatientID: String?) -> Bool {
        guard answer != nil || toolAnswer != nil, let screenPatientID, let answerPatientID else { return false }
        return screenPatientID != answerPatientID
    }

    /// A request stopped before its result goes back to an empty field, so it can be sent again.
    func cancel() {
        if isBusy, let turn = currentTurn, turn.finishedAt == nil, answer == nil, toolAnswer == nil, webAnswer == nil,
           localReading == nil {
            currentTurn?.note = "Pedido cancelado."; currentTurn?.finishedAt = Date()
            if !isReadingWiki, prompt.isEmpty { prompt = turn.request }
        }
        requestID = UUID(); task?.cancel(); task = nil; isBusy = false; isReadingWiki = false; isNavigating = false; isSearchingWeb = false
        streamingText = nil; readingCount = nil
    }

    /// Ends the conversation: nothing of it stays after locking or leaving.
    func reset() {
        cancel(); prompt = ""; message = nil; answer = nil; localReading = nil; source = nil; candidates = []; pendingQuestion = nil; answerRequest = nil
        toolsRequest = nil; requestContext = nil; turns = []; currentTurn = nil
        answerPatientName = nil; answerPatientID = nil; recordsAnswer = nil; toolAnswer = nil; webAnswer = nil; visitsAnswer = nil
        confirmsOtherPatient = false
        clearPreparation()
    }

    /// The professional starts over: nothing of this conversation goes with the next question.
    /// What is typed in the field stays.
    func clearConversation() {
        guard !isBusy else { return }
        let typed = prompt
        reset()
        prompt = typed
    }

    var hasConversation: Bool { currentTurn != nil || !turns.isEmpty }

    /// Reads the vault with tools; the answer, when it comes, is about `patient` if one was resolved.
    private func readWithTools(_ ask: AskWithTools, question: String, patient: PatientSummary?, id: UUID) async throws {
        answerPatientName = patient?.displayName; answerPatientID = patient?.patientID
        readingCount = 0
        let result = try await ask(question, patient, history) { [weak self] count in
            guard let self, self.isCurrent(id) else { return }
            self.readingCount = count
        }
        guard isCurrent(id) else { return }
        readingCount = nil
        toolAnswer = result
    }

    /// The live turn becomes read-only history and a new one starts with this request.
    private func beginTurn(request: String, context: AssistantRequestContext?) {
        if var previous = currentTurn {
            let hasPatientAnswer = answer != nil || toolAnswer?.focusPatientID != nil
            previous.answer = answer; previous.answerPatientName = hasPatientAnswer ? answerPatientName : nil
            previous.answerPatientID = hasPatientAnswer ? answerPatientID : nil
            previous.records = recordsAnswer
            previous.tool = toolAnswer
            previous.web = webAnswer
            previous.visits = visitsAnswer
            previous.reading = localReading
            if !candidates.isEmpty || documentPatient != nil {
                previous.message = nil
                previous.note = previous.note ?? "Pedido não concluído."
            } else {
                previous.message = message
            }
            if previous.finishedAt == nil { previous.finishedAt = Date() }
            turns.append(previous)
            if turns.count > Self.turnLimit { turns.removeFirst(turns.count - Self.turnLimit) }
        }
        message = nil; answer = nil; localReading = nil; source = nil; candidates = []; pendingQuestion = nil
        answerPatientName = nil; answerPatientID = nil; recordsAnswer = nil; toolAnswer = nil; webAnswer = nil; visitsAnswer = nil
        confirmsOtherPatient = false
        requestContext = context
        clearPreparation()
        currentTurn = AssistantTurn(request: request, context: context, startedAt: Date())
    }

    private func finishTurn() {
        if currentTurn?.finishedAt == nil { currentTurn?.finishedAt = Date() }
    }

    /// Late text from an earlier request never reaches the panel.
    private func preview(for id: UUID) -> OpenAITextService.Progress {
        { [weak self] text in
            guard let self, self.isCurrent(id), self.answer == nil, self.webAnswer == nil else { return }
            self.streamingText = text
        }
    }

    private func isCurrent(_ id: UUID) -> Bool { requestID == id && !Task.isCancelled }
}
