// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import OpenPEPDocumentos

/// Where the reader is in the patient's full summary: the open page and the pages to go back to.
struct PatientWikiPageNavigation: Equatable, Sendable {
    private(set) var current: String
    private(set) var history: [String] = []
    /// Pages left by going back, reopened by going forward; opening another page clears them.
    private(set) var forwardHistory: [String] = []

    /// Starts at `page` with `home` to go back to, or at `home`, the overview page.
    init(start page: String? = nil, home: String = PatientWikiPagePath.summary) {
        current = home
        if let page { open(page) }
    }

    mutating func open(_ path: String) {
        guard path != current else { return }
        history.append(current)
        forwardHistory.removeAll()
        current = path
    }

    mutating func back() {
        guard let previous = history.popLast() else { return }
        forwardHistory.append(current)
        current = previous
    }

    mutating func forward() {
        guard let next = forwardHistory.popLast() else { return }
        history.append(current)
        current = next
    }
}

/// Inline text of a wiki page as the doctor reads it. The [F#] markers stay in the stored page (the
/// checks and the export rely on them) but are not shown: a date in the text opens the source cited
/// for it, a link to another page of this wiki opens it, and any other link is plain text. Links are
/// resolved against the pages in memory only.
enum PatientWikiPageText {
    static let sourceScheme = "openpep-source"
    static let pageScheme = "openpep-page"
    private static let datePattern = #"(?<![0-9/])([0-3][0-9]/[01][0-9]/[0-9]{4})(?![0-9/])"#
    private static let pattern = PatientWikiMarkdown.citationPattern + "|" + PatientWikiMarkdown.linkPattern + "|" + datePattern

    private enum Token {
        case text(String)
        case citation(String)
        case page(title: String, target: String)
        case date(String)
    }

    /// `sourceDates` maps each verified source label ("F2") to its day as written in the text
    /// ("29/11/2026"); a label missing from it is not opened.
    static func attributed(_ text: String, page: String, pages: [String], sourceDates: [String: String]) -> AttributedString {
        let tokens = tokens(text)
        let targets = dateTargets(tokens, sourceDates: sourceDates)
        // The paragraph is parsed as Markdown once, with a placeholder in place of each link, so that
        // emphasis around a link ("**07/09/2026:**") still closes; each placeholder then takes its
        // link with the emphasis around it.
        var source = ""
        var links: [(placeholder: Character, link: AttributedString)] = []
        for (index, token) in tokens.enumerated() {
            switch token {
            case let .text(value):
                // A hidden marker takes the space before it, so "pé [F4]. No" reads "pé. No".
                var value = value
                if index + 1 < tokens.count, case .citation = tokens[index + 1] {
                    while value.last?.isWhitespace == true { value.removeLast() }
                }
                if source.isEmpty { while value.first?.isWhitespace == true { value.removeFirst() } }
                source += value
            case .citation:
                continue
            case let .page(title, target):
                var link = PatientWikiInlineText.parsed(title)
                if let resolved = PatientWikiPagePath.resolve(target, from: page), let position = pages.firstIndex(of: resolved) {
                    link.link = URL(string: "\(pageScheme)://\(position)")
                    link.inlinePresentationIntent = .stronglyEmphasized
                }
                links.append((placeholder(links.count), link))
                source.append(links[links.count - 1].placeholder)
            case let .date(value):
                var date = AttributedString(value)
                if let label = targets[index] { date.link = URL(string: "\(sourceScheme)://\(label)") }
                links.append((placeholder(links.count), date))
                source.append(links[links.count - 1].placeholder)
            }
        }
        var result = PatientWikiInlineText.parsed(source)
        for (mark, link) in links {
            guard let start = result.characters.firstIndex(of: mark) else { continue }
            let range = start..<result.characters.index(after: start)
            var piece = link
            if let emphasis = result[range].inlinePresentationIntent {
                for run in piece.runs {
                    piece[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(emphasis)
                }
            }
            result.replaceSubrange(range, with: piece)
        }
        return result
    }

    /// A character from Unicode's private use area, which wiki text does not contain.
    private static func placeholder(_ index: Int) -> Character {
        Character(Unicode.Scalar(UInt32(0xE000 + index % 0x1900))!)
    }

    /// The source a date opens, decided by code: a cited source of the same day anywhere in the
    /// paragraph, else the first source cited after the date in the same sentence, else none.
    static func dateSources(_ text: String, sourceDates: [String: String]) -> [String: String] {
        let tokens = tokens(text)
        var result: [String: String] = [:]
        for (index, label) in dateTargets(tokens, sourceDates: sourceDates) {
            if case let .date(value) = tokens[index] { result[value] = label }
        }
        return result
    }

    private static func dateTargets(_ tokens: [Token], sourceDates: [String: String]) -> [Int: String] {
        let cited = tokens.compactMap { token -> String? in
            if case let .citation(label) = token, sourceDates[label] != nil { label } else { nil }
        }
        var result: [Int: String] = [:]
        for (index, token) in tokens.enumerated() {
            guard case let .date(value) = token else { continue }
            if let sameDay = cited.first(where: { sourceDates[$0] == value }) {
                result[index] = sameDay
                continue
            }
            for later in tokens[(index + 1)...] {
                if case let .text(value) = later, value.contains(". ") || value.hasSuffix(".") { break }
                if case let .citation(label) = later, sourceDates[label] != nil {
                    result[index] = label
                    break
                }
            }
        }
        return result
    }

    private static func tokens(_ text: String) -> [Token] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [.text(text)] }
        var tokens: [Token] = []
        var cursor = text.startIndex
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            if cursor < range.lowerBound { tokens.append(.text(String(text[cursor..<range.lowerBound]))) }
            cursor = range.upperBound
            if let number = Range(match.range(at: 1), in: text) {
                tokens.append(.citation("F" + text[number]))
            } else if let title = Range(match.range(at: 2), in: text), let target = Range(match.range(at: 3), in: text) {
                tokens.append(.page(title: String(text[title]), target: String(text[target])))
            } else if let date = Range(match.range(at: 4), in: text) {
                tokens.append(.date(String(text[date])))
            }
        }
        if cursor < text.endIndex { tokens.append(.text(String(text[cursor...]))) }
        return tokens
    }

    /// The day of each verified source as the text writes it, in the doctor's time zone.
    static func sourceDates(_ entries: [String: PatientHistoryEntry], timeZone: TimeZone = .current) -> [String: String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "dd/MM/yyyy"
        return entries.compactMapValues { $0.date.map(formatter.string(from:)) }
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
    @State private var historyOwner = UUID()
    @Environment(\.inPageHistory) private var inPageHistory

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
        .onAppear(perform: publishHistory)
        .onChange(of: navigation) { _, _ in publishHistory() }
        .onDisappear { inPageHistory?.clear(owner: historyOwner) }
    }

    /// Lets the window's back and forward (toolbar, ⌘[ ⌘], mouse buttons, swipe) move between
    /// subjects before leaving the patient.
    private func publishHistory() {
        inPageHistory?.update(owner: historyOwner, canGoBack: !navigation.history.isEmpty,
                              canGoForward: !navigation.forwardHistory.isEmpty,
                              back: { navigation.back() }, forward: { navigation.forward() })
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
            let title = Self.headingTitle(text, level: level, page: page.path)
            if level == 1, title == Self.fullSummaryTitle {
                Divider().padding(.top, 14).padding(.bottom, 6)
            }
            Text(PatientWikiInlineText.parsed(PatientWikiMarkdown.plainLinks(title)))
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

    static let fullSummaryTitle = "Resumo completo"

    /// The overview page keeps the headings the generation writes on disk; the reader names them
    /// for what they are: the case in one line, then the full summary.
    static func headingTitle(_ text: String, level: Int, page: String) -> String {
        guard level == 1, page == PatientWikiPagePath.summary else { return text }
        switch PatientSearch.normalize(text).lowercased() {
        case "resumo breve": return "O caso em uma linha"
        case "resumo": return fullSummaryTitle
        default: return text
        }
    }

    private func inline(_ text: String, page: PatientWikiPage) -> some View {
        PatientWikiSourceText(attributedText: PatientWikiPageText.attributed(text, page: page.path,
            pages: pages.map(\.path), sourceDates: sourceDates), linkStyle: .quiet) { url in
            if url.scheme == PatientWikiPageText.pageScheme, let index = url.host.flatMap(Int.init), pages.indices.contains(index) {
                navigation.open(pages[index].path)
            } else if url.scheme == PatientWikiPageText.sourceScheme, let label = url.host?.uppercased(),
                      let entry = sourceEntries[label] {
                onOpenSource(entry)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHint("Os assuntos em negrito abrem outra página; as datas abrem o registro de origem.")
    }

    private var sourceDates: [String: String] { PatientWikiPageText.sourceDates(sourceEntries) }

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
