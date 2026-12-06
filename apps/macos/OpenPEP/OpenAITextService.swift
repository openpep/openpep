// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

struct OpenAITextResult: Sendable {
    let text: String
    let model: String
    let responseID: String
    /// Pages cited by the web search tool. Only https addresses are kept.
    var citations: [OpenAIWebCitation] = []
    /// Tokens reported by the provider for this request, when it reports them.
    var usage: OpenAITextUsage? = nil
}

/// Token counts as the Responses API reports them; counts only, never content.
struct OpenAITextUsage: Equatable, Sendable {
    let inputTokens: Int
    let outputTokens: Int

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(inputTokens: lhs.inputTokens + rhs.inputTokens, outputTokens: lhs.outputTokens + rhs.outputTokens)
    }
}

struct OpenAIWebCitation: Equatable, Sendable {
    let url: URL
    let title: String
    var host: String { url.host(percentEncoded: false).map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? url.absoluteString }
}

enum OpenAITextResponseFormat: Sendable {
    case progressiveSummary
    case patientWiki
    /// The incremental update of an existing multi-page wiki.
    case patientWikiIngest
    case patientOverview
    case assistantIntent
    case diagnosisSuggestions
    case recordsAnswer
    case snomedSearchTerms
    /// The on-demand synthesis of a vault concept page.
    case vaultConceptSynthesis
}

enum OpenAITextIssue: Error, LocalizedError, Equatable, Sendable {
    case emptyInput
    case inputTooLong
    case invalidInstructions
    case invalidModel
    case invalidAPIKey
    case credentialsRejected
    case usageLimitReached
    case requestRejected
    case networkUnavailable
    case responseTooLarge
    case invalidResponse
    case incompleteResponse
    case refusedResponse
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .emptyInput: "Escreva uma pergunta antes de continuar."
        case .inputTooLong: "O texto excede o limite desta solicitação. Divida-o antes de continuar."
        case .invalidInstructions: "As instruções desta solicitação estão vazias ou excedem o limite."
        case .invalidModel: "Informe um modelo válido nas configurações."
        case .invalidAPIKey: "A chave da OpenAI não está disponível ou é inválida."
        case .credentialsRejected: "A OpenAI recusou a chave configurada."
        case .usageLimitReached: "A OpenAI recusou a solicitação por limite de uso. Confira sua conta."
        case .requestRejected: "A OpenAI recusou a solicitação. Confira o modelo e tente novamente."
        case .networkUnavailable: "Não foi possível concluir a solicitação à OpenAI. Confira a conexão."
        case .responseTooLarge: "A resposta da OpenAI excedeu o limite aceito pelo aplicativo."
        case .invalidResponse: "A OpenAI devolveu uma resposta que o aplicativo não reconhece."
        case .incompleteResponse: "A OpenAI não concluiu a resposta. O texto não será usado."
        case .refusedResponse: "A OpenAI recusou responder a esta solicitação."
        case .emptyResponse: "A OpenAI não devolveu texto para esta solicitação."
        }
    }
}

protocol OpenAITextTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
    /// The response body as it arrives, for a streamed request.
    func bytes(for request: URLRequest) async throws -> (any AsyncSequence<UInt8, any Error>, URLResponse)
}

extension OpenAITextTransport {
    /// A transport without incremental delivery hands over the whole body at once.
    func bytes(for request: URLRequest) async throws -> (any AsyncSequence<UInt8, any Error>, URLResponse) {
        let (data, response) = try await data(for: request)
        let stream = AsyncThrowingStream<UInt8, any Error> { continuation in
            for byte in data { continuation.yield(byte) }
            continuation.finish()
        }
        return (stream, response)
    }
}

struct OpenAITextService: Sendable {
    private static let endpoint = URL(string: "https://api.openai.com/v1/responses")!
    private static let maximumInputCharacters = 500_000
    private static let maximumInstructionCharacters = 50_000
    /// Output, size and time limits of one request. Only the multi-page wiki, which writes every
    /// page and the IPS facts in one answer, has its own; every other request keeps the standard ones.
    struct Limits: Equatable, Sendable {
        let maxOutputTokens: Int
        let responseCharacters: Int
        let responseBytes: Int
        let timeout: TimeInterval

        static let standard = Limits(maxOutputTokens: 8_192, responseCharacters: 100_000,
                                     responseBytes: 1_048_576, timeout: 60)
        static let patientWiki = Limits(maxOutputTokens: 32_768, responseCharacters: 400_000,
                                        responseBytes: 4 * 1_048_576, timeout: 180)

        static func `for`(_ format: OpenAITextResponseFormat?) -> Limits {
            format == .patientWiki || format == .patientWikiIngest ? .patientWiki : .standard
        }
    }
    /// A streamed body repeats the text (deltas, done events, final response) and wraps
    /// each delta in an envelope, so the whole stream gets a larger cap than one event.
    private static let maximumStreamBytes = 16 * 1_048_576
    private static let progressInterval = Duration.milliseconds(80)

    /// Receives the text received so far (never a validated answer). Calls are ordered and
    /// spaced at least `progressInterval` apart.
    typealias Progress = @MainActor @Sendable (String) async -> Void

    private let transport: any OpenAITextTransport

    init() {
        self.init(transport: OpenAIURLSessionTransport())
    }

    init(transport: any OpenAITextTransport) {
        self.transport = transport
    }

    func respond(
        input: String,
        instructions: String,
        model: String,
        apiKey: String,
        responseFormat: OpenAITextResponseFormat? = nil,
        webSearch: Bool = false,
        onText progress: Progress? = nil
    ) async throws -> OpenAITextResult {
        try Task.checkCancellation()
        let normalizedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedInput.isEmpty else { throw OpenAITextIssue.emptyInput }
        guard input.count <= Self.maximumInputCharacters else { throw OpenAITextIssue.inputTooLong }
        let normalizedInstructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedInstructions.isEmpty,
              instructions.count <= Self.maximumInstructionCharacters else {
            throw OpenAITextIssue.invalidInstructions
        }
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeModel(normalizedModel) else { throw OpenAITextIssue.invalidModel }
        let normalizedAPIKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeAPIKey(normalizedAPIKey) else { throw OpenAITextIssue.invalidAPIKey }

        let limits = Limits.for(responseFormat)
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = limits.timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(normalizedAPIKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(RequestBody(
            model: normalizedModel,
            input: input,
            instructions: instructions,
            store: false,
            maxOutputTokens: limits.maxOutputTokens,
            text: responseFormat.map(RequestText.init),
            reasoning: Self.reasoningEffort(for: normalizedModel).map(RequestReasoning.init),
            stream: progress == nil ? nil : true,
            tools: webSearch ? [RequestTool(type: "web_search")] : nil
        ))
        if let progress { return try await streamedResponse(for: request, limits: limits, progress: progress) }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw OpenAITextIssue.networkUnavailable
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse,
              http.url == Self.endpoint else {
            throw OpenAITextIssue.invalidResponse
        }
        guard data.count <= limits.responseBytes else {
            throw OpenAITextIssue.responseTooLarge
        }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw OpenAITextIssue.credentialsRejected
        case 429: throw OpenAITextIssue.usageLimitReached
        default: throw OpenAITextIssue.requestRejected
        }

        guard let decoded = try? JSONDecoder().decode(ResponseBody.self, from: data) else {
            throw OpenAITextIssue.invalidResponse
        }
        return try result(from: decoded, limits: limits)
    }

    /// The final answer comes only from the terminal `response.completed` event and passes
    /// the same checks as a non-streamed response; text deltas are a preview.
    private func streamedResponse(for request: URLRequest, limits: Limits,
                                  progress: Progress) async throws -> OpenAITextResult {
        let bytes: any AsyncSequence<UInt8, any Error>
        let response: URLResponse
        do {
            (bytes, response) = try await transport.bytes(for: request)
        } catch {
            throw Self.transportIssue(error)
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == Self.endpoint else {
            throw OpenAITextIssue.invalidResponse
        }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw OpenAITextIssue.credentialsRejected
        case 429: throw OpenAITextIssue.usageLimitReached
        default: throw OpenAITextIssue.requestRejected
        }

        var reader = StreamReader(maximumCharacters: limits.responseCharacters)
        var line: [UInt8] = []
        var total = 0
        var shown = 0
        var lastShown = ContinuousClock.now - Self.progressInterval
        func consume(_ line: [UInt8]) async throws {
            try reader.consume(line)
            guard reader.text.count > shown, ContinuousClock.now - lastShown >= Self.progressInterval else { return }
            shown = reader.text.count; lastShown = .now
            await progress(reader.text)
            try Task.checkCancellation()
        }
        do {
            for try await byte in bytes {
                total += 1
                guard total <= Self.maximumStreamBytes else { throw OpenAITextIssue.responseTooLarge }
                if byte == 0x0A {
                    try await consume(line); line.removeAll(keepingCapacity: true)
                    if reader.final != nil { break }
                } else {
                    line.append(byte)
                    guard line.count <= limits.responseBytes else { throw OpenAITextIssue.responseTooLarge }
                }
            }
            if reader.final == nil, !line.isEmpty { try await consume(line) }
        } catch let issue as OpenAITextIssue {
            throw issue
        } catch {
            throw Self.transportIssue(error)
        }
        try Task.checkCancellation()
        guard let final = reader.final else { throw OpenAITextIssue.incompleteResponse }
        return try result(from: final, limits: limits)
    }

    private static func transportIssue(_ error: any Error) -> any Error {
        if error is CancellationError { return CancellationError() }
        if let error = error as? URLError, error.code == .cancelled { return CancellationError() }
        return OpenAITextIssue.networkUnavailable
    }

    private func result(from decoded: ResponseBody, limits: Limits) throws -> OpenAITextResult {
        guard !decoded.id.isEmpty, !decoded.model.isEmpty else {
            throw OpenAITextIssue.invalidResponse
        }
        guard decoded.status == "completed" else { throw OpenAITextIssue.incompleteResponse }
        let content = decoded.output
            .filter { $0.type == "message" }
            .flatMap { $0.content ?? [] }
        guard !content.contains(where: { $0.type == "refusal" || $0.refusal != nil }) else {
            throw OpenAITextIssue.refusedResponse
        }
        let text = content
            .filter { $0.type == "output_text" }
            .compactMap(\.text)
            .joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OpenAITextIssue.emptyResponse
        }
        guard text.count <= limits.responseCharacters else {
            throw OpenAITextIssue.responseTooLarge
        }
        var citations: [OpenAIWebCitation] = []
        for annotation in content.flatMap({ $0.annotations ?? [] }) where annotation.type == "url_citation" {
            guard let citation = Self.citation(annotation), !citations.contains(where: { $0.url == citation.url }) else { continue }
            citations.append(citation)
        }
        return OpenAITextResult(text: text, model: decoded.model, responseID: decoded.id, citations: citations,
                                usage: Self.usage(decoded))
    }

    private static func usage(_ decoded: ResponseBody) -> OpenAITextUsage? {
        decoded.usage.flatMap { usage -> OpenAITextUsage? in
            guard let input = usage.inputTokens, let output = usage.outputTokens,
                  (0...100_000_000).contains(input), (0...100_000_000).contains(output) else { return nil }
            return OpenAITextUsage(inputTokens: input, outputTokens: output)
        }
    }

    /// A cited page is kept only as an https address with a host; anything else is dropped.
    private static func citation(_ annotation: ResponseBody.Output.Content.Annotation) -> OpenAIWebCitation? {
        guard let raw = annotation.url, raw.count <= 2_048, let url = URL(string: raw),
              url.scheme?.lowercased() == "https", url.host(percentEncoded: false)?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        let title = (annotation.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return OpenAIWebCitation(url: url, title: title.isEmpty || title.count > 300 ? (url.host(percentEncoded: false) ?? raw) : title)
    }

    /// Reasoning effort sent only to the model family chosen for clinical text;
    /// other models may reject the parameter, so they keep the API default.
    static func reasoningEffort(for model: String) -> String? {
        model.hasPrefix("gpt-6.2-sol") ? "low" : nil
    }

    private func isSafeModel(_ model: String) -> Bool {
        guard (1...256).contains(model.utf8.count) else { return false }
        return model.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) &&
            !CharacterSet.whitespacesAndNewlines.contains($0)
        }
    }

    private func isSafeAPIKey(_ apiKey: String) -> Bool {
        guard (1...4_096).contains(apiKey.utf8.count) else { return false }
        return apiKey.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    private struct RequestBody: Encodable {
        let model: String
        let input: String
        let instructions: String
        let store: Bool
        let maxOutputTokens: Int
        let text: RequestText?
        let reasoning: RequestReasoning?
        /// Present only for a streamed request, so other requests keep the same body.
        let stream: Bool?
        /// Present only when web search is allowed for this request.
        let tools: [RequestTool]?

        enum CodingKeys: String, CodingKey {
            case model, input, instructions, store, text, reasoning, stream, tools
            case maxOutputTokens = "max_output_tokens"
        }
    }

    private struct RequestTool: Encodable, Sendable {
        let type: String
    }

    private struct RequestReasoning: Encodable, Sendable {
        let effort: String
    }

    private struct RequestText: Encodable, Sendable {
        let format: JSONSchemaFormat

        init(_ responseFormat: OpenAITextResponseFormat) {
            switch responseFormat {
            case .progressiveSummary:
                format = .progressiveSummary
            case .patientWiki:
                format = .patientWiki
            case .patientWikiIngest:
                format = .patientWikiIngest
            case .patientOverview:
                format = .patientOverview
            case .assistantIntent:
                format = .assistantIntent
            case .diagnosisSuggestions:
                format = .diagnosisSuggestions
            case .recordsAnswer:
                format = .recordsAnswer
            case .snomedSearchTerms:
                format = .snomedSearchTerms
            case .vaultConceptSynthesis:
                format = .vaultConceptSynthesis
            }
        }
    }

    private struct JSONSchemaFormat: Encodable, Sendable {
        let type = "json_schema"
        let name: String
        let strict = true
        let schema: ObjectSchema

        static let assistantIntent = JSONSchemaFormat(name: "assistant_intent", schema: ObjectSchema(
            properties: ["action": .string(enumValues: ["openPatient", "openHistory", "askPatient", "prepareDocument", "searchRecords", "searchWeb", "searchVisits", "unsupported"]),
                         "query": .string(enumValues: nil)], required: ["action", "query"]))

        static let recordsAnswer = JSONSchemaFormat(name: "records_answer", schema: ObjectSchema(
            properties: ["summary": .string(enumValues: nil),
                         "rows": .array(items: .object(ObjectSchema(properties: [
                             "patient": .string(enumValues: nil), "text": .string(enumValues: nil),
                             "sources": .array(items: .string(enumValues: nil), maxItems: 50)
                         ], required: ["patient", "text", "sources"])), maxItems: 300)],
            required: ["summary", "rows"]))

        static let snomedSearchTerms = JSONSchemaFormat(name: "snomed_search_terms", schema: ObjectSchema(
            properties: ["items": .array(items: .object(ObjectSchema(properties: [
                "index": .string(enumValues: nil),
                "terms": .array(items: .string(enumValues: nil), maxItems: 3)
            ], required: ["index", "terms"])), maxItems: 400)],
            required: ["items"]))

        static let diagnosisSuggestions = JSONSchemaFormat(name: "diagnosis_suggestions", schema: ObjectSchema(
            properties: ["diagnoses": .array(items: .object(ObjectSchema(
                properties: ["code": .string(enumValues: nil)], required: ["code"])), maxItems: 3)],
            required: ["diagnoses"]))

        private static let wikiParagraph = ObjectSchema(properties: [
            "text": .string(enumValues: nil),
            "sources": .array(items: .string(enumValues: nil), maxItems: 1_000)
        ], required: ["text", "sources"])

        private static let wikiFact = ObjectSchema(properties: [
            "kind": .string(enumValues: PatientWikiFactKind.allCases.map(\.rawValue)),
            "label": .string(enumValues: nil), "text": .string(enumValues: nil),
            "source": .string(enumValues: nil), "quote": .string(enumValues: nil),
            "date": .string(enumValues: nil),
            "clinicalStatus": .string(enumValues: ["active", "resolved", "unknown"]),
            "certainty": .string(enumValues: ["confirmed", "suspected", "refuted", "unknown"]),
            "medicationUse": .string(enumValues: ["reported", "prescribed", "unknown"]),
            "dosage": .string(enumValues: nil),
            "measurement": .string(enumValues: ["", "weight", "hba1c"]),
            "value": .string(enumValues: nil), "unit": .string(enumValues: ["", "kg", "%"]),
            "method": .string(enumValues: nil),
            "observationStatus": .string(enumValues: ["final", "preliminary", "corrected", "unknown"]),
            "ips": .object(ObjectSchema(properties: [
                "course": .string(enumValues: ["chronic", "recurrent", "current", "unknown"]),
                "frequency": .string(enumValues: nil), "route": .string(enumValues: nil),
                "eventStatus": .string(enumValues: ["completed", "planned", "unknown"]),
                "nextDate": .string(enumValues: nil),
                "socialDomain": .string(enumValues: [""] + PatientIPSSocialDomain.allCases.map(\.rawValue))
            ], required: ["course", "frequency", "route", "eventStatus", "nextDate", "socialDomain"]))
        ], required: ["kind", "label", "text", "source", "quote", "date", "clinicalStatus", "certainty",
                      "medicationUse", "dosage", "measurement", "value", "unit", "method", "observationStatus", "ips"])

        static let patientWiki = JSONSchemaFormat(name: "patient_wiki_pages", schema: ObjectSchema(properties: [
            "overview": .object(wikiParagraph),
            "pages": .array(items: .object(ObjectSchema(properties: [
                "path": .string(enumValues: nil), "title": .string(enumValues: nil),
                "markdown": .string(enumValues: nil),
                "sources": .array(items: .string(enumValues: nil), maxItems: 1_000)
            ], required: ["path", "title", "markdown", "sources"])), maxItems: PatientWikiGeneration.maximumPages),
            "facts": .array(items: .object(wikiFact), maxItems: 100)
        ], required: ["overview", "pages", "facts"]))

        /// Same fields as the full wiki; pages holds only the pages created or replaced and may be empty.
        static let patientWikiIngest = JSONSchemaFormat(name: "patient_wiki_ingest", schema: ObjectSchema(properties: [
            "overview": .object(wikiParagraph),
            "pages": .array(items: .object(ObjectSchema(properties: [
                "path": .string(enumValues: nil), "title": .string(enumValues: nil),
                "markdown": .string(enumValues: nil),
                "sources": .array(items: .string(enumValues: nil), maxItems: 1_000)
            ], required: ["path", "title", "markdown", "sources"])), maxItems: PatientWikiGeneration.maximumPages),
            "facts": .array(items: .object(wikiFact), maxItems: 100)
        ], required: ["overview", "pages", "facts"]))

        static let vaultConceptSynthesis = JSONSchemaFormat(name: "vault_concept_synthesis", schema: wikiParagraph)

        static let patientOverview = JSONSchemaFormat(name: "patient_overview", schema: ObjectSchema(properties: [
            "summary": .object(wikiParagraph),
            "pending": .array(items: .object(wikiParagraph), maxItems: PatientOverviewGeneration.maximumPendingItems)
        ], required: ["summary", "pending"]))

        static let progressiveSummary = JSONSchemaFormat(
            name: "progressive_summary_operations",
            schema: ObjectSchema(
                properties: [
                    "operations": .array(
                        items: .object(ObjectSchema(
                            properties: [
                                "action": .string(enumValues: ["add", "replace"]),
                                "target_item_index": .nullableInteger,
                                "block_index": .nullableInteger,
                                "text": .string(enumValues: nil),
                            ],
                            required: ["action", "target_item_index", "block_index", "text"]
                        )),
                        maxItems: 16
                    ),
                ],
                required: ["operations"]
            )
        )
    }

    /// Strict JSON schemas, also used for the arguments of the tools a caller offers to the model.
    struct ObjectSchema: Encodable, Sendable {
        let type = "object"
        let properties: [String: SchemaProperty]
        let required: [String]
        let additionalProperties = false
    }

    indirect enum SchemaProperty: Encodable, Sendable {
        case string(enumValues: [String]?)
        case nullableInteger
        case array(items: SchemaProperty, maxItems: Int)
        case object(ObjectSchema)

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case let .string(enumValues):
                try container.encode("string", forKey: .type)
                try container.encodeIfPresent(enumValues, forKey: .enumValues)
            case .nullableInteger:
                try container.encode(["integer", "null"], forKey: .type)
            case let .array(items, maxItems):
                try container.encode("array", forKey: .type)
                try container.encode(items, forKey: .items)
                try container.encode(maxItems, forKey: .maxItems)
            case let .object(schema):
                try schema.encode(to: encoder)
            }
        }

        private enum CodingKeys: String, CodingKey {
            case type, items
            case enumValues = "enum"
            case maxItems = "maxItems"
        }
    }

    /// Server-sent events of a streamed response, dispatched on each event's JSON `type`.
    private struct StreamReader {
        let maximumCharacters: Int
        private(set) var text = ""
        private(set) var final: ResponseBody?

        private struct Event: Decodable {
            let type: String
            let delta: String?
            let code: String?
        }
        private struct Terminal: Decodable { let response: ResponseBody }

        mutating func consume(_ bytes: [UInt8]) throws {
            var line = String(decoding: bytes, as: UTF8.self)
            if line.hasSuffix("\r") { line.removeLast() }
            guard line.hasPrefix("data:") else { return }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard payload != "[DONE]", !payload.isEmpty else { return }
            let data = Data(payload.utf8)
            guard let event = try? JSONDecoder().decode(Event.self, from: data) else {
                throw OpenAITextIssue.invalidResponse
            }
            switch event.type {
            case "response.output_text.delta":
                guard let delta = event.delta else { throw OpenAITextIssue.invalidResponse }
                text += delta
                guard text.count <= maximumCharacters else {
                    throw OpenAITextIssue.responseTooLarge
                }
            case "response.refusal.delta", "response.refusal.done":
                throw OpenAITextIssue.refusedResponse
            case "response.completed":
                guard let terminal = try? JSONDecoder().decode(Terminal.self, from: data) else {
                    throw OpenAITextIssue.invalidResponse
                }
                final = terminal.response
            case "response.incomplete", "response.failed":
                throw OpenAITextIssue.incompleteResponse
            case "error":
                switch event.code {
                case "rate_limit_exceeded", "insufficient_quota": throw OpenAITextIssue.usageLimitReached
                default: throw OpenAITextIssue.requestRejected
                }
            default:
                break
            }
        }
    }

    private struct ResponseBody: Decodable {
        struct Output: Decodable {
            struct Content: Decodable {
                struct Annotation: Decodable {
                    let type: String
                    let url: String?
                    let title: String?
                }
                let type: String
                let text: String?
                let refusal: String?
                let annotations: [Annotation]?
            }

            let type: String
            let content: [Content]?
        }

        struct Usage: Decodable {
            let inputTokens: Int?
            let outputTokens: Int?

            enum CodingKeys: String, CodingKey {
                case inputTokens = "input_tokens"
                case outputTokens = "output_tokens"
            }

            /// Accounting only: an unexpected shape drops the counts, never the answer.
            init(from decoder: any Decoder) {
                let container = try? decoder.container(keyedBy: CodingKeys.self)
                inputTokens = (try? container?.decodeIfPresent(Int.self, forKey: .inputTokens)) ?? nil
                outputTokens = (try? container?.decodeIfPresent(Int.self, forKey: .outputTokens)) ?? nil
            }
        }

        let id: String
        let model: String
        let status: String
        let output: [Output]
        let usage: Usage?
    }
}

/// Function calling on the Responses API with `store: false`: nothing stays with the provider, so
/// every round resends the question, the model's output items and the app's function outputs.
extension OpenAITextService {
    /// Receives the number of tool calls answered so far, after each one.
    typealias ToolProgress = @MainActor @Sendable (_ toolCalls: Int) async -> Void

    /// `history` goes first, oldest first, as user and assistant messages; the question comes after it.
    func respondWithTools(
        input: String,
        instructions: String,
        model: String,
        apiKey: String,
        tools: [OpenAITextTool],
        history: [OpenAIConversationTurn] = [],
        responseFormat: OpenAITextResponseFormat? = nil,
        limits loop: OpenAIToolLoopLimits = .standard,
        onToolCall progress: ToolProgress? = nil
    ) async throws -> OpenAIToolLoopResult {
        try Task.checkCancellation()
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OpenAITextIssue.emptyInput }
        let historyCharacters = history.reduce(0) { $0 + $1.user.count + $1.assistant.count }
        guard input.count + historyCharacters <= Self.maximumInputCharacters else { throw OpenAITextIssue.inputTooLong }
        guard !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              instructions.count <= Self.maximumInstructionCharacters else {
            throw OpenAITextIssue.invalidInstructions
        }
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeModel(normalizedModel) else { throw OpenAITextIssue.invalidModel }
        let normalizedAPIKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeAPIKey(normalizedAPIKey) else { throw OpenAITextIssue.invalidAPIKey }
        let names = tools.map(\.name)
        guard !tools.isEmpty, Set(names).count == names.count,
              names.allSatisfy({ $0.range(of: "^[a-z0-9_]{1,64}$", options: .regularExpression) != nil }),
              loop.maximumRounds >= 2, loop.maximumCallsPerRound >= 1,
              loop.maximumOutputCharactersPerCall > 200, loop.maximumTotalOutputCharacters > 0 else {
            throw OpenAITextIssue.invalidInstructions
        }

        let limits = Limits.for(responseFormat)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func object(_ value: some Encodable) throws -> Any {
            try JSONSerialization.jsonObject(with: encoder.encode(value))
        }
        let definitions: [Any] = try tools.map { tool in
            ["type": "function", "name": tool.name, "description": tool.description, "strict": true,
             "parameters": try object(tool.parameters)]
        }
        let text = try responseFormat.map { try object(RequestText($0)) }
        let effort = Self.reasoningEffort(for: normalizedModel)
        var items: [Any] = history.flatMap { turn -> [Any] in
            [["role": "user", "content": turn.user], ["role": "assistant", "content": turn.assistant]]
        }
        items.append(["role": "user", "content": input])
        var records: [OpenAIToolCallRecord] = []
        var spent = 0
        var usage: OpenAITextUsage? = OpenAITextUsage(inputTokens: 0, outputTokens: 0)
        for round in 1...loop.maximumRounds {
            try Task.checkCancellation()
            let allowsTools = round < loop.maximumRounds && spent < loop.maximumTotalOutputCharacters
            var body: [String: Any] = [
                "model": normalizedModel, "instructions": instructions, "input": items, "store": false,
                "max_output_tokens": limits.maxOutputTokens, "tools": definitions,
                "tool_choice": allowsTools ? "auto" : "none",
            ]
            if let text { body["text"] = text }
            if let effort {
                // Without storage, the model's reasoning returns only as encrypted content.
                body["reasoning"] = ["effort": effort]
                body["include"] = ["reasoning.encrypted_content"]
            }
            let data = try await send(body, apiKey: normalizedAPIKey, limits: limits)
            guard let decoded = try? JSONDecoder().decode(ResponseBody.self, from: data),
                  let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let output = response["output"] as? [[String: Any]] else {
                throw OpenAITextIssue.invalidResponse
            }
            if let reported = Self.usage(decoded) { usage = usage.map { $0 + reported } } else { usage = nil }
            let calls = output.filter { $0["type"] as? String == "function_call" }
            guard !calls.isEmpty else {
                var final = try result(from: decoded, limits: limits)
                final.usage = usage
                return OpenAIToolLoopResult(result: final, rounds: round, calls: records)
            }
            guard allowsTools, decoded.status == "completed" else { throw OpenAITextIssue.incompleteResponse }
            items += Self.resent(output)
            for (index, call) in calls.enumerated() {
                try Task.checkCancellation()
                guard let callID = call["call_id"] as? String, (1...256).contains(callID.count) else {
                    throw OpenAITextIssue.invalidResponse
                }
                let (text, record) = try await Self.execute(call, index: index, tools: tools, limits: loop,
                                                            remaining: loop.maximumTotalOutputCharacters - spent)
                spent += text.count
                records.append(record)
                items.append(["type": "function_call_output", "call_id": callID, "output": text])
                if let progress { await progress(records.count) }
            }
        }
        throw OpenAITextIssue.incompleteResponse
    }

    /// The output items that go back in the next round. Reasoning returns only with its encrypted
    /// content; when a reasoning item lacks it, it is dropped and the other items lose their ids,
    /// which would otherwise point to the missing item.
    private static func resent(_ output: [[String: Any]]) -> [Any] {
        let kept = output.filter { ["message", "function_call", "reasoning"].contains($0["type"] as? String ?? "") }
        let complete = kept.allSatisfy { $0["type"] as? String != "reasoning" || $0["encrypted_content"] is String }
        if complete { return kept }
        return kept.filter { $0["type"] as? String != "reasoning" }.map { item in
            var item = item
            item["id"] = nil
            return item
        }
    }

    private static let unknownToolName = "desconhecida"

    private static func execute(_ call: [String: Any], index: Int, tools: [OpenAITextTool],
                                limits: OpenAIToolLoopLimits, remaining: Int) async throws
        -> (String, OpenAIToolCallRecord) {
        let tool = tools.first { $0.name == call["name"] as? String }
        func refused(_ message: String, _ outcome: OpenAIToolCallRecord.Outcome) -> (String, OpenAIToolCallRecord) {
            let text = "Erro: " + message
            return (text, OpenAIToolCallRecord(name: tool?.name ?? unknownToolName, outcome: outcome,
                                               outputCharacters: text.count))
        }
        guard index < limits.maximumCallsPerRound else {
            return refused("limite de \(limits.maximumCallsPerRound) chamadas por rodada; repita na próxima, se ainda precisar.",
                           .overLimit)
        }
        guard let tool else { return refused("ferramenta desconhecida.", .unknownTool) }
        let cap = min(limits.maximumOutputCharactersPerCall, remaining)
        guard cap > 200 else {
            return refused("limite total de leitura atingido; responda com o que já foi lido.", .overLimit)
        }
        guard let raw = call["arguments"] as? String,
              let arguments = OpenAIToolArguments.decode(raw, schema: tool.parameters) else {
            return refused("argumentos inválidos para \(tool.name).", .invalidArguments)
        }
        let output: String
        do {
            output = try await tool.handler(arguments)
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as OpenAIToolFailure {
            return refused(failure.message, .failed)
        } catch {
            return refused("a leitura falhou.", .failed)
        }
        try Task.checkCancellation()
        guard output.count > cap else {
            return (output, OpenAIToolCallRecord(name: tool.name, outcome: .completed, outputCharacters: output.count))
        }
        let marker = "\n[Saída cortada pelo aplicativo: mostrados \(cap - 120) de \(output.count) caracteres.]"
        let text = String(output.prefix(cap - 120)) + marker
        return (text, OpenAIToolCallRecord(name: tool.name, outcome: .truncated, outputCharacters: text.count))
    }

    private func send(_ body: [String: Any], apiKey: String, limits: Limits) async throws -> Data {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = limits.timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            throw Self.transportIssue(error)
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == Self.endpoint else {
            throw OpenAITextIssue.invalidResponse
        }
        guard data.count <= limits.responseBytes else { throw OpenAITextIssue.responseTooLarge }
        switch http.statusCode {
        case 200..<300: return data
        case 401, 403: throw OpenAITextIssue.credentialsRejected
        case 429: throw OpenAITextIssue.usageLimitReached
        default: throw OpenAITextIssue.requestRejected
        }
    }
}

private final class OpenAINoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct OpenAIURLSessionTransport: OpenAITextTransport {
    private let session: URLSession
    private let longSession: URLSession
    private let streamingSession: URLSession

    init() {
        session = Self.session(resourceTimeout: 60)
        // Only a request that asks for more time (the multi-page wiki) waits up to its own timeout.
        longSession = Self.session(resourceTimeout: OpenAITextService.Limits.patientWiki.timeout,
                                   requestTimeout: OpenAITextService.Limits.patientWiki.timeout)
        // A streamed answer is visible while it is written, so it may take longer in total;
        // a silent connection still fails after 60 seconds.
        streamingSession = Self.session(resourceTimeout: 120)
    }

    private static func session(resourceTimeout: TimeInterval, requestTimeout: TimeInterval = 60) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(
            configuration: configuration,
            delegate: OpenAINoRedirectDelegate(),
            delegateQueue: nil
        )
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await (request.timeoutInterval > 60 ? longSession : session).data(for: request)
    }

    func bytes(for request: URLRequest) async throws -> (any AsyncSequence<UInt8, any Error>, URLResponse) {
        let (bytes, response) = try await streamingSession.bytes(for: request)
        return (bytes, response)
    }
}
