// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// Where the reader is in the patient's full summary: the open page and the pages to go back to.
struct PatientWikiPageNavigation: Equatable, Sendable {
    private(set) var current: String
    private(set) var history: [String] = []

    /// Starts at `page` with `home` to go back to, or at `home`, the overview page.
    init(start page: String? = nil, home: String = PatientWikiPagePath.summary) {
        current = home
        if let page { open(page) }
    }

    mutating func open(_ path: String) {
        guard path != current else { return }
        history.append(current)
        current = path
    }

    mutating func back() {
        guard let previous = history.popLast() else { return }
        current = previous
    }
}

/// Inline text of a wiki page: [F#] opens the source, a link to another page of this wiki opens
/// it, and any other link is plain text. Links are resolved against the pages in memory only.
enum PatientWikiPageText {
    static let sourceScheme = "openpep-source"
    static let pageScheme = "openpep-page"
    private static let pattern = PatientWikiMarkdown.citationPattern + "|" + PatientWikiMarkdown.linkPattern

    static func attributed(_ text: String, page: String, pages: [String], activeLabels: Set<String>) -> AttributedString {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return PatientWikiInlineText.parsed(text) }
        var result = AttributedString()
        var cursor = text.startIndex
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            if cursor < range.lowerBound { result += PatientWikiInlineText.parsed(String(text[cursor..<range.lowerBound])) }
            cursor = range.upperBound
            if let number = Range(match.range(at: 1), in: text) {
                let label = "F" + text[number]
                var marker = AttributedString("[\(label)]")
                if activeLabels.contains(label) {
                    marker.link = URL(string: "\(sourceScheme)://\(label)")
                } else {
                    marker.foregroundColor = .secondary
                }
                result += marker
            } else if let title = Range(match.range(at: 2), in: text), let target = Range(match.range(at: 3), in: text) {
                var link = PatientWikiInlineText.parsed(String(text[title]))
                if let resolved = PatientWikiPagePath.resolve(String(text[target]), from: page),
                   let index = pages.firstIndex(of: resolved) {
                    link.link = URL(string: "\(pageScheme)://\(index)")
                }
                result += link
            }
        }
        if cursor < text.endIndex { result += PatientWikiInlineText.parsed(String(text[cursor...])) }
        return result
    }
}

/// Reads the patient's full summary (the multi-page wiki on disk): the subjects on the side, links
/// between pages, back, and the automatic checks below. Nothing here edits the pages; corrections go
/// through complementary notes.
struct PatientWikiPagesView: View {
    let pages: [PatientWikiPage]
    let sourceEntries: [String: PatientHistoryEntry]
    let findings: [PatientWikiLintFinding]?
    let onOpenSource: (PatientHistoryEntry) -> Void
    /// Vault concept pages that list this patient, computed by code; the patient's pages are not changed.
    let concepts: [VaultConceptLink]
    let onOpenConcept: ((String) -> Void)?
    @State private var navigation: PatientWikiPageNavigation
    @State private var showsFindings = false

    init(pages: [PatientWikiPage], sourceEntries: [String: PatientHistoryEntry], findings: [PatientWikiLintFinding]?,
         onOpenSource: @escaping (PatientHistoryEntry) -> Void, initialPage: String? = nil,
         concepts: [VaultConceptLink] = [], onOpenConcept: ((String) -> Void)? = nil) {
        self.pages = pages
        self.sourceEntries = sourceEntries
        self.findings = findings
        self.onOpenSource = onOpenSource
        self.concepts = concepts
        self.onOpenConcept = onOpenConcept
        let home = Self.home(of: pages)
        let start = initialPage.flatMap { path in pages.contains { $0.path == path } ? path : nil }
        _navigation = State(initialValue: PatientWikiPageNavigation(start: start, home: home))
    }

    /// The overview page, or the index of a wiki without one.
    static func home(of pages: [PatientWikiPage]) -> String {
        pages.contains { $0.path == PatientWikiPagePath.summary } ? PatientWikiPagePath.summary : PatientWikiPagePath.index
    }

    /// The side list: the overview first, then every subject in the generation's order; the index
    /// stays reachable through the links in the text.
    static func subjects(of pages: [PatientWikiPage]) -> [(path: String, title: String)] {
        let overview = pages.filter { $0.path == PatientWikiPagePath.summary }.map { (path: $0.path, title: "Visão geral") }
        let others = pages.filter { $0.path != PatientWikiPagePath.summary && $0.path != PatientWikiPagePath.index }
            .map { (path: $0.path, title: $0.title) }
        return overview + others
    }

    private var page: PatientWikiPage? {
        pages.first { $0.path == navigation.current } ?? pages.first { $0.path == Self.home(of: pages) }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            subjectList
            VStack(alignment: .leading, spacing: 8) {
                if !navigation.history.isEmpty {
                    Button("Voltar", systemImage: "chevron.left") { navigation.back() }.controlSize(.small)
                }
                if let page {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(Self.blocks(page.markdown).enumerated()), id: \.offset) { _, block in
                            blockView(block, page: page)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                    .id(page.path)
                    conceptsView(for: page)
                }
                findingsView
            }
        }
    }

    private var subjectList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Assuntos").font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
            ForEach(Self.subjects(of: pages), id: \.path) { subject in
                let selected = subject.path == navigation.current
                Button { navigation.open(subject.path) } label: {
                    Text(subject.title)
                        .fontWeight(selected ? .semibold : .regular)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4).padding(.horizontal, 6)
                        .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .frame(width: 190, alignment: .leading)
    }

    @ViewBuilder private func blockView(_ block: Block, page: PatientWikiPage) -> some View {
        switch block {
        case let .heading(level, text):
            Text(PatientWikiInlineText.parsed(PatientWikiMarkdown.plainLinks(text)))
                .font(level == 1 ? .title3.weight(.semibold) : .headline)
                .padding(.top, level == 1 ? 0 : 4)
        case let .item(text):
            // The bullet goes inside the text: the AppKit text view has no baseline to align a
            // separate SwiftUI bullet with, and the item then broke into two lines.
            inline("•  " + text, page: page)
                .padding(.leading, 4)
        case let .paragraph(text):
            inline(text, page: page)
        }
    }

    private func inline(_ text: String, page: PatientWikiPage) -> some View {
        PatientWikiSourceText(attributedText: PatientWikiPageText.attributed(text, page: page.path,
            pages: pages.map(\.path), activeLabels: Set(sourceEntries.keys))) { url in
            if url.scheme == PatientWikiPageText.pageScheme, let index = url.host.flatMap(Int.init), pages.indices.contains(index) {
                navigation.open(pages[index].path)
            } else if url.scheme == PatientWikiPageText.sourceScheme, let label = url.host?.uppercased(),
                      let entry = sourceEntries[label] {
                onOpenSource(entry)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHint("Os links abrem outro assunto ou a fonte citada.")
    }

    /// On the overview and the index, every concept of the patient shared with someone else; on
    /// another page, the shared concepts that point to it.
    static func conceptLinks(_ concepts: [VaultConceptLink], on page: String) -> [VaultConceptLink] {
        let shared = concepts.filter { $0.patients > 1 }
        return page == PatientWikiPagePath.index || page == PatientWikiPagePath.summary
            ? shared : shared.filter { $0.page == page }
    }

    /// "Outros pacientes com hipertensão arterial (2)": the concept as the doctor reads it.
    static func otherPatientsLabel(_ link: VaultConceptLink) -> String {
        let name = lowercasedFirst(link.title)
        let phrase = switch link.kind {
        case .medications: "Outros pacientes que usam \(name)"
        case .allergies: PatientSearch.normalize(name).hasPrefix("alerg") ? "Outros pacientes com \(name)"
            : "Outros pacientes com alergia a \(name)"
        case .problems, .procedures: "Outros pacientes com \(name)"
        }
        return phrase + " (\(link.patients - 1))"
    }

    /// Lowercases the first letter unless the word looks like an acronym ("HAS", "DPOC").
    static func lowercasedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        let second = text.dropFirst().first
        if let second, second.isUppercase { return text }
        return first.lowercased() + text.dropFirst()
    }

    @ViewBuilder private func conceptsView(for page: PatientWikiPage) -> some View {
        let links = Self.conceptLinks(concepts, on: page.path)
        if let onOpenConcept, !links.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(links, id: \.path) { link in
                    Button { onOpenConcept(link.path) } label: {
                        Label(Self.otherPatientsLabel(link), systemImage: "person.2")
                    }
                    .buttonStyle(.link)
                    .accessibilityHint("Abre a lista dos pacientes que têm o mesmo registro no resumo.")
                }
                Text("Lista feita pelo aplicativo a partir dos resumos dos pacientes.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
        }
    }

    @ViewBuilder private var findingsView: some View {
        if let findings {
            if findings.isEmpty {
                Text("Conferência automática: sem avisos.").font(.caption).foregroundStyle(.secondary)
            } else {
                DisclosureGroup(isExpanded: $showsFindings) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(findings, id: \.self) { finding in
                            Text(finding.page + " · " + finding.message).font(.caption).textSelection(.enabled)
                        }
                        Text("A conferência não altera o resumo. Use Atualizar para reescrevê-lo a partir das fontes.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } label: {
                    Text("Conferência automática: \(findings.count) \(findings.count == 1 ? "aviso" : "avisos")")
                        .font(.caption)
                }
            }
        }
    }

    enum Block: Equatable {
        case heading(Int, String)
        case item(String)
        case paragraph(String)
    }

    /// The small Markdown subset the prompt asks for: headings, "-" lists and paragraphs.
    static func blocks(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph.removeAll()
        }
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
            } else if let hashes = line.range(of: "^#{1,6} ", options: .regularExpression) {
                flush()
                blocks.append(.heading(line[hashes].count - 1, String(line[hashes.upperBound...])))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flush()
                blocks.append(.item(String(line.dropFirst(2))))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }
}
