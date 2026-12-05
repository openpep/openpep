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

            Episódios sintéticos no fim da tarde [F1] [F9].
            Ver [Losartana](../medicamentos/losartana.md), [Site](https://example.com) e [Índice](../index.md).
            """, citations: []),
    ]

    @Test("navigation opens pages, ignores reopening the current one and goes back in order")
    func navigation() {
        var navigation = PatientWikiPageNavigation()
        #expect(navigation.current == "index.md" && navigation.history.isEmpty)
        navigation.open("problemas/cefaleia.md")
        navigation.open("problemas/cefaleia.md")
        navigation.open("summary.md")
        #expect(navigation.current == "summary.md" && navigation.history == ["index.md", "problemas/cefaleia.md"])
        navigation.back()
        #expect(navigation.current == "problemas/cefaleia.md")
        navigation.back()
        navigation.back()
        #expect(navigation.current == "index.md" && navigation.history.isEmpty)
    }

    @MainActor
    @Test("a reader opened on a page goes back to the index; concepts show on the index and their page")
    func startPageAndConcepts() {
        var navigation = PatientWikiPageNavigation(start: "problemas/cefaleia.md")
        #expect(navigation.current == "problemas/cefaleia.md" && navigation.history == ["index.md"])
        navigation.back()
        #expect(navigation.current == "index.md")
        #expect(PatientWikiPageNavigation(start: "index.md").history.isEmpty)
        let concepts = [
            VaultConceptLink(path: "problemas/snomed-25064002.md", title: "Headache (finding)", kind: .problems,
                             page: "problemas/cefaleia.md"),
            VaultConceptLink(path: "medicamentos/losartana.md", title: "Losartana", kind: .medications, page: "summary.md"),
        ]
        #expect(PatientWikiPagesView.conceptLinks(concepts, on: "index.md") == concepts)
        #expect(PatientWikiPagesView.conceptLinks(concepts, on: "problemas/cefaleia.md") == [concepts[0]])
        #expect(PatientWikiPagesView.conceptLinks(concepts, on: "medicamentos/outra.md").isEmpty)
    }

    @MainActor
    @Test("a reader given a page of this wiki opens on it, and on the index otherwise")
    func readerStartsOnPage() async throws {
        for (start, text) in [("problemas/cefaleia.md", "Episódios sintéticos"), ("problemas/ausente.md", "narrativa atual")] {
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

    @Test("only links to pages in this wiki and verified sources become links")
    func inlineLinks() {
        let text = PatientWikiPagesView.blocks(pages[2].markdown).compactMap { block -> String? in
            if case let .paragraph(text) = block { return text } else { return nil }
        }.joined()
        let attributed = PatientWikiPageText.attributed(text, page: "problemas/cefaleia.md",
            pages: pages.map(\.path), activeLabels: ["F1"])
        let links = attributed.runs.compactMap { run in run.link.map { (String(attributed[run.range].characters), $0.absoluteString) } }
        #expect(links.map(\.0) == ["[F1]", "Índice"])
        #expect(links.map(\.1) == ["openpep-source://F1", "openpep-page://1"])
        let plain = String(attributed.characters)
        #expect(plain.contains("[F9]") && plain.contains("Losartana") && plain.contains("Site") && !plain.contains("https"))
    }

    @Test("the page subset parses headings, items and paragraphs")
    func blocks() {
        #expect(PatientWikiPagesView.blocks(pages[2].markdown) == [
            .heading(1, "Cefaleia"), .heading(2, "Evolução"),
            .paragraph("Episódios sintéticos no fim da tarde [F1] [F9]. Ver [Losartana](../medicamentos/losartana.md), [Site](https://example.com) e [Índice](../index.md)."),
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
            onOpenSource: { opened.ids.append($0.id) })
        let hosting = NSHostingView(rootView: view.frame(width: 640, height: 480).environment(\.colorScheme, .light))
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil; window.orderOut(nil) }

        let index = try await textView(containing: "Cefaleia", in: hosting)
        try click("Cefaleia", in: index)
        let page = try await textView(containing: "Episódios sintéticos", in: hosting)
        try click("[F1]", in: page)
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
