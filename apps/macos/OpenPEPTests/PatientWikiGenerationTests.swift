// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

struct PatientWikiGenerationTests {
    @Test("registration projection participates in provenance without sending contact data")
    func registrationProjection() throws {
        let first = try PatientWikiContext.make(patient: patient(name: "Pessoa Sintética"), entries: [], corrections: "")
        #expect(first.entries.count == 1)
        #expect(first.entries[0].source == "patient.yaml")
        #expect(first.entries[0].id == first.patient.patientID)
        #expect(first.input.contains("Pessoa Sintética"))
        #expect(first.input.contains("1990-01-01"))
        #expect(!first.input.contains("omit-contact-synthetic"))
        #expect(!first.input.contains("omit-id-synthetic"))
        #expect(!first.input.contains("omit-extension-synthetic"))
        let changed = try PatientWikiContext.make(patient: patient(name: "Nome Corrigido Sintético"), entries: [], corrections: "")
        #expect(first.fingerprint != changed.fingerprint)
        let otherPatient = patient(name: "Outro", recordID: "pt_0198f700-0000-7000-8000-000000000099")
        #expect(throws: PatientAIIssue.self) {
            try PatientWikiContext.make(patient: otherPatient, entries: [], corrections: "")
        }
    }

    @Test("coverage separates provisional and unreadable sources and never uses import date as last visit")
    func coverageAndVisit() throws {
        let visit = entry("enc_0198f700-0000-7000-8000-000000000001", "content/notes/final/visit.md", "2026-01-01T12:00:00Z")
        let draft = entry("enc_0198f700-0000-7000-8000-000000000002", "content/notes/drafts/draft.md", "2026-02-01T12:00:00Z")
        let unreadable = entry("asset_0198f700-0000-7000-8000-000000000003", "raw/image.pdf", "2026-03-01T12:00:00Z", issue: "Sem texto")
        let context = try PatientWikiContext.make(patient: patient(name: "Sintético"),
            entries: [visit, draft, unreadable], corrections: "")
        #expect(context.exclusions.drafts == 1)
        #expect(context.exclusions.unavailable == 1)
        #expect(context.input.contains("Último atendimento finalizado elegível: 2026-01-01T12:00:00Z [F1]"))
        #expect(!context.input.contains("2026-03-01"))
    }

    @Test("multi-page generation keeps the overview in summary.md and resolves citations to file hashes")
    func generation() throws {
        let result = try PatientWikiGeneration.decode(try validJSON(), sourceCount: 2)
        #expect(result.overviewText == "Contexto sintético documentado.")
        #expect(result.pages.map(\.path) == ["index.md", "summary.md", "medicamentos/uso-relatado.md"])
        let context = try PatientWikiContext.make(patient: patient(name: "Sintético"), entries: [
            entry("enc_0198f700-0000-7000-8000-000000000001", "content/notes/final/visit.md", "2026-01-01T12:00:00Z")
        ], corrections: "")
        let sent = context.entries.enumerated().map { index, entry in
            PatientWikiCitation(label: "F\(index + 1)", id: entry.id, path: entry.source,
                                sha256: String(repeating: "\(index + 1)", count: 64))
        }
        let publication = result.publication(context: context, sent: sent, proposals: [], omittedFactCount: 0,
                                             model: "synthetic-model", generatedAt: "2026-09-05T12:00:00Z")
        #expect(publication.summary.markdown == """
            # Resumo breve

            Contexto sintético documentado. [F1]

            # Resumo

            ## Medicamentos

            Uso relatado na fonte. [F2] Ver [Uso relatado](medicamentos/uso-relatado.md).
            """)
        #expect(publication.summary.citations == sent)
        #expect(publication.summary.overview == "Contexto sintético documentado.")
        #expect(publication.summary.promptVersion == AIPromptCatalog.patientWiki.id)
        #expect(publication.pages.map(\.path) == ["index.md", "medicamentos/uso-relatado.md"])
        let page = publication.pages[1]
        #expect(page.markdown == "# Uso relatado\n\nTexto sintético [F2] e outro.\n\n[Índice](../index.md)")
        #expect(page.citations == [sent[1]])
        #expect(publication.log.pages == ["summary.md", "index.md", "medicamentos/uso-relatado.md"])
        #expect(publication.log.sent == sent)
        #expect(publication.log.findings == [.init(rule: .invalidCitation, page: "medicamentos/uso-relatado.md", detail: "F99")])
    }

    @Test("overview accepts 20 words with whitespace and accents, then rejects the 21st")
    func overviewWordLimit() throws {
        let words = [
            "João", "mantém", "quadro", "clínico", "estável", "sem", "dor", "e", "com", "seguimento",
            "ativo", "hoje", "pela", "equipe", "médica", "do", "Solo", "em", "avaliação", "regular"
        ]
        let twenty = words.enumerated().map { index, word in
            index.isMultiple(of: 3) ? word + "\u{00A0}" : word
        }.joined(separator: "  ")
        let accepted = try PatientWikiGeneration.decode(
            try validJSON(overview: twenty), sourceCount: 2)
        #expect(accepted.overviewText == twenty)
        #expect(!accepted.overviewText.contains("[F1]"))

        let twentyOne = twenty + " agora"
        #expect(throws: PatientWikiGenerationIssue.overviewTooLong(wordCount: 21, maximum: 20)) {
            try PatientWikiGeneration.decode(
                try validJSON(overview: twentyOne), sourceCount: 2)
        }
    }

    @Test("structural problems reject the response; a bad page citation does not")
    func invalidGenerations() throws {
        func pages(_ change: (inout [[String: Any]]) -> Void) -> [[String: Any]] {
            var value = validPages
            change(&value)
            return value
        }
        let invalid: [(PatientWikiGenerationDiagnostic.Code, String)] = [
            (.unknownSource, try validJSON(overviewSources: ["F3"])),
            (.duplicateSource, try validJSON(overviewSources: ["F1", "F1"])),
            (.emptySources, try validJSON(overviewSources: [])),
            (.paragraphTooLong, try validJSON(overview: String(repeating: "x", count: 501))),
            (.paragraphMarkup, try validJSON(overview: "Resumo [F1]")),
            (.missingRequiredPage, try validJSON(pages: pages { $0.remove(at: 0); $0.append(page("problemas/x.md")) })),
            (.missingRequiredPage, try validJSON(pages: pages { $0.remove(at: 1); $0.append(page("problemas/x.md")) })),
            (.invalidPagePath, try validJSON(pages: pages { $0.append(page("../fora.md")) })),
            (.invalidPagePath, try validJSON(pages: pages { $0.append(page("Problemas/x.md")) })),
            (.invalidPagePath, try validJSON(pages: pages { $0.append(page("problemas/ação.md")) })),
            (.invalidPagePath, try validJSON(pages: pages { $0.append(page("log.md")) })),
            (.duplicatePage, try validJSON(pages: pages { $0.append(page("summary.md")) })),
            (.invalidPageTitle, try validJSON(pages: pages { $0[2]["title"] = " " })),
            (.emptyPage, try validJSON(pages: pages { $0[2]["markdown"] = "\n " })),
            (.pageTooLong, try validJSON(pages: pages { $0[2]["markdown"] = String(repeating: "x", count: 20_001) })),
            (.pageControlCharacters, try validJSON(pages: pages { $0[2]["markdown"] = "# X\u{0007}" })),
            (.invalidPageCount, try validJSON(pages: Array(validPages.prefix(1)))),
            (.invalidPageCount, try validJSON(pages: validPages + (1...38).map { page("problemas/p\($0).md") })),
            (.malformedJSON, "não é JSON"),
        ]
        for (expected, text) in invalid {
            var diagnostic: PatientWikiGenerationDiagnostic?
            #expect(throws: OpenAITextIssue.invalidResponse) {
                try PatientWikiGeneration.decode(text, sourceCount: 2, diagnostic: { diagnostic = $0 })
            }
            #expect(diagnostic?.code == expected, "\(expected)")
        }
        // 40 pages, CRLF and a label outside the sources are accepted; the label is a lint finding.
        let accepted = try PatientWikiGeneration.decode(try validJSON(pages: pages {
            $0[2]["markdown"] = "# X\r\nTexto [F7]."
            $0 += (1...37).map { page("problemas/p\($0).md") }
        }), sourceCount: 2)
        #expect(accepted.pages.count == 40)
        #expect(accepted.pages[2].markdown == "# X\nTexto [F7].")
    }

    private let validPages: [[String: Any]] = [
        ["path": "index.md", "title": "Índice", "sources": [] as [String],
         "markdown": "# Índice\n\n- [Resumo](summary.md)\n- [Uso relatado](medicamentos/uso-relatado.md)"],
        ["path": "summary.md", "title": "Resumo", "sources": ["F2"],
         "markdown": "# Resumo\n\n## Medicamentos\n\nUso relatado na fonte. [F2] Ver [Uso relatado](medicamentos/uso-relatado.md)."],
        ["path": "medicamentos/uso-relatado.md", "title": "Uso relatado", "sources": ["F2", "F99"],
         "markdown": "# Uso relatado\n\nTexto sintético [F2] e outro [F99].\n\n[Índice](../index.md)"],
    ]

    private func page(_ path: String) -> [String: Any] {
        ["path": path, "title": "Página", "markdown": "# Página\n\nTexto [F1].", "sources": ["F1"]]
    }

    private func validJSON(overview: String = "Contexto sintético documentado.", overviewSources: [String] = ["F1"],
                           pages: [[String: Any]]? = nil) throws -> String {
        let object: [String: Any] = [
            "facts": [] as [Any],
            "overview": ["text": overview, "sources": overviewSources],
            "pages": pages ?? validPages,
        ]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func patient(name: String, recordID: String? = nil) -> PatientSummary {
        let id = "pt_0198f700-0000-7000-8000-000000000091"
        let record = PatientRecord(schema: "openpep/patient@1", patientID: recordID ?? id, status: .active,
            fullName: name, preferredName: nil, birthDate: "1990-01-01",
            contacts: [PatientContact(type: .email, value: "omit-contact-synthetic", authorizedForCare: true)],
            identifiers: [PatientIdentifier(type: .other, value: "omit-id-synthetic")], alerts: [],
            createdAt: "2026-09-01T12:00:00Z", updatedAt: "2026-09-01T12:00:00Z", archivedAt: nil,
            extensions: ["x_openpep_registration": .mapping(["notes": .string("omit-extension-synthetic")])])
        return PatientSummary(patientID: id, url: URL(fileURLWithPath: "/synthetic/wiki"), record: record,
                              rawAssets: [], encounters: [])
    }

    private func entry(_ id: String, _ path: String, _ date: String, issue: String? = nil) -> PatientHistoryEntry {
        PatientHistoryEntry(id: id, title: "Fonte sintética", timestamp: date, status: "Sintético",
                            text: "Conteúdo sintético", source: path, assetID: nil, issue: issue)
    }
}
