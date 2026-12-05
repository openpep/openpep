// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Decision models answer closed questions with probabilities and never write text.
enum DecisionProvider: String, CaseIterable, Sendable {
    case openAI, jev

    var endpoint: URL {
        switch self {
        case .openAI: URL(string: "https://api.openai.com/v1/decisions")!
        case .jev: URL(string: "https://api.typesafe.ai/v1/systemone")!
        }
    }

    /// Pinned model; calibrated thresholds belong to one version.
    var model: String {
        switch self {
        case .openAI: "gpt-6-luna"
        case .jev: "jev-1.14.0"
        }
    }
}

struct DecisionOption: Equatable, Sendable {
    let value: String
    let description: String
}

enum DecisionQuestion: Equatable, Sendable {
    case predicate(name: String, instructions: String)
    case choice(name: String, instructions: String, options: [DecisionOption])
    case score(name: String, instructions: String, levels: [String])

    var name: String {
        switch self {
        case let .predicate(name, _), let .choice(name, _, _), let .score(name, _, _): name
        }
    }
}

enum DecisionAnswer: Equatable, Sendable {
    case predicate(probability: Double)
    case choice(value: String, confidence: Double, probabilities: [String: Double])
    case score(score: Double, confidence: Double)
    case refusal
}

struct DecisionResult: Equatable, Sendable {
    let provider: DecisionProvider
    let model: String
    /// Keyed by question name; every question has exactly one answer.
    let answers: [String: DecisionAnswer]
    let inputTokens: Int?
}

enum DecisionIssue: Error, LocalizedError, Equatable, Sendable {
    case invalidQuestions, invalidAPIKey, credentialsRejected, usageLimitReached,
         requestRejected, networkUnavailable, invalidResponse, responseTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidQuestions: "As perguntas ao modelo de decisão estão fora dos limites aceitos."
        case .invalidAPIKey: "A chave do modelo de decisão não está disponível ou é inválida."
        case .credentialsRejected: "O provedor recusou a chave do modelo de decisão."
        case .usageLimitReached: "O provedor do modelo de decisão recusou a solicitação por limite de uso."
        case .requestRejected: "O provedor do modelo de decisão recusou a solicitação."
        case .networkUnavailable: "Não foi possível falar com o modelo de decisão. Confira a conexão."
        case .invalidResponse: "O modelo de decisão devolveu uma resposta que o aplicativo não reconhece."
        case .responseTooLarge: "A resposta do modelo de decisão excedeu o limite aceito."
        }
    }
}

/// HTTP client for the OpenAI Decisions API and TypeSafe Jev, without SDKs.
struct DecisionService: Sendable {
    static let maximumQuestions = 400
    static let maximumStateCharacters = 200_000
    private static let maximumResponseBytes = 4 * 1_048_576

    private let transport: any OpenAITextTransport

    init() { self.init(transport: DecisionURLSessionTransport()) }
    init(transport: any OpenAITextTransport) { self.transport = transport }

    func decide(state: String, questions: [DecisionQuestion], provider: DecisionProvider,
                apiKey: String) async throws -> DecisionResult {
        try Task.checkCancellation()
        try Self.validate(state: state, questions: questions)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...4_096).contains(key.utf8.count),
              key.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw DecisionIssue.invalidAPIKey
        }
        var request = URLRequest(url: provider.endpoint)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.body(state: state, questions: questions,
                                                                              provider: provider),
                                                      options: [.sortedKeys])
        let data: Data, response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw DecisionIssue.networkUnavailable
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == provider.endpoint else {
            throw DecisionIssue.invalidResponse
        }
        guard data.count <= Self.maximumResponseBytes else { throw DecisionIssue.responseTooLarge }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw DecisionIssue.credentialsRejected
        case 429: throw DecisionIssue.usageLimitReached
        case 500..<600: throw DecisionIssue.networkUnavailable
        default: throw DecisionIssue.requestRejected
        }
        return try Self.parse(data, questions: questions, provider: provider)
    }

    static func validate(state: String, questions: [DecisionQuestion]) throws {
        guard !state.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              state.count <= maximumStateCharacters,
              (1...maximumQuestions).contains(questions.count),
              Set(questions.map(\.name)).count == questions.count else { throw DecisionIssue.invalidQuestions }
        for question in questions {
            guard (1...128).contains(question.name.count),
                  question.name.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil else {
                throw DecisionIssue.invalidQuestions
            }
            switch question {
            case let .predicate(_, instructions):
                guard !instructions.isEmpty else { throw DecisionIssue.invalidQuestions }
            case let .choice(_, instructions, options):
                guard !instructions.isEmpty, (2...255).contains(options.count),
                      Set(options.map(\.value)).count == options.count,
                      options.allSatisfy({ !$0.value.isEmpty }) else { throw DecisionIssue.invalidQuestions }
            case let .score(_, instructions, levels):
                guard !instructions.isEmpty, (2...10).contains(levels.count),
                      levels.allSatisfy({ !$0.isEmpty }) else { throw DecisionIssue.invalidQuestions }
            }
        }
    }

    static func body(state: String, questions: [DecisionQuestion], provider: DecisionProvider) -> [String: Any] {
        switch provider {
        case .openAI:
            return ["model": provider.model, "input": state, "questions": questions.map { question -> [String: Any] in
                switch question {
                case let .predicate(name, instructions):
                    return ["type": "predicate", "name": name, "instructions": instructions]
                case let .choice(name, instructions, options):
                    return ["type": "choice", "name": name, "instructions": instructions,
                            "choices": options.map { ["value": $0.value, "description": $0.description] }]
                case let .score(name, instructions, levels):
                    return ["type": "score", "name": name, "instructions": instructions,
                            "levels": levels.map { ["label": $0] }]
                }
            }]
        case .jev:
            var map: [String: Any] = [:]
            for question in questions {
                switch question {
                case let .predicate(name, instructions):
                    map[name] = ["type": "noul", "instructions": instructions]
                case let .choice(name, instructions, options):
                    map[name] = ["type": "choice", "instructions": instructions,
                                 "criteria": Dictionary(uniqueKeysWithValues: options.map { ($0.value, $0.description) })]
                case let .score(name, instructions, levels):
                    map[name] = ["type": "score", "instructions": instructions, "criteria": levels]
                }
            }
            return ["model": provider.model, "state": state, "questions": map]
        }
    }

    static func parse(_ data: Data, questions: [DecisionQuestion], provider: DecisionProvider) throws -> DecisionResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = root["model"] as? String, !model.isEmpty else { throw DecisionIssue.invalidResponse }
        let usage = root["usage"] as? [String: Any]
        var answers: [String: DecisionAnswer] = [:]
        switch provider {
        case .openAI:
            guard let list = root["answers"] as? [[String: Any]], list.count == questions.count else {
                throw DecisionIssue.invalidResponse
            }
            // Answers come in question order; a returned name must match.
            for (question, raw) in zip(questions, list) {
                if let name = raw["name"] as? String, name != question.name { throw DecisionIssue.invalidResponse }
                answers[question.name] = try answer(raw, for: question, provider: provider)
            }
        case .jev:
            guard let map = root["answers"] as? [String: Any], map.count == questions.count else {
                throw DecisionIssue.invalidResponse
            }
            for question in questions {
                guard let raw = map[question.name] as? [String: Any] else { throw DecisionIssue.invalidResponse }
                answers[question.name] = try answer(raw, for: question, provider: provider)
            }
        }
        return DecisionResult(provider: provider, model: model, answers: answers,
                              inputTokens: usage?["input_tokens"] as? Int)
    }

    private static func probability(_ value: Any?) throws -> Double {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw DecisionIssue.invalidResponse
        }
        let double = number.doubleValue
        guard double.isFinite, (0...1).contains(double) else { throw DecisionIssue.invalidResponse }
        return double
    }

    private static func answer(_ raw: [String: Any], for question: DecisionQuestion,
                               provider: DecisionProvider) throws -> DecisionAnswer {
        let type = raw["type"] as? String
        if type == "refusal" { return .refusal }
        switch question {
        case .predicate:
            guard type == (provider == .openAI ? "predicate" : "noul") else { throw DecisionIssue.invalidResponse }
            return .predicate(probability: try probability(raw[provider == .openAI ? "probability" : "noul"]))
        case let .choice(_, _, options):
            guard type == "choice", let chosen = raw["choice"] as? String,
                  options.contains(where: { $0.value == chosen }) else { throw DecisionIssue.invalidResponse }
            var probabilities: [String: Double] = [:]
            switch provider {
            case .openAI:
                for item in raw["probabilities"] as? [[String: Any]] ?? [] {
                    guard let value = item["value"] as? String, options.contains(where: { $0.value == value }) else {
                        throw DecisionIssue.invalidResponse
                    }
                    probabilities[value] = try probability(item["probability"])
                }
            case .jev:
                for (value, raw) in raw["probabilities"] as? [String: Any] ?? [:] {
                    guard options.contains(where: { $0.value == value }) else { throw DecisionIssue.invalidResponse }
                    probabilities[value] = try probability(raw)
                }
            }
            return .choice(value: chosen, confidence: try probability(raw["confidence"]), probabilities: probabilities)
        case let .score(_, _, levels):
            guard type == "score", let number = raw["score"] as? NSNumber, number.doubleValue.isFinite,
                  (0...Double(levels.count - 1)).contains(number.doubleValue) else { throw DecisionIssue.invalidResponse }
            return .score(score: number.doubleValue, confidence: try probability(raw["confidence"]))
        }
    }
}

private struct DecisionURLSessionTransport: OpenAITextTransport {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}
