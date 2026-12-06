// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import OpenPEP

@Suite(.serialized)
struct PatientWikiPagesViewTests {
    private let pages = [
        PatientWikiPage(path: "summary.md", title: "Resumo", markdown: "# Resumo breve\n\nVisão sintética [F1]", citations: []),
        PatientWikiPage(path: "index.md", title: "Índice", markdown: """
            # Índice

            - [Resumo](summary.md): narrativa atual.
            - [Cefaleia](problemas/cefaleia.md): episódios.
            """, citations: []),
        PatientWikiPage(path: "problemas/cefaleia.md", title: "Cefaleia", markdown: """
            # Cefaleia

            ## Evolução

            Em 01/09/2026, episódios sintéticos no fim da tarde [F1] [F9].
            Ver [Losartana](../medicamentos/losartana.md), [Site](https://example.com) e [Índice](../index.md).
            """, citations: []),
    ]

    @Test("navigation opens pages, ignores reopening the current one and goes back in order")
    func navigation() {
        var navigation = PatientWikiPageNavigation()
        #expect(navigation.current == "summary.md" && navigation.history.isEmpty)
        navigation.open("problemas/cefaleia.md")
        navigation.open("problemas/cefaleia.md")
        navigation.open("index.md")
        #expect(navigation.current == "index.md" && navigation.history == ["summary.md", "problemas/cefaleia.md"])
        navigation.back()
        #expect(navigation.current == "problemas/cefaleia.md")
        navigation.back()
        navigation.back()
        #expect(navigation.current == "summary.md" && navigation.history.isEmpty)
        #expect(navigation.forwardHistory == ["index.md", "problemas/cefaleia.md"])
        navigation.forward()
        #expect(navigation.current == "problemas/cefaleia.md" && navigation.forwardHistory == ["index.md"])
        navigation.open("medicamentos/losartana.md")
        #expect(navigation.forwardHistory.isEmpty && navigation.history == ["summary.md", "problemas/cefaleia.md"])
        navigation.forward()
        #expect(navigation.current == "medicamentos/losartana.md")
        #expect(PatientWikiPageNavigation(home: "index.md").current == "index.md")
    }

    @MainActor
    @Test("a reader opened on a page goes back to the overview; shared conditions show there and on their page")
    func startPageAndConcepts() {
        var navigation = PatientWikiPageNavigation(start: "problemas/cefaleia.md")
        #expect(navigation.current == "problemas/cefaleia.md" && navigation.history == ["summary.md"])
        navigation.back()
        #expect(navigation.current == "summary.md")
        #expect(PatientWikiPageNavigation(start: "summary.md").history.isEmpty)
        let concepts = [
            VaultConceptLink(path: "problemas/snomed-25064002.md", title: "Cefaleia", kind: .problems,
                             page: "problemas/cefaleia.md", patients: 3),
            VaultConceptLink(path: "medicamentos/losartana.md", title: "Losartana", kind: .medications, page: "summary.md",
                             patients: 2),
            VaultConceptLink(path: "alergias/dipirona.md", title: "Dipirona", kind: .allergies, page: "summary.md"),
        ]
        let shared = Array(concepts.prefix(2))
        #expect(PatientWikiPagesView.conceptLinks(concepts, on: "summary.md") == shared)
        #expect(PatientWikiPagesView.conceptLinks(concepts, on: "index.md") == shared)
        #expect(PatientWikiPagesView.conceptLinks(concepts, on: "problemas/cefaleia.md") == [concepts[0]])
        #expect(PatientWikiPagesView.conceptLinks(concepts, on: "medicamentos/outra.md").isEmpty)
        #expect(PatientWikiPagesView.otherPatientsLabel(concepts[0]) == "Outros pacientes com cefaleia (2)")
        #expect(PatientWikiPagesView.otherPatientsLabel(concepts[1]) == "Outros pacientes que usam losartana (1)")
        #expect(PatientWikiPagesView.otherPatientsLabel(VaultConceptLink(path: "alergias/dipirona.md", title: "Dipirona",
            kind: .allergies, page: "summary.md", patients: 4)) == "Outros pacientes com alergia a dipirona (3)")
        #expect(PatientWikiPagesView.otherPatientsLabel(VaultConceptLink(path: "problemas/has.md", title: "HAS",
            kind: .problems, page: "summary.md", patients: 2)) == "Outros pacientes com HAS (1)")
        #expect(PatientWikiPagesView.subjects(of: pages).map(\.title) == ["Visão geral", "Cefaleia"])
    }

    @MainActor
    @Test("a reader given a page of this summary opens on it, and on the overview otherwise")
    func readerStartsOnPage() async throws {
        for (start, text) in [("problemas/cefaleia.md", "episódios sintéticos"), ("problemas/ausente.md", "Visão sintética")] {
            let view = PatientWikiPagesView(pages: pages, sourceEntries: [:], findings: nil, onOpenSource: { _ in },
                                            initialPage: start)
            let hosting = NSHostingView(rootView: view.frame(width: 640, height: 480).environment(\.colorScheme, .light))
            hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = hosting
            defer { window.contentView = nil; window.orderOut(nil) }
            _ = try await textView(containing: text, in: hosting)
        }
    }

    @Test("markers are hidden, pages link in bold and the date opens its verified source")
    func inlineLinks() {
        let text = PatientWikiPagesView.blocks(pages[2].markdown).compactMap { block -> String? in
            if case let .paragraph(text) = block { return text } else { return nil }
        }.joined()
        let attributed = PatientWikiPageText.attributed(text, page: "problemas/cefaleia.md",
            pages: pages.map(\.path), sourceDates: ["F1": "01/09/2026"])
        let links = attributed.runs.compactMap { run in run.link.map { (String(attributed[run.range].characters), $0.absoluteString) } }
        #expect(links.map(\.0) == ["01/09/2026", "Índice"])
        #expect(links.map(\.1) == ["openpep-source://F1", "openpep-page://1"])
        let bold = attributed.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
            .map { String(attributed[$0.range].characters) }
        #expect(bold == ["Índice"])
        let plain = String(attributed.characters)
        #expect(plain.hasPrefix("Em 01/09/2026, episódios sintéticos no fim da tarde. Ver Losartana"))
        #expect(!plain.contains("[F") && plain.contains("Site") && !plain.contains("https"))
    }

    @Test("a date opens the cited source of its day, else the next one cited in its sentence")
    func dateSources() {
        let days = ["F1": "07/09/2026", "F2": "29/11/2026", "F3": "06/11/2026"]
        // One date, one citation of another day in the same sentence.
        #expect(PatientWikiPageText.dateSources("Em 01/08/2026, começou a dor [F2].", sourceDates: days)
            == ["01/08/2026": "F2"])
        // One date, several citations: the source of the same day wins, wherever it is cited.
        #expect(PatientWikiPageText.dateSources("Em 06/11/2026, trouxe exames [F2] [F3].", sourceDates: days)
            == ["06/11/2026": "F3"])
        // Two dates before one citation: each finds its own day, or the citation that follows.
        #expect(PatientWikiPageText.dateSources("Entre 07/09/2026 e 10/10/2026 houve melhora [F1].", sourceDates: days)
            == ["07/09/2026": "F1", "10/10/2026": "F1"])
        // A date without a citation in its sentence stays plain; the next sentence's source is not borrowed.
        #expect(PatientWikiPageText.dateSources("Em 02/02/2026 houve febre. Depois melhorou [F2].", sourceDates: days)
            .isEmpty)
        // A label that is not a verified source is never opened.
        #expect(PatientWikiPageText.dateSources("Em 29/11/2026, retorno [F9].", sourceDates: days).isEmpty)
        let plain = String(PatientWikiPageText.attributed("[F1] Dora é florista [F1] e [F2], trabalha em pé [F4]. Fim [F2] [F3]",
            page: "summary.md", pages: [], sourceDates: days).characters)
        #expect(plain == "Dora é florista e, trabalha em pé. Fim")
    }

    @Test("a date in bold stays bold and opens its source, without the Markdown asterisks")
    func boldDate() {
        let attributed = PatientWikiPageText.attributed("- **07/09/2026:** dor ao subir escadas [F1]. Ver *[Índice](../index.md)*.",
            page: "problemas/joelho.md", pages: ["index.md"], sourceDates: ["F1": "07/09/2026"])
        let plain = String(attributed.characters)
        #expect(!plain.contains("*") && plain.contains("07/09/2026: dor ao subir escadas. Ver Índice."))
        let date = attributed.runs.first { $0.link?.absoluteString == "openpep-source://F1" }
        #expect(date.map { String(attributed[$0.range].characters) } == "07/09/2026")
        #expect(date?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        let page = attributed.runs.first { $0.link?.absoluteString == "openpep-page://0" }
        #expect(page?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        #expect(page?.inlinePresentationIntent?.contains(.emphasized) == true)
    }

    @Test("the overview headings read as the case in one line and the full summary")
    func headings() {
        #expect(PatientWikiPagesView.headingTitle("Resumo breve", level: 1, page: "summary.md") == "O caso em uma linha")
        #expect(PatientWikiPagesView.headingTitle("Resumo", level: 1, page: "summary.md") == "Resumo completo")
        #expect(PatientWikiPagesView.headingTitle("Resumo", level: 2, page: "summary.md") == "Resumo")
        #expect(PatientWikiPagesView.headingTitle("Resumo breve", level: 1, page: "index.md") == "Resumo breve")
    }

    @Test("the page subset parses headings, items and paragraphs")
    func blocks() {
        #expect(PatientWikiPagesView.blocks(pages[2].markdown) == [
            .heading(1, "Cefaleia"), .heading(2, "Evolução"),
            .paragraph("Em 01/09/2026, episódios sintéticos no fim da tarde [F1] [F9]. Ver [Losartana](../medicamentos/losartana.md), [Site](https://example.com) e [Índice](../index.md)."),
        ])
        #expect(PatientWikiPagesView.blocks(pages[1].markdown).count == 3)
    }

    @MainActor
    @Test("the reader follows a page link, opens a cited source and shows the checks")
    func readerFollowsLinks() async throws {
        let entry = PatientHistoryEntry(id: "enc_0198f5c3-0000-7000-8000-000000000001", title: "Consulta",
            timestamp: "2026-09-01T12:00:00Z", status: "Finalizada", text: "Fonte sintética", source: "content/notes/final/x.md",
            assetID: nil, issue: nil)
        let opened = OpenedSources()
        let view = PatientWikiPagesView(pages: pages, sourceEntries: ["F1": entry],
            findings: [.init(rule: .brokenLink, page: "problemas/cefaleia.md", detail: "../medicamentos/losartana.md")],
            onOpenSource: { opened.ids.append($0.id) }, initialPage: "index.md")
        let hosting = NSHostingView(rootView: view.frame(width: 640, height: 480).environment(\.colorScheme, .light))
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil; window.orderOut(nil) }

        let index = try await textView(containing: "Cefaleia", in: hosting)
        try click("Cefaleia", in: index)
        let page = try await textView(containing: "episódios sintéticos", in: hosting)
        try click("01/09/2026", in: page)
        #expect(opened.ids == [entry.id])
        try click("Índice", in: page)
        _ = try await textView(containing: "narrativa atual", in: hosting)
    }

    @MainActor private final class OpenedSources { var ids: [String] = [] }

    @MainActor
    private func textView(containing text: String, in root: NSView) async throws -> NSTextView {
        for _ in 0..<100 {
            root.layoutSubtreeIfNeeded()
            if let found = textViews(in: root).first(where: { $0.string.contains(text) }) { return found }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("texto não encontrado: \(text) em \(textViews(in: root).map(\.string))")
        throw CancellationError()
    }

    @MainActor
    private func textViews(in view: NSView) -> [NSTextView] {
        ([view] + view.subviews.flatMap { textViews(in: $0) as [NSView] }).compactMap { $0 as? NSTextView }
    }

    @MainActor
    private func click(_ label: String, in view: NSTextView) throws {
        let range = (view.string as NSString).range(of: label)
        #expect(range.location != NSNotFound, "\(label)")
        let link = try #require(view.textStorage?.attribute(.link, at: range.location, effectiveRange: nil))
        _ = view.delegate?.textView?(view, clickedOnLink: link, at: range.location)
    }
}
