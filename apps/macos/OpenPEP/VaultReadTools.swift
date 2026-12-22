// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

/// Read-only tools over the whole vault, for the assistant's questions about the records. Patients
/// are the active ones the assistant already lists (name and birth date, as the question about all
/// patients sends them), labelled [P#] for this run; archived patients and vault ids never appear.
/// Each patient is read from disk only when a tool needs it, once per run, and gets the next free
/// [F#] labels, so a label names one source of one patient. Nothing here writes or uses the network.
struct VaultReadTools: Sendable {
    struct Patient: Sendable {
        let label: String
        let patient: PatientSummary
    }

    /// One patient as read for this run.
    struct Loaded: Sendable {
        let record: PatientAIContext
        let wiki: PatientWikiSnapshot
        let legacyCorrections: String
        /// The wiki text a search may match: the pages with registration paragraphs omitted.
        let searchableWiki: [String]
    }

    static let defaultMaximumOpenedPatients = 20
    static let maximumListedPatients = 300
    static let maximumListedConcepts = 400
    /// A search over every patient shows passages of at most this many of them.
    static let maximumSearchPatients = 15
    static let maximumSearchSnippetsPerPatient = 3
    static let maximumNamedWithoutPassages = 50

    let patients: [Patient]
    let archivedCount: Int
    let maximumOpenedPatients: Int
    let state: VaultReadToolsState

    init(vault: VaultSummary, authorizationURL: URL, maximumOpenedPatients: Int = defaultMaximumOpenedPatients) {
        let active = vault.patients.filter(Self.isEligible).sorted {
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame ? $0.patientID < $1.patientID : order == .orderedAscending
        }
        patients = active.enumerated().map { Patient(label: "P\($0.offset + 1)", patient: $0.element) }
        archivedCount = vault.patients.filter(\.isArchived).count
        self.maximumOpenedPatients = maximumOpenedPatients
        state = VaultReadToolsState(vaultURL: vault.url, authorizationURL: authorizationURL)
    }

    /// The assistant's rule for any patient it names: active, with a readable registration.
    static func isEligible(_ patient: PatientSummary) -> Bool { !patient.isArchived && patient.record != nil }

    func row(patientID: String) -> Patient? { patients.first { $0.patient.patientID == patientID } }

    /// "P3 · Nome", as every output names a patient.
    static func name(_ row: Patient) -> String { "\(row.label) · \(row.patient.displayName)" }

    var tools: [OpenAITextTool] {
        let patient = OpenAITextService.SchemaProperty.string(enumValues: nil)
        return [
            .init(name: "listar_pacientes", description: """
                Lista os pacientes ativos: rótulo P#, nome e data de nascimento. filtro procura no nome, sem \
                diferenciar maiúsculas e acentos; use "" para todos.
                """, parameters: .init(properties: ["filtro": .string(enumValues: nil)], required: ["filtro"]),
                handler: { listPatients($0.string("filtro") ?? "") }),
            .init(name: "listar_conceitos", description: """
                Lista as páginas de conceitos do prontuário (problemas, alergias, medicamentos, procedimentos), \
                calculadas pelo aplicativo a partir das wikis de IA dos pacientes, com o número de pacientes de cada.
                """, parameters: .init(properties: ["tipo": .string(enumValues: ["todos"] + VaultConceptKind.allCases.map(\.rawValue))],
                                       required: ["tipo"]),
                handler: { try await listConcepts($0.string("tipo") ?? "todos") }),
            .init(name: "ler_conceito", description: """
                Lê uma página de conceito pelo caminho de listar_conceitos, como problemas/snomed-38341003.md: \
                os pacientes cujas wikis o mencionam, com a página da wiki de cada um.
                """, parameters: .init(properties: ["caminho": .string(enumValues: nil)], required: ["caminho"]),
                handler: { try await readConcept($0.string("caminho") ?? "") }),
            .init(name: "listar_paginas_wiki", description: """
                Lista as páginas da wiki de IA de um paciente (rótulo P#), com alertas de fontes alteradas, e \
                mostra o índice. Comece por aqui em cada paciente.
                """, parameters: .init(properties: ["paciente": patient], required: ["paciente"]),
                handler: { try await listWikiPages($0.string("paciente") ?? "") }),
            .init(name: "ler_pagina_wiki", description: """
                Lê uma página da wiki de um paciente pelo caminho da lista, como summary.md ou problemas/nome.md. \
                Os rótulos [F#] já correspondem às fontes desta pergunta.
                """, parameters: .init(properties: ["paciente": patient, "caminho": .string(enumValues: nil)],
                                       required: ["paciente", "caminho"]),
                handler: { try await readWikiPage($0.string("paciente") ?? "", $0.string("caminho") ?? "") }),
            .init(name: "listar_fontes", description: """
                Lista as fontes de um paciente, da mais recente para a mais antiga: rótulo [F#], título, data, \
                estado, tipo e tamanho, e as correções do profissional para esse paciente.
                """, parameters: .init(properties: ["paciente": patient], required: ["paciente"]),
                handler: { try await listSources($0.string("paciente") ?? "") }),
            .init(name: "ler_fonte", description: """
                Lê o texto de uma fonte pelo rótulo, como F3, em trechos de caracteres. inicio começa em 0; limite \
                até \(PatientReadTools.maximumReadCharacters), padrão \(PatientReadTools.defaultReadCharacters). \
                Use null para o padrão. O rótulo precisa ter aparecido numa leitura desta pergunta.
                """, parameters: .init(properties: ["id": .string(enumValues: nil), "inicio": .nullableInteger,
                                                    "limite": .nullableInteger], required: ["id", "inicio", "limite"]),
                handler: { try await readSource($0.string("id") ?? "", start: $0.integer("inicio"), limit: $0.integer("limite")) }),
            .init(name: "buscar_no_prontuario", description: """
                Procura um termo exato, sem diferenciar maiúsculas e acentos, nas fontes e na wiki de um paciente \
                (rótulo P#) ou, com paciente "", de todos os pacientes ativos. Devolve trechos com o rótulo [F#] \
                de cada fonte. Use termos curtos.
                """, parameters: .init(properties: ["termo": .string(enumValues: nil), "paciente": patient],
                                       required: ["termo", "paciente"]),
                handler: { try await search($0.string("termo") ?? "", patient: $0.string("paciente") ?? "") }),
        ]
    }

    // MARK: - Patients

    func listPatients(_ raw: String) -> String {
        let filter = PatientSearch.normalize(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        // Names only: the app's patient search also matches documents, which never go to the model.
        let rows = filter.isEmpty ? patients : patients.filter { row in
            [row.patient.displayName, row.patient.record?.fullName, row.patient.record?.preferredName]
                .compactMap { $0 }.contains { PatientSearch.normalize($0).contains(filter) }
        }
        var lines = ["Pacientes ativos: \(patients.count)."
            + (archivedCount > 0 ? " Pacientes arquivados não são consultados." : "")
            + (filter.isEmpty ? "" : " Com o filtro no nome: \(rows.count).")
            + " Use o rótulo P# nas outras ferramentas."]
        lines += rows.prefix(Self.maximumListedPatients).map {
            "\(Self.name($0)) · nascimento \($0.patient.record?.birthDate ?? "não informado")"
        }
        if rows.count > Self.maximumListedPatients { lines.append("(Lista cortada; use um filtro.)") }
        return lines.joined(separator: "\n")
    }

    private func row(_ raw: String) throws -> Patient {
        let label = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[] \n")).uppercased()
        guard let row = patients.first(where: { $0.label == label }) else {
            throw OpenAIToolFailure(message: "paciente inexistente; use um rótulo de listar_pacientes, como P1.")
        }
        return row
    }

    /// The patient's tools; the first time, a header with this patient's corrections, which prevail.
    /// `always` adds the corrections even when the patient was already read.
    private func open(_ raw: String, alwaysWithCorrections always: Bool = false) async throws
        -> (tools: PatientReadTools, header: String) {
        let row = try row(raw)
        guard let opened = try await state.open(row.patient, cap: maximumOpenedPatients) else {
            throw OpenAIToolFailure(message: "limite de \(maximumOpenedPatients) pacientes lidos nesta pergunta; "
                + "responda com os pacientes já lidos e diga o que ficou de fora.")
        }
        let header = "Paciente \(Self.name(row))."
        return (opened.tools, opened.isNew || always ? header + "\n" + Self.corrections(opened.corrections) : header)
    }

    private static func corrections(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Sem correções do profissional para este paciente."
            : "Correções do profissional para este paciente (prevalecem sobre as fontes e a wiki; não são fontes [F#]):\n" + text
    }

    func listWikiPages(_ patient: String) async throws -> String {
        let (tools, header) = try await open(patient)
        return header + "\n" + tools.listWikiPages()
    }

    func readWikiPage(_ patient: String, _ path: String) async throws -> String {
        let (tools, header) = try await open(patient)
        return header + "\n" + (try await tools.readWikiPage(path))
    }

    func listSources(_ patient: String) async throws -> String {
        let (tools, header) = try await open(patient, alwaysWithCorrections: true)
        return header + "\n" + tools.listSources()
    }

    func readSource(_ raw: String, start: Int?, limit: Int?) async throws -> String {
        let label = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[] \n"))
        guard label.range(of: "^[Ff][0-9]{1,6}$", options: .regularExpression) != nil, let number = Int(label.dropFirst()),
              let owner = await state.owner(ofSource: number), let row = row(patientID: owner.patientID) else {
            throw OpenAIToolFailure(message: "fonte inexistente; use um rótulo mostrado por listar_fontes, uma página da wiki ou a busca.")
        }
        return "Paciente \(Self.name(row)).\n" + (try await owner.tools.readSource(label, start: start, limit: limit))
    }

    // MARK: - Search

    func search(_ raw: String, patient: String) async throws -> String {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...200).contains(term.count) else { throw OpenAIToolFailure(message: "use um termo de 2 a 200 caracteres.") }
        if !patient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let (tools, header) = try await open(patient)
            return header + "\n" + (try await tools.search(term))
        }
        // Every active patient is read to find the term; passages come only from the patients shown,
        // which count as read for the limit. The others are named without any text.
        var matched: [(row: Patient, sources: Int, wiki: Bool)] = []
        for row in patients {
            try Task.checkCancellation()
            let loaded = try await state.loaded(row.patient)
            let sources = loaded.record.entries.indices.filter {
                UnifiedPrescription.clinicalText(loaded.record.entries[$0].text)
                    .range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }.count
            let wiki = loaded.searchableWiki.contains { $0.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            if sources > 0 || wiki { matched.append((row, sources, wiki)) }
        }
        guard !matched.isEmpty else {
            return "Nenhuma ocorrência exata entre os \(patients.count) pacientes ativos. Tente outro termo, um sinônimo "
                + "ou parte da palavra; ausência do termo não prova ausência clínica."
        }
        var lines: [String] = []
        var unshown: [Patient] = []
        var shown = 0
        for match in matched {
            guard shown < Self.maximumSearchPatients,
                  let opened = try await state.open(match.row.patient, cap: maximumOpenedPatients) else {
                unshown.append(match.row)
                continue
            }
            shown += 1
            let tools = opened.tools
            lines.append("\n\(Self.name(match.row)): termo em \(match.sources) \(match.sources == 1 ? "fonte" : "fontes")"
                + (match.wiki ? " e na wiki" : "") + "."
                + (opened.isNew && !opened.corrections.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? " Há correções do profissional: leia listar_fontes antes de responder sobre este paciente." : ""))
            var found: [String] = []
            for (index, entry) in tools.entries.enumerated() where found.count < Self.maximumSearchSnippetsPerPatient {
                guard let snippet = PatientReadTools.snippets(of: term, in: tools.texts[index], limit: 1).first else { continue }
                found.append(entry.id)
                lines.append("[F\(tools.labelOffset + index + 1)] \(entry.title) · \(entry.timestamp): …\(snippet)…")
            }
            await tools.log.found(found)
            if let page = tools.wiki?.pages.first(where: { $0.markdown.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil }),
               let snippet = PatientReadTools.snippets(of: term, in: page.markdown, limit: 1).first {
                lines.append("Wiki \(page.path): …\(snippet)…")
            }
        }
        var header = "Termo em \(matched.count) de \(patients.count) pacientes ativos; trechos de \(shown)."
        if !unshown.isEmpty {
            header += " Sem trechos, por limite de pacientes lidos nesta pergunta ou por busca: "
                + unshown.prefix(Self.maximumNamedWithoutPassages).map(Self.name).joined(separator: "; ")
                + (unshown.count > Self.maximumNamedWithoutPassages ? "; e outros \(unshown.count - Self.maximumNamedWithoutPassages)" : "")
                + ". Refine o termo ou busque num paciente."
        }
        return header + "\n" + lines.joined(separator: "\n")
    }

    // MARK: - Concepts

    /// Only active patients count; a concept whose patients are all archived is not listed.
    private func eligibleBacklinks(_ page: VaultConceptPage) -> [(link: VaultConceptBacklink, row: Patient)] {
        page.header.backlinks.compactMap { link in row(patientID: link.patientID).map { (link, $0) } }
    }

    func listConcepts(_ kind: String) async throws -> String {
        guard let catalog = try await state.concepts() else {
            return "O prontuário ainda não tem páginas de conceitos. Use listar_pacientes e buscar_no_prontuario."
        }
        let entries = catalog.entries.filter { kind == "todos" || $0.kind.rawValue == kind }.compactMap { entry -> String? in
            guard let page = catalog.pages[entry.path] else { return nil }
            let count = eligibleBacklinks(page).count
            guard count > 0 else { return nil }
            return "- \(entry.path) · \(VaultConceptBuilder.clean(entry.title)) · \(entry.kind.title) · "
                + "\(count) \(count == 1 ? "paciente" : "pacientes")"
        }
        var lines = ["Conceitos (\(entries.count)), calculados pelo aplicativo a partir das wikis de IA dos pacientes ativos. "
            + "A wiki é síntese de IA: confirme nas fontes de cada paciente."]
        lines += entries.prefix(Self.maximumListedConcepts)
        if entries.count > Self.maximumListedConcepts { lines.append("(Lista cortada; filtre pelo tipo.)") }
        return lines.joined(separator: "\n")
    }

    /// Rendered from the page's computed backlinks with the app's own names; the page's stored AI
    /// synthesis is not offered, since it was written from wiki pages without the registration rule.
    func readConcept(_ raw: String) async throws -> String {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let catalog = try await state.concepts(), let page = catalog.pages[path] else {
            throw OpenAIToolFailure(message: "conceito inexistente; use um caminho de listar_conceitos.")
        }
        let links = eligibleBacklinks(page)
        guard !links.isEmpty else { throw OpenAIToolFailure(message: "conceito inexistente; use um caminho de listar_conceitos.") }
        await state.readConcept(path)
        var lines = ["Conceito \(path) · \(VaultConceptBuilder.clean(page.header.title)) · \(page.header.kind.title)"]
        if let coding = page.header.coding {
            lines.append("SNOMED CT \(coding.code) · \(VaultConceptBuilder.clean(coding.display))")
        }
        lines.append("Pacientes ativos cujas wikis de IA mencionam o conceito (\(links.count)), lista calculada pelo aplicativo. "
            + "Confirme nas fontes de cada um antes de afirmar:")
        lines += links.sorted { $0.row.label.localizedStandardCompare($1.row.label) == .orderedAscending }.map { link, row in
            "- \(Self.name(row)) · página da wiki: \(link.page) · rótulos: "
                + link.labels.map(VaultConceptBuilder.clean).joined(separator: "; ")
                + " · última data: \(link.latestDate.map(VaultConceptBuilder.displayDate) ?? "não informada")"
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - After the answer

    /// Every patient and concept page quoted must still be the same on disk.
    func revalidate() async throws { try await state.revalidate() }
}

/// What the tools quoted during one run: durable ids and paths, never text or search terms.
struct VaultReadToolsLog: Equatable, Sendable {
    struct PatientReads: Equatable, Sendable {
        let patientID: String
        let readSourceIDs: [String]
        let foundSourceIDs: [String]
        let wikiPages: [String]
    }

    /// Patients whose content went to the model, in the order they were first read.
    let patients: [PatientReads]
    let conceptPages: [String]

    var readSourceCount: Int { patients.reduce(0) { $0 + $1.readSourceIDs.count } }
    var wikiPageCount: Int { patients.reduce(0) { $0 + $1.wikiPages.count } }
}

/// The per-run cache behind the vault tools: patients read once, labels handed out in order.
actor VaultReadToolsState {
    struct Opened: Sendable {
        let tools: PatientReadTools
        let isNew: Bool
        let corrections: String
    }

    private let vaultURL: URL
    private let authorizationURL: URL
    private var loaded: [String: VaultReadTools.Loaded] = [:]
    private var opened: [String: PatientReadTools] = [:]
    private var openedOrder: [String] = []
    private var nextLabel = 0
    private var catalog: VaultConceptCatalog??
    private var conceptPages: [String] = []

    init(vaultURL: URL, authorizationURL: URL) {
        self.vaultURL = vaultURL
        self.authorizationURL = authorizationURL
    }

    /// The patient's eligible sources, corrections and wiki, as a single question reads them.
    func loaded(_ patient: PatientSummary) throws -> VaultReadTools.Loaded {
        if let cached = loaded[patient.patientID] { return cached }
        let value = try Self.load(patient, authorizationURL: authorizationURL)
        loaded[patient.patientID] = value
        return value
    }

    /// nil when `cap` patients were already read and this one is not among them.
    func open(_ patient: PatientSummary, cap: Int) throws -> Opened? {
        let id = patient.patientID
        if let tools = opened[id] {
            return Opened(tools: tools, isNew: false, corrections: loaded[id]?.record.corrections ?? "")
        }
        guard openedOrder.count < cap else { return nil }
        let value = try loaded(patient)
        let granted = authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { authorizationURL.stopAccessingSecurityScopedResource() } }
        let tools = PatientReadTools.make(patient: value.record.patient, entries: value.record.entries, wiki: value.wiki,
                                          labelOffset: nextLabel)
        nextLabel += value.record.entries.count
        opened[id] = tools
        openedOrder.append(id)
        return Opened(tools: tools, isNew: true, corrections: value.record.corrections)
    }

    func owner(ofSource number: Int) -> (patientID: String, tools: PatientReadTools)? {
        for id in openedOrder {
            guard let tools = opened[id] else { continue }
            if number > tools.labelOffset && number <= tools.labelOffset + tools.entries.count { return (id, tools) }
        }
        return nil
    }

    /// The source behind a label, when its patient was read in this run.
    func source(_ number: Int) -> (patientID: String, entry: PatientHistoryEntry)? {
        owner(ofSource: number).map { ($0.patientID, $0.tools.entries[number - $0.tools.labelOffset - 1]) }
    }

    func concepts() throws -> VaultConceptCatalog? {
        if let catalog { return catalog }
        let granted = authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { authorizationURL.stopAccessingSecurityScopedResource() } }
        let value: VaultConceptCatalog?
        do { value = try VaultConceptStore().load(vaultURL: vaultURL) } catch {
            throw OpenAIToolFailure(message: "as páginas de conceitos não puderam ser lidas.")
        }
        catalog = .some(value)
        return value
    }

    func readConcept(_ path: String) { if !conceptPages.contains(path) { conceptPages.append(path) } }

    func log() async -> VaultReadToolsLog {
        var reads: [VaultReadToolsLog.PatientReads] = []
        for id in openedOrder {
            guard let tools = opened[id] else { continue }
            let snapshot = await tools.log.snapshot
            reads.append(.init(patientID: id, readSourceIDs: snapshot.readSourceIDs, foundSourceIDs: snapshot.foundSourceIDs,
                               wikiPages: snapshot.wikiPages))
        }
        return VaultReadToolsLog(patients: reads, conceptPages: conceptPages)
    }

    func revalidate() throws {
        guard !openedOrder.isEmpty || !conceptPages.isEmpty else { return }
        let granted = authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { authorizationURL.stopAccessingSecurityScopedResource() } }
        let vault = try VaultReader().open(vaultURL)
        for id in openedOrder {
            guard let before = loaded[id],
                  let patient = vault.patients.first(where: { $0.patientID == id }), VaultReadTools.isEligible(patient) else {
                throw PatientAIIssue.changed
            }
            let now = try Self.load(patient, authorizationURL: authorizationURL)
            guard now.record.fingerprint == before.record.fingerprint, now.record.patient.record == before.record.patient.record,
                  now.legacyCorrections == before.legacyCorrections, now.wiki == before.wiki else { throw PatientAIIssue.changed }
        }
        if !conceptPages.isEmpty {
            let current = try VaultConceptStore().load(vaultURL: vaultURL)
            for path in conceptPages where current?.pages[path] != catalog??.pages[path] { throw PatientAIIssue.changed }
        }
    }

    private static func load(_ patient: PatientSummary, authorizationURL: URL) throws -> VaultReadTools.Loaded {
        let granted = authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { authorizationURL.stopAccessingSecurityScopedResource() } }
        let history = try PatientHistoryReader().load(patient: patient)
        let wiki = try PatientWikiStore().load(for: patient)
        guard wiki.correctionsIssue == nil else { throw PatientAIIssue.changed }
        let corrections = wiki.corrections?.markdown ?? ""
        let record = try PatientAIContext.make(patient: patient, entries: history.entries, corrections: corrections,
                                               enforcesLimit: false)
        var pages: [PatientWikiPage] = []
        if wiki.summaryIssue == nil, let summary = wiki.summary {
            pages = wiki.pagesIssue == nil ? (wiki.pages ?? [summary.page]) : [summary.page]
        }
        return VaultReadTools.Loaded(record: record, wiki: wiki, legacyCorrections: corrections,
            searchableWiki: pages.map { PatientReadTools.renumbered($0, entries: record.entries).markdown })
    }
}
