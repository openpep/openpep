// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

/// Read-only tools over one patient's record, for a question whose sources do not fit one request.
/// Everything is read once, before the model starts: the eligible sources, numbered [F#] as in a
/// single request, and this patient's wiki pages. The tools only answer from that copy, so they
/// cannot write, reach the network, another patient or the vault's concept pages.
struct PatientReadTools: Sendable {
    struct Wiki: Sendable {
        /// One line on the wiki as a whole: missing, invalid, current or outdated.
        let status: String
        /// Pages with their [F#] labels renumbered to the question's sources.
        let pages: [PatientWikiPage]
        /// Cited sources that changed or disappeared since the generation, per page.
        let warnings: [String: Int]
    }

    static let defaultReadCharacters = 8_000
    static let maximumReadCharacters = 16_000
    static let maximumSnippets = 40
    static let registrationOmitted = "[trecho do cadastro omitido]"

    let entries: [PatientHistoryEntry]
    /// The text each source sends to the model, as in a single request.
    let texts: [String]
    /// nil when the wiki is not offered: only part of the sources was selected, and its pages
    /// would quote the others.
    let wiki: Wiki?
    /// Labels start after this number: 0 for one patient; in a run over many patients, each patient's
    /// sources take the next free numbers, so a label never names two sources.
    var labelOffset = 0
    let log = PatientReadToolsLog()

    /// Reads the cited source files once to flag outdated pages; call it off the main actor.
    static func make(patient: PatientSummary, entries: [PatientHistoryEntry], wiki snapshot: PatientWikiSnapshot?,
                     labelOffset: Int = 0) -> Self {
        Self(entries: entries, texts: entries.map { UnifiedPrescription.clinicalText($0.text) },
             wiki: snapshot.map { wiki(patient: patient, entries: entries, snapshot: $0, labelOffset: labelOffset) },
             labelOffset: labelOffset)
    }

    private static func wiki(patient: PatientSummary, entries: [PatientHistoryEntry], snapshot: PatientWikiSnapshot,
                             labelOffset: Int) -> Wiki {
        if snapshot.summaryIssue != nil {
            return Wiki(status: "inválida; não pode ser lida", pages: [], warnings: [:])
        }
        guard let summary = snapshot.summary else {
            return Wiki(status: "ainda não existe", pages: [], warnings: [:])
        }
        let sources = summary.sources.filter { $0.path != "patient.yaml" }
        let changed = sources.filter { source in
            !entries.contains { $0.id == source.id && $0.source == source.path
                && PatientAIContext.digest(Data($0.text.utf8)) == source.sha256 }
        }.count
        let added = entries.filter { entry in !sources.contains { $0.id == entry.id } }.count
        var status = changed == 0 && added == 0
            ? "atual para as fontes do prontuário"
            : "desatualizada: \(added) fontes novas e \(changed) alteradas ou indisponíveis desde a geração"
        status += ", gerada em \(summary.generatedAt)"
        var pages = snapshot.pages ?? [summary.page]
        if snapshot.pagesIssue != nil {
            status += "; só o resumo pôde ser lido"
            pages = [summary.page]
        }
        let findings = PatientWikiLint.sources(pages, state: .current(for: patient, pages: pages,
            generationSourceIDs: Set(summary.sources.map(\.id))))
        let warnings = Dictionary(grouping: findings, by: \.page).mapValues(\.count)
        return Wiki(status: status, pages: pages.map { renumbered($0, entries: entries, labelOffset: labelOffset) }, warnings: warnings)
    }

    /// A page cites its own [F#] list; the model must cite the question's numbering, so each label
    /// becomes the number of the same source id, in one pass. A source outside the question is named
    /// as unavailable instead of keeping a number that would point to another source.
    /// As in a single request, registration stays out of a remote question: every paragraph that
    /// cites patient.yaml is replaced by a marker before anything else.
    static func renumbered(_ page: PatientWikiPage, entries: [PatientHistoryEntry], labelOffset: Int = 0) -> PatientWikiPage {
        var replacements: [String: String] = [:]
        for citation in page.citations where replacements[citation.label] == nil {
            if let index = entries.firstIndex(where: { $0.id == citation.id }) {
                replacements[citation.label] = "[F\(labelOffset + index + 1)]"
            } else {
                replacements[citation.label] = "[fonte não disponível]"
            }
        }
        let registration = Set(page.citations.filter { $0.path == "patient.yaml" }.map(\.label))
        let markdown = page.markdown.components(separatedBy: "\n\n").map { paragraph in
            PatientWikiMarkdown.citationLabels(in: paragraph).contains(where: registration.contains)
                ? registrationOmitted : paragraph
        }.joined(separator: "\n\n")
        var result = markdown
        let expression = try? NSRegularExpression(pattern: PatientWikiMarkdown.citationPattern)
        for match in (expression?.matches(in: markdown, range: NSRange(markdown.startIndex..., in: markdown)) ?? []).reversed() {
            guard let range = Range(match.range, in: result), let number = Range(match.range(at: 1), in: markdown) else { continue }
            result.replaceSubrange(range, with: replacements["F" + markdown[number]] ?? "[fonte não disponível]")
        }
        return PatientWikiPage(path: page.path, title: page.title, markdown: result, citations: [])
    }

    var tools: [OpenAITextTool] {
        var tools: [OpenAITextTool] = []
        if wiki != nil {
            tools.append(.init(name: "listar_paginas_wiki", description: """
                Lista as páginas da wiki de IA deste paciente, com título e alertas de fontes alteradas, e mostra o \
                índice. Comece por aqui.
                """, parameters: .init(properties: [:], required: []), handler: { _ in listWikiPages() }))
            tools.append(.init(name: "ler_pagina_wiki", description: """
                Lê uma página da wiki deste paciente pelo caminho da lista, como summary.md ou problemas/nome.md. \
                Os rótulos [F#] já correspondem às fontes do prontuário.
                """, parameters: .init(properties: ["caminho": .string(enumValues: nil)], required: ["caminho"]),
                handler: { try await readWikiPage($0.string("caminho") ?? "") }))
        }
        tools.append(.init(name: "listar_fontes", description: """
            Lista as fontes deste paciente, da mais recente para a mais antiga: rótulo [F#], título, data, estado, \
            tipo e tamanho.
            """, parameters: .init(properties: [:], required: []), handler: { _ in listSources() }))
        tools.append(.init(name: "ler_fonte", description: """
            Lê o texto de uma fonte pelo rótulo, como F3, em trechos de caracteres. inicio começa em 0; limite \
            até \(Self.maximumReadCharacters), padrão \(Self.defaultReadCharacters). Use null para o padrão.
            """, parameters: .init(properties: ["id": .string(enumValues: nil), "inicio": .nullableInteger,
                                                "limite": .nullableInteger], required: ["id", "inicio", "limite"]),
            handler: { try await readSource($0.string("id") ?? "", start: $0.integer("inicio"), limit: $0.integer("limite")) }))
        tools.append(.init(name: "buscar_no_prontuario", description: """
            Procura um termo exato, sem diferenciar maiúsculas e acentos, nas fontes e na wiki deste paciente e \
            devolve trechos com o rótulo [F#] de cada fonte. Use termos curtos.
            """, parameters: .init(properties: ["termo": .string(enumValues: nil)], required: ["termo"]),
            handler: { try await search($0.string("termo") ?? "") }))
        return tools
    }

    // MARK: - Tools

    func listWikiPages() -> String {
        guard let wiki else { return "A wiki não está disponível nesta pergunta." }
        var lines = ["Wiki de IA deste paciente: \(wiki.status). É síntese de IA: oriente-se por ela e confirme nas fontes [F#]."]
        guard !wiki.pages.isEmpty else {
            lines.append("Não há páginas para ler. Use listar_fontes e buscar_no_prontuario.")
            return lines.joined(separator: "\n")
        }
        lines.append("Páginas (\(wiki.pages.count)):")
        lines += wiki.pages.map { "- \($0.path) · \($0.title) · \(warningText(for: $0.path, in: wiki))" }
        if let index = wiki.pages.first(where: { $0.path == PatientWikiPagePath.index }) {
            lines.append("\nConteúdo de index.md (links relativos a index.md):\n" + index.markdown)
        }
        return lines.joined(separator: "\n")
    }

    func readWikiPage(_ raw: String) async throws -> String {
        guard let wiki else { throw OpenAIToolFailure(message: "a wiki não está disponível nesta pergunta.") }
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PatientWikiPagePath.isValid(path) else {
            throw OpenAIToolFailure(message: "caminho inválido; use um caminho da lista de listar_paginas_wiki.")
        }
        guard let page = wiki.pages.first(where: { $0.path == path }) else {
            throw OpenAIToolFailure(message: "página inexistente nesta wiki.")
        }
        await log.readWikiPage(path)
        return "Página \(page.path) · \(page.title) · \(warningText(for: page.path, in: wiki))\n"
            + "Wiki: \(wiki.status). Links relativos a esta página.\n\n" + page.markdown
    }

    func listSources() -> String {
        guard !entries.isEmpty else { return "Nenhuma fonte com texto está disponível para esta pergunta." }
        var lines = ["Fontes deste paciente (\(entries.count)), da mais recente para a mais antiga. Leia com ler_fonte e cite pelo rótulo."]
        for (index, entry) in entries.enumerated() {
            lines.append("[F\(labelOffset + index + 1)] \(entry.title) · \(entry.timestamp) · \(entry.status) · \(Self.kind(entry))"
                         + " · \(texts[index].count) caracteres")
        }
        return lines.joined(separator: "\n")
    }

    func readSource(_ raw: String, start: Int?, limit: Int?) async throws -> String {
        let label = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[] \n"))
        guard label.range(of: "^[Ff][0-9]{1,6}$", options: .regularExpression) != nil,
              let number = Int(label.dropFirst()), entries.indices.contains(number - labelOffset - 1) else {
            throw OpenAIToolFailure(message: "fonte inexistente; use um rótulo de listar_fontes, como F\(labelOffset + 1).")
        }
        let entry = entries[number - labelOffset - 1], text = texts[number - labelOffset - 1]
        let total = text.count
        let from = max(start ?? 0, 0)
        guard from < total || (from == 0 && total == 0) else {
            throw OpenAIToolFailure(message: "inicio além do fim da fonte F\(number), que tem \(total) caracteres.")
        }
        let length = min(max(limit ?? Self.defaultReadCharacters, 1), Self.maximumReadCharacters)
        let lower = text.index(text.startIndex, offsetBy: from)
        let upper = text.index(lower, offsetBy: length, limitedBy: text.endIndex) ?? text.endIndex
        let to = from + text.distance(from: lower, to: upper)
        await log.readSource(entry.id)
        return "[F\(number)] \(entry.title) · \(entry.timestamp) · \(entry.status) · caracteres \(from)–\(to) de \(total)\n"
            + String(text[lower..<upper]) + (to < total ? "\n[Continua: ler_fonte com id F\(number) e inicio=\(to).]" : "")
    }

    func search(_ raw: String) async throws -> String {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...200).contains(term.count) else {
            throw OpenAIToolFailure(message: "use um termo de 2 a 200 caracteres.")
        }
        var lines: [String] = []
        var found: [String] = []
        for (index, entry) in entries.enumerated() where lines.count < Self.maximumSnippets {
            let snippets = Self.snippets(of: term, in: texts[index], limit: min(3, Self.maximumSnippets - lines.count))
            guard !snippets.isEmpty else { continue }
            found.append(entry.id)
            lines += snippets.map { "[F\(labelOffset + index + 1)] \(entry.title) · \(entry.timestamp): …\($0)…" }
        }
        var wikiLines: [String] = []
        for page in wiki?.pages ?? [] where wikiLines.count < 10 {
            wikiLines += Self.snippets(of: term, in: page.markdown, limit: min(2, 10 - wikiLines.count))
                .map { "Wiki \(page.path): …\($0)…" }
        }
        await log.found(found)
        guard !lines.isEmpty || !wikiLines.isEmpty else {
            return "Nenhuma ocorrência exata. Tente outro termo, um sinônimo ou parte da palavra; ausência do termo não prova ausência clínica."
        }
        return (["Ocorrências em \(found.count) fontes" + (lines.count >= Self.maximumSnippets ? " (lista cortada; refine o termo):" : ":")]
                + lines + wikiLines).joined(separator: "\n")
    }

    // MARK: - Helpers

    private func warningText(for path: String, in wiki: Wiki) -> String {
        let count = wiki.warnings[path] ?? 0
        return count == 0 ? "sem alertas de fonte" : "\(count) \(count == 1 ? "alerta" : "alertas") de fonte alterada ou ausente"
    }

    private static func kind(_ entry: PatientHistoryEntry) -> String {
        switch PatientHistoryPresentation.kind(of: entry) {
        case "transcripts": "transcrição"
        case "documents": "documento"
        case "complementary": "nota complementar"
        default: "consulta"
        }
    }

    /// Up to `limit` passages around each match, on one line.
    static func snippets(of term: String, in text: String, limit: Int, radius: Int = 160) -> [String] {
        var results: [String] = []
        var searchRange = text.startIndex..<text.endIndex
        while results.count < limit,
              let match = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange) {
            let lower = text.index(match.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
            let upper = text.index(match.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
            results.append(text[lower..<upper].split(whereSeparator: \.isNewline).joined(separator: " "))
            searchRange = upper..<text.endIndex
        }
        return results
    }
}

/// What the tools quoted during one question: durable ids and page paths, never text or search terms.
actor PatientReadToolsLog {
    struct Snapshot: Equatable, Sendable {
        let readSourceIDs: [String]
        let foundSourceIDs: [String]
        let wikiPages: [String]
    }

    private var readSourceIDs: [String] = []
    private var foundSourceIDs: [String] = []
    private var wikiPages: [String] = []

    func readSource(_ id: String) { if !readSourceIDs.contains(id) { readSourceIDs.append(id) } }
    func found(_ ids: [String]) { for id in ids where !foundSourceIDs.contains(id) { foundSourceIDs.append(id) } }
    func readWikiPage(_ path: String) { if !wikiPages.contains(path) { wikiPages.append(path) } }
    var snapshot: Snapshot { Snapshot(readSourceIDs: readSourceIDs, foundSourceIDs: foundSourceIDs, wikiPages: wikiPages) }
}
