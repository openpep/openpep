// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// Regenerates the demo wiki with the real model, once, in development: `make mac-wiki-freeze`.
/// It seeds the Ensaio in a temporary folder, sends each patient's sources with the current
/// prompt, keeps only responses whose pages pass the checks, drops facts the strict binder
/// refuses, turns dates into offsets from the seeding day and rewrites
/// `SyntheticPatientWikiResponses.swift`. Never runs in the gates.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENPEP_LIVE_BENCH"] == "1"
    && ProcessInfo.processInfo.environment["OPENPEP_FREEZE_DEMO_WIKI"] == "1"))
struct SyntheticWikiFreezeTests {
    @Test func freezeDemoWiki() async throws {
        let environment = ProcessInfo.processInfo.environment
        let key = try #require(environment["OPENAI_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }, "OPENAI_API_KEY ausente")
        let model = environment["OPENPEP_BENCH_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? AITextSettings.defaultModel
        let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-wiki-freeze-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let seededAt = Date()
        let vault = try SyntheticReleaseSeeder(seedsWiki: false).seed(in: parent, at: seededAt)

        var frozen: [String] = []
        var servedModel = ""
        for scenario in SyntheticPatientScenarios.patients {
            let patient = try #require(vault.patients.first { $0.displayName == scenario.name })
            let history = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                                vaultURL: vault.url, authorizationURL: vault.url)
            let context = try PatientWikiContext.load(context: history, corrections: "")
            let birthDate = try #require(patient.record?.birthDate)
            var accepted: String?
            for attempt in 1...3 where accepted == nil {
                let started = ContinuousClock.now
                let result = try await OpenAITextService().respond(input: context.input,
                    instructions: PatientWikiGeneration.instructions, model: model, apiKey: key, responseFormat: .patientWiki)
                print("[bench] wiki em páginas \(scenario.name), tentativa \(attempt): \(ContinuousClock.now - started) · "
                      + "modelo \(result.model) · entrada \(context.input.count) · saída \(result.text.count) caracteres")
                servedModel = result.model
                do {
                    accepted = try Self.freeze(result.text, context: context, seededAt: seededAt, birthDate: birthDate)
                } catch {
                    print("[bench] resposta recusada para \(scenario.name): \(error)")
                }
            }
            frozen.append(try #require(accepted, "\(scenario.name): nenhuma resposta passou na conferência"))
        }
        let destination = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "OpenPEP/SyntheticPatientWikiResponses.swift")
        try Data(Self.source(responses: frozen, model: servedModel, date: seededAt).utf8).write(to: destination, options: .atomic)
        print("[bench] escrito: \(destination.path)")
    }

    /// The response the seeder will replay: dates as offsets, only facts the strict binder accepts,
    /// and pages whose links and citations pass the checks on the day it was generated.
    static func freeze(_ text: String, context: PatientWikiContext, seededAt: Date, birthDate: String) throws -> String {
        let normalized = try SyntheticPatientWikiResponses.offsettingDates(text, seededAt: seededAt, birthDate: birthDate)
        guard try SyntheticPatientWikiResponses.resolvingDates(normalized, seededAt: seededAt, birthDate: birthDate) == text else {
            throw FreezeIssue.datesNotReversible()
        }
        // Any other date form would go stale on the next seeding day.
        let leftover = #"(?<![0-9])[0-9]{1,2}/[0-9]{1,2}/[0-9]{2,4}(?![0-9])|(?<![0-9/])[0-9]{1,2}/[0-9]{4}(?![0-9])"#
            + #"|(?<![0-9])[0-9]{4}-[0-9]{2}(?![0-9])"#
            + #"|(janeiro|fevereiro|março|abril|maio|junho|julho|agosto|setembro|outubro|novembro|dezembro)( de)? [0-9]{4}"#
        if let range = normalized.range(of: leftover, options: [.regularExpression, .caseInsensitive]) {
            throw FreezeIssue.datesNotReversible(String(normalized[range]))
        }
        var object = try #require(try JSONSerialization.jsonObject(with: Data(normalized.utf8)) as? [String: Any])
        let generation = try PatientWikiGeneration.decode(text, sourceCount: context.entries.count)
        // The demo reviewer accepts every fact and publishes the IPS, which refuses divergent versions
        // of one subject: of conflicting facts only the first stays, like a reviewer keeping one.
        var kept: [Int] = []
        var keptFacts: [PatientWikiFact] = []
        for index in generation.facts.indices {
            guard let fact = try? PatientWikiFact.bind([generation.facts[index]], to: context).first,
                  PatientWikiFact.conflictingIDs(in: keptFacts + [fact]).isEmpty,
                  !keptFacts.contains(where: { $0.id == fact.id }) else { continue }
            kept.append(index)
            keptFacts.append(fact)
        }
        let facts = try #require(object["facts"] as? [Any])
        object["facts"] = kept.map { facts[$0] }
        let bound = try PatientWikiFact.bind(kept.map { generation.facts[$0] }, to: context)
        let publication = generation.publication(context: context, sent: try context.sentCitations(), proposals: bound,
            omittedFactCount: 0, model: "freeze", generatedAt: "2026-01-01T00:00:00Z")
        guard publication.log.findings.isEmpty else {
            throw FreezeIssue.lint(publication.log.findings.map { "\($0.rule.rawValue) \($0.page) \($0.detail)" })
        }
        if kept.count < generation.facts.count {
            print("[bench] fatos descartados pelo binder estrito: \(generation.facts.count - kept.count)")
        }
        return try layout(object)
    }

    /// One overview line, one line per page and per fact, keys sorted.
    private static func layout(_ object: [String: Any]) throws -> String {
        func line(_ value: Any) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]),
                   as: UTF8.self)
        }
        let pages = try #require(object["pages"] as? [Any]).map(line)
        let facts = try #require(object["facts"] as? [Any]).map(line)
        return ["{", "  \"overview\": " + (try line(try #require(object["overview"]))) + ",",
                "  \"pages\": [", pages.map { "    " + $0 }.joined(separator: ",\n"), "  ],",
                "  \"facts\": [", facts.map { "    " + $0 }.joined(separator: ",\n"), "  ]", "}"]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func source(responses: [String], model: String, date: Date) throws -> String {
        let day = ISO8601DateFormatter.string(from: date, timeZone: TimeZone(identifier: "America/Sao_Paulo")!,
                                              formatOptions: [.withFullDate])
        var lines = [
            "// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>",
            "// SPDX-License-Identifier: AGPL-3.0-or-later",
            "",
            "/// Wiki em páginas e IPS da demonstração Ensaio, gerados uma vez pelo modelo \(model) em \(day),",
            "/// com o prompt `\(PatientWikiGeneration.prompt.id)`, a partir das fontes exatas que o aplicativo monta",
            "/// para cada cenário de `SyntheticPatientScenarios`, na mesma ordem. Regere com `make mac-wiki-freeze`.",
            "///",
            "/// Datas viram deslocamentos do dia em que a demo é semeada: `{{dia:-N}}` (dd/mm/aaaa) e `{{iso:-N}}`",
            "/// (aaaa-mm-dd) são N dias antes; `{{nascimento}}` e `{{nascimento-iso}}`, a data de nascimento.",
            "/// Só ficam respostas cujas páginas passam na conferência e fatos aceitos pelo binder estrito;",
            "/// entre versões divergentes do mesmo assunto, só a primeira, como antes de publicar o IPS.",
            "/// O seeder resolve as datas e usa o mesmo decode, binder, resolução de citações e conferência da geração real.",
            "enum SyntheticPatientWikiResponses {",
            "  static let model = \"\(model)\"",
            "  static let reviewer = \"Versão de demonstração\"",
            "",
            "  /// Uma resposta por cenário, na ordem de `SyntheticPatientScenarios.patients`.",
            "  static let responses: [String] = [",
        ]
        for (scenario, response) in zip(SyntheticPatientScenarios.patients, responses) {
            guard !response.contains("\"\"\"#") else { throw FreezeIssue.rawStringDelimiter }
            lines.append("    // \(scenario.name)")
            lines.append("    #\"\"\"")
            lines += response.components(separatedBy: "\n").map { "    " + $0 }
            lines.append("    \"\"\"#,")
        }
        lines.append("  ]")
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    enum FreezeIssue: Error, CustomStringConvertible {
        case datesNotReversible(String = "")
        case rawStringDelimiter
        case lint([String])

        var description: String {
            switch self {
            case let .datesNotReversible(found): "data fora dos formatos dd/mm/aaaa e aaaa-mm-dd: " + found
            case .rawStringDelimiter: "a resposta contém o delimitador da string"
            case let .lint(findings): "conferência: " + findings.joined(separator: "; ")
            }
        }
    }
}
