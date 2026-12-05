// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// A function the model may call during one request. The caller decides what it reads; the loop
/// only checks the arguments against the strict schema and bounds what goes back to the model.
struct OpenAITextTool: Sendable {
    typealias Handler = @Sendable (OpenAIToolArguments) async throws -> String

    let name: String
    let description: String
    let parameters: OpenAITextService.ObjectSchema
    let handler: Handler
}

/// A refusal the model may read, such as an unknown source id. Never carries a stack or a path.
struct OpenAIToolFailure: Error, Equatable, Sendable {
    let message: String
}

indirect enum OpenAIToolArgument: Equatable, Sendable {
    case string(String)
    case integer(Int)
    case null
    case array([OpenAIToolArgument])
    case object([String: OpenAIToolArgument])
}

/// Arguments already checked against the tool's schema: every property present, none extra.
struct OpenAIToolArguments: Equatable, Sendable {
    let values: [String: OpenAIToolArgument]

    func string(_ key: String) -> String? {
        if case let .string(value) = values[key] { value } else { nil }
    }

    func integer(_ key: String) -> Int? {
        if case let .integer(value) = values[key] { value } else { nil }
    }

    static let maximumCharacters = 20_000

    /// nil when the text is not JSON or does not match the schema exactly.
    static func decode(_ json: String, schema: OpenAITextService.ObjectSchema) -> Self? {
        guard json.count <= maximumCharacters,
              let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let values = Self.object(object, schema: schema) else { return nil }
        return Self(values: values)
    }

    private static func object(_ object: [String: Any], schema: OpenAITextService.ObjectSchema)
        -> [String: OpenAIToolArgument]? {
        guard Set(object.keys) == Set(schema.properties.keys), Set(schema.required).isSubset(of: object.keys) else {
            return nil
        }
        var values: [String: OpenAIToolArgument] = [:]
        for (key, property) in schema.properties {
            guard let raw = object[key], let value = Self.value(raw, property: property) else { return nil }
            values[key] = value
        }
        return values
    }

    private static func value(_ raw: Any, property: OpenAITextService.SchemaProperty) -> OpenAIToolArgument? {
        switch property {
        case let .string(enumValues):
            guard let text = raw as? String, !(raw is NSNumber),
                  enumValues.map({ $0.contains(text) }) ?? true else { return nil }
            return .string(text)
        case .nullableInteger:
            if raw is NSNull { return .null }
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let double = number.doubleValue
            guard double.rounded() == double, abs(double) <= 1_000_000_000 else { return nil }
            return .integer(Int(double))
        case let .array(items, maxItems):
            guard let array = raw as? [Any], array.count <= maxItems else { return nil }
            let values = array.compactMap { value($0, property: items) }
            return values.count == array.count ? .array(values) : nil
        case let .object(schema):
            return (raw as? [String: Any]).flatMap { object($0, schema: schema) }.map(OpenAIToolArgument.object)
        }
    }
}

/// An earlier exchange the app resends before the question, since `store: false` keeps nothing with
/// the provider: the professional's text and the final answer, never tool outputs.
struct OpenAIConversationTurn: Equatable, Sendable {
    let user: String
    let assistant: String
}

struct OpenAIToolLoopLimits: Equatable, Sendable {
    /// Requests in one loop; the last one has tools turned off, so the model must answer.
    var maximumRounds = 8
    /// Calls beyond this in one response get an error output instead of running.
    var maximumCallsPerRound = 8
    /// Characters of every tool output together; past it the model must answer with what it read.
    var maximumTotalOutputCharacters = 180_000
    /// A longer output is cut with an explicit marker.
    var maximumOutputCharactersPerCall = 20_000

    static let standard = Self()
}

/// One call as the loop handled it: the tool name and the outcome, never its arguments or output.
struct OpenAIToolCallRecord: Equatable, Sendable {
    enum Outcome: String, Equatable, Sendable {
        case completed, truncated, unknownTool, invalidArguments, failed, overLimit
    }

    /// The tool's name, or "desconhecida" when the model named a tool that was not offered.
    let name: String
    let outcome: Outcome
    let outputCharacters: Int
}

struct OpenAIToolLoopResult: Sendable {
    /// The final answer; `usage` sums every round, or is nil when a round did not report it.
    let result: OpenAITextResult
    let rounds: Int
    let calls: [OpenAIToolCallRecord]
}
