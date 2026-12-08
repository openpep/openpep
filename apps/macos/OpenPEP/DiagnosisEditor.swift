// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import SwiftUI

/// CID-10 from the Ministry of Health list (BRCID10), which adds the COVID-19 and Zika codes to the
/// DATASUS V2008 edition. The server cuts titles at 128 characters; those titles are completed from the
/// DATASUS catalog when it holds the same title in full.
enum BundledDiagnosisCatalog {
    static let result: Result<LocalDiagnosisCatalog, Error> = Result {
        guard let url = Bundle.main.url(forResource: "cid10-br-2008", withExtension: "tsv")
            ?? Bundle.main.url(forResource: "cid10-br-2008", withExtension: "tsv", subdirectory: "Resources") else {
            throw ConsultationFieldsError.invalidCatalog
        }
        let datasus = try LocalDiagnosisCatalog(tsv: String(contentsOf: url, encoding: .utf8))
        return try LocalDiagnosisCatalog(ministry: BRTerminology.bundled("BRCID10"), completingTitlesFrom: datasus)
    }
    static func normalizedCode(_ code: String) -> String {
        code.uppercased().replacingOccurrences(of: ".", with: "").trimmingCharacters(in: .whitespaces)
    }
    static let codes: Set<String> = Set((try? result.get().entries.map { normalizedCode($0.code) }) ?? [])
}

enum ConsultationDiagnoses {
    /// Explicit codes only; never infer a diagnosis from symptom wording.
    static func suggestions(body: String, patient: PatientSummary?) -> [ConsultationFieldItem] {
        unique(cited(in: body) + previous(for: patient))
    }

    /// CID-10 codes written in the note text itself.
    static func cited(in body: String) -> [ConsultationFieldItem] {
        var result: [ConsultationFieldItem] = []
        let text = (try? LinearConsultationPage(body: body).consultation) ?? body
        if let regex = try? NSRegularExpression(pattern: #"(?i)\b[A-Z][0-9]{2}(?:\.?[0-9])?\b"#),
           let catalog = try? BundledDiagnosisCatalog.result.get() {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text) else { continue }
                let code = BundledDiagnosisCatalog.normalizedCode(String(text[range]))
                if let entry = catalog.entries.first(where: { BundledDiagnosisCatalog.normalizedCode($0.code) == code }) {
                    result.append(.init(kind: .diagnosis, values: [.code: entry.code, .title: entry.title, .course: "Não crônico"]))
                }
            }
        }
        return unique(result)
    }

    /// Diagnoses recorded in this patient's finalized consultations, most recent first.
    static func previous(for patient: PatientSummary?) -> [ConsultationFieldItem] {
        var result: [ConsultationFieldItem] = []
        for encounter in (patient?.encounters ?? []).sorted(by: { $0.metadata.startedAt > $1.metadata.startedAt }) {
            guard case let .verified(finalization) = encounter.finalizationStatus,
                  let fields = try? ConsultationFields.read(from: finalization.finalNote.body) else { continue }
            result += fields.items.filter { $0.kind == .diagnosis && BundledDiagnosisCatalog.codes.contains(BundledDiagnosisCatalog.normalizedCode($0[.code])) }
        }
        return unique(result)
    }

    private static func unique(_ items: [ConsultationFieldItem]) -> [ConsultationFieldItem] {
        var seen = Set<String>()
        return items.filter { seen.insert(BundledDiagnosisCatalog.normalizedCode($0[.code])).inserted }
    }

    /// Most recent explicit observation wins, including an unchecked chronic checkbox.
    static func chronic(from bodies: [String]) -> [ConsultationFieldItem] {
        var latest: [String: ConsultationFieldItem] = [:]
        for body in bodies {
            guard let fields = try? ConsultationFields.read(from: body) else { continue }
            for item in fields.items where item.kind == .diagnosis {
                let code = BundledDiagnosisCatalog.normalizedCode(item[.code])
                guard BundledDiagnosisCatalog.codes.contains(code) else { continue }
                latest[code] = item
            }
        }
        return latest.values.filter { $0[.course] == "Crônico" }.sorted { $0[.code] < $1[.code] }
    }

    static func chronic(in patient: PatientSummary, excluding encounterID: String? = nil) -> [ConsultationFieldItem] {
        let observations = patient.encounters.filter { $0.metadata.encounterID != encounterID }
            .flatMap { encounter -> [(date: String, id: String, body: String)] in
                guard case let .verified(finalization) = encounter.finalizationStatus else { return [] }
                return [(finalization.finalNote.metadata.finalizedAt, encounter.metadata.encounterID, finalization.finalNote.body)]
                    + finalization.addenda.map { ($0.metadata.createdAt, $0.metadata.addendumID, $0.body) }
            }.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
        let bodies = observations.map(\.body)
        return chronic(from: bodies)
    }

    static func carryingChronic(into body: String, patient: PatientSummary, encounterID: String) throws -> String {
        var fields = try ConsultationFields.read(from: body)
        guard !fields.items.contains(where: { $0.kind == .diagnosis }) else { return body }
        fields.items.insert(contentsOf: chronic(in: patient, excluding: encounterID), at: 0)
        return try fields.replacing(in: body)
    }
}

struct DiagnosisEditor: View {
    @Binding var bodyText: String
    var previousPatient: PatientSummary? = nil
    /// CID-10 codes proposed by the AI from the finished note; added only on click.
    var aiSuggestions: [ConsultationFieldItem] = []
    var aiSuggestionsLoading = false
    /// Outcome of the last AI request when it brought nothing to show.
    var aiSuggestionsMessage: String? = nil
    /// Asks the AI for proposals from the current note; nil when AI suggestions are off.
    var onSuggest: (() -> Void)? = nil
    @State private var query = ""
    @State private var showsSearch = false
    @State private var commentCode: String?
    @FocusState private var searchFocused: Bool
    @State private var error: String?
    private var diagnoses: [ConsultationFieldItem] {
        ((try? ConsultationFields.read(from: bodyText).items) ?? []).filter { $0.kind == .diagnosis }
    }
    private var matches: [LocalDiagnosisCatalog.Entry] {
        let selected = Set(diagnoses.map { BundledDiagnosisCatalog.normalizedCode($0[.code]) })
        return ((try? BundledDiagnosisCatalog.result.get().search(query)) ?? [])
            .filter { !selected.contains(BundledDiagnosisCatalog.normalizedCode($0.code)) }
    }
    private func notIncluded(_ items: [ConsultationFieldItem]) -> [ConsultationFieldItem] {
        let selected = Set(diagnoses.map { BundledDiagnosisCatalog.normalizedCode($0[.code]) })
        return items.filter { !selected.contains(BundledDiagnosisCatalog.normalizedCode($0[.code])) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Diagnósticos").font(.headline)
                if diagnoses.isEmpty && !showsSearch {
                    Text("Nenhum nesta consulta").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if let onSuggest, diagnoses.isEmpty, !aiSuggestionsLoading {
                    Button("Sugerir com IA", action: onSuggest).buttonStyle(.borderless)
                        .help("Envia o texto da nota à OpenAI para propor códigos CID-10, que você confirma")
                }
                Button(showsSearch ? "Concluir" : "Adicionar", systemImage: showsSearch ? "checkmark" : "plus") {
                    showsSearch.toggle()
                    searchFocused = showsSearch
                    if !showsSearch { query = "" }
                }.buttonStyle(.borderless)
            }
            if !diagnoses.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diagnoses.enumerated()), id: \.offset) { index, item in
                        if index > 0 { Divider() }
                        diagnosisCard(item, index: index)
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            }
            if showsSearch {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Buscar por código CID-10 ou descrição", text: $query).searchClearButton($query)
                        .textFieldStyle(.plain).focused($searchFocused)
                        .accessibilityLabel("Buscar novo diagnóstico por código CID-10 ou descrição")
                        .onSubmit { if let first = matches.first { add(first) } }
                    if !query.isEmpty {
                        Button("Limpar busca", systemImage: "xmark.circle.fill") { query = ""; searchFocused = true }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }.padding(10)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searchFocused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: searchFocused ? 2 : 1))
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    searchResults
                }
                Label("CID-10 Brasil · edição 2008 · busca offline", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Crônicos de consultas finalizadas são recuperados automaticamente. Desmarque Crônico quando deixar de se aplicar. A edição histórica não inclui códigos posteriores a 2008.")
            }
            }
            let proposed = notIncluded(aiSuggestions)
            if aiSuggestionsLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Sugerindo diagnósticos a partir da nota…").font(.caption).foregroundStyle(.secondary)
                }
            } else if !proposed.isEmpty {
                suggestionGroup("Sugeridos pela IA a partir da nota · confira antes de incluir", items: proposed)
            } else if let aiSuggestionsMessage {
                Text(aiSuggestionsMessage).font(.caption).foregroundStyle(.secondary)
            }
            let proposedCodes = Set(proposed.map { BundledDiagnosisCatalog.normalizedCode($0[.code]) })
            let cited = notIncluded(ConsultationDiagnoses.cited(in: bodyText))
                .filter { !proposedCodes.contains(BundledDiagnosisCatalog.normalizedCode($0[.code])) }
            if !cited.isEmpty { suggestionGroup("Citados na nota", items: cited) }
            let citedCodes = Set(cited.map { BundledDiagnosisCatalog.normalizedCode($0[.code]) })
            let previous = notIncluded(ConsultationDiagnoses.previous(for: previousPatient))
                .filter { !citedCodes.contains(BundledDiagnosisCatalog.normalizedCode($0[.code])) }
            if !previous.isEmpty { suggestionGroup("De consultas anteriores", items: Array(previous.prefix(8))) }
            if case .failure = BundledDiagnosisCatalog.result {
                Label("O catálogo CID-10 não pôde ser carregado. Reabra ou reinstale o app.", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
    }

    /// Diagnoses the doctor can bring in with one click; nothing is added on its own.
    private func suggestionGroup(_ title: String, items: [ConsultationFieldItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            WrappingRow(spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Button { edit { $0.append(item) } } label: {
                        HStack(spacing: 6) {
                            Text(item[.code]).font(.callout.monospaced().weight(.semibold))
                            Text(item[.title]).font(.callout).lineLimit(1)
                            Image(systemName: "plus").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.quaternary.opacity(0.6), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(item[.title])
                    .accessibilityLabel("Adicionar diagnóstico \(item[.code]), \(item[.title])")
                }
            }
        }
    }

    private func diagnosisCard(_ item: ConsultationFieldItem, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Text(item[.code].isEmpty ? "Sem CID" : item[.code])
                    .font(.body.monospaced().weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                Text(item[.title]).font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                Toggle("Crônico", isOn: Binding(get: { item[.course] == "Crônico" }, set: { value in
                    change(index) { $0[.course] = value ? "Crônico" : "Não crônico" }
                })).toggleStyle(.checkbox).fixedSize().padding(.top, 4)
                    .accessibilityLabel("Diagnóstico \(item[.code]) crônico")
                Button("Comentário", systemImage: item[.detail].isEmpty ? "text.bubble" : "text.bubble.fill") {
                    commentCode = item[.code]
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 28, height: 28)
                .accessibilityLabel("Comentário do diagnóstico \(item[.code])")
                .help(item[.detail].isEmpty ? "Adicionar comentário" : item[.detail])
                .popover(isPresented: Binding(get: { commentCode == item[.code] }, set: { if !$0 { commentCode = nil } })) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Comentário · \(item[.code])").font(.headline)
                        TextField("Acrescente detalhes, se necessário", text: Binding(get: { item[.detail] }, set: { value in
                            change(index) { $0[.detail] = value }
                        }), axis: .vertical).textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Comentário opcional do diagnóstico \(item[.code])")
                        Button("Concluir") { commentCode = nil }
                    }.padding(16).frame(width: 320)
                }
                Button("Remover", systemImage: "minus.circle") { remove(index) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 28, height: 28)
                    .accessibilityLabel("Remover diagnóstico \(item[.code])")
                    .help("Remover este diagnóstico da consulta")
            }

        }.padding(10)
    }

    private var searchResults: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Resultados da busca").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            if matches.isEmpty {
                Text("Nenhum código encontrado ou os resultados já foram incluídos.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(matches) { entry in
                            Button { add(entry) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(entry.code).fontWeight(.semibold).frame(width: 62, alignment: .leading)
                                    Text(entry.title).multilineTextAlignment(.leading)
                                    Spacer()
                                    Label("Adicionar", systemImage: "plus.circle").font(.callout).foregroundStyle(Color.accentColor)
                                }.padding(10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityLabel("Adicionar diagnóstico \(entry.code), \(entry.title)")
                            Divider()
                        }
                    }
                }.frame(maxHeight: 220)
            }
        }
    }
    private func edit(_ transform: (inout [ConsultationFieldItem]) -> Void) {
        do {
            var fields = try ConsultationFields.read(from: bodyText)
            var items = fields.items.filter { $0.kind == .diagnosis }
            transform(&items)
            fields.items.removeAll { $0.kind == .diagnosis }
            fields.items.insert(contentsOf: items, at: 0)
            bodyText = try fields.replacing(in: bodyText)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
    private func add(_ entry: LocalDiagnosisCatalog.Entry) {
        edit { items in
            guard !items.contains(where: { BundledDiagnosisCatalog.normalizedCode($0[.code]) == BundledDiagnosisCatalog.normalizedCode(entry.code) }) else { return }
            items.append(ConsultationFieldItem(kind: .diagnosis, values: [.code: entry.code, .title: entry.title, .course: "Não crônico"]))
        }
        query = ""
        searchFocused = true
    }
    private func change(_ index: Int, _ transform: (inout ConsultationFieldItem) -> Void) {
        edit { if $0.indices.contains(index) { transform(&$0[index]) } }
    }
    private func remove(_ index: Int) { edit { if $0.indices.contains(index) { $0.remove(at: index) } } }
}

/// Lays children left to right and wraps to the next line when the width runs out.
struct WrappingRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.init(width: width, height: nil))
            if x > 0, x + size.width > width { x = 0; y += lineHeight + spacing; lineHeight = 0 }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.init(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += lineHeight + spacing; lineHeight = 0 }
            subview.place(at: CGPoint(x: x, y: y), proposal: .init(width: min(size.width, bounds.width), height: size.height))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
