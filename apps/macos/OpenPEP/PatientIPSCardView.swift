// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Combine
import SwiftUI

/// What the compact card shows for one IPS document, in plain clinical Portuguese: a stored
/// version as published, or the current wiki proposal built in memory and not yet approved.
struct PatientIPSCard: Equatable {
    struct Line: Equatable, Identifiable {
        let id: Int
        let label: String
        let detail: String
    }

    struct Group: Equatable, Identifiable {
        let id: String
        let title: String
        let lines: [Line]
        /// Shown when the section has no item.
        let emptyText: String
    }

    let title: String
    let versionLine: String
    let isEarlier: Bool
    /// Replaces the allergy lines when there are none: known absence or not informed.
    let allergyText: String?
    let allergies: [Line]
    let grid: [Group]
    let others: [Group]

    var othersSummary: String? {
        let present = others.filter { !$0.lines.isEmpty }
        guard !present.isEmpty else { return nil }
        return "Também: " + present.map { "\($0.title.lowercased()) \($0.lines.count)" }.joined(separator: " · ")
    }

    /// Items the next export adds or changes, and items it drops, against an exported version, by review identity.
    struct Changes: Equatable {
        let added: Int
        let removed: Int
        var total: Int { added + removed }

        /// "2 novos ou alterados · 1 sai", or nil without changes.
        var text: String? {
            let parts = [added == 0 ? nil : added == 1 ? "1 novo ou alterado" : "\(added) novos ou alterados",
                         removed == 0 ? nil : removed == 1 ? "1 sai" : "\(removed) saem"].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    static func changes(current: [PatientWikiFact], since publication: PatientIPSPublication) -> Changes {
        let now = Set(current.map(\.id)), then = Set(publication.items.compactMap(\.itemKey))
        return Changes(added: now.subtracting(then).count, removed: then.subtracting(now).count)
    }

    /// The general known-absence concept ("no known allergy"); narrower claims are listed as items.
    private static let knownAbsence = "716186003"
    private static let titles: [(code: String, title: String)] = [
        ("11450-4", "Problemas"), ("10160-0", "Medicamentos"), ("30954-2", "Resultados recentes"),
        ("11348-0", "Problemas anteriores"), ("8716-3", "Sinais vitais"), ("47519-4", "Procedimentos"),
        ("11369-6", "Imunizações"), ("29762-2", "História social"),
    ]

    static func make(_ publication: PatientIPSPublication, isLatest: Bool, patientName: String,
                     age: Int?) -> PatientIPSCard {
        make(bundle: publication.data,
             versionLine: "IPS versão \(publication.version) · publicado em \(displayDate(publication.publishedAt))"
                + " · validado por \(publication.publishedBy)",
             isEarlier: !isLatest, patientName: patientName, age: age)
    }

    static func make(bundle data: Data, versionLine: String, isEarlier: Bool, patientName: String,
                     age: Int?) -> PatientIPSCard {
        let bundle = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let entries = bundle["entry"] as? [[String: Any]] ?? []
        let resources = Dictionary(entries.compactMap { entry -> (String, [String: Any])? in
            guard let url = entry["fullUrl"] as? String, let resource = entry["resource"] as? [String: Any] else { return nil }
            return (url, resource)
        }, uniquingKeysWith: { first, _ in first })
        let composition = entries.first?["resource"] as? [String: Any] ?? [:]
        var sections: [String: [String: Any]] = [:]
        for section in composition["section"] as? [[String: Any]] ?? [] {
            if let code = ((section["code"] as? [String: Any])?["coding"] as? [[String: Any]])?.first?["code"] as? String {
                sections[code] = section
            }
        }
        func lines(_ code: String) -> [Line] {
            guard let section = sections[code], section["emptyReason"] == nil else { return [] }
            var blocks = narrativeBlocks(section)
            if code == "30954-2" || code == "8716-3" {
                // Latest value of each result only; trends are not shown here.
                var latest: [String: Block] = [:]
                for block in blocks where (latest[block.label]?.date ?? "") <= block.date { latest[block.label] = block }
                blocks = blocks.filter { latest[$0.label] == $0 }
            }
            return blocks.enumerated().map { Line(id: $0.offset, label: $0.element.label, detail: $0.element.detail) }
        }

        let allergySection = sections["48765-2"]
        let allergyResources = (allergySection?["entry"] as? [[String: Any]] ?? [])
            .compactMap { ($0["reference"] as? String).flatMap { resources[$0] } }
        // Only a sole absence statement reads as "none known"; otherwise every item is listed.
        let statesAbsence = allergyResources.count == 1 && allergyResources.allSatisfy { resource in
            ((resource["code"] as? [String: Any])?["coding"] as? [[String: Any]] ?? [])
                .contains { $0["code"] as? String == knownAbsence }
        } && narrativeBlocks(allergySection ?? [:]).count == 1
        let allergies = statesAbsence ? [] : lines("48765-2")
        let allergyText: String? = statesAbsence ? "Nenhuma alergia conhecida"
            : allergies.isEmpty ? "Alergias não informadas" : nil

        let gridCodes = ["11450-4", "10160-0"] + (sections["30954-2"] == nil ? [] : ["30954-2"])
        let group = { (code: String) in
            Group(id: code, title: titles.first { $0.code == code }!.title, lines: lines(code),
                  emptyText: sections[code]?["emptyReason"] != nil ? "Não informado" : "Nenhum registrado")
        }
        let otherCodes = titles.map(\.code).filter { !gridCodes.contains($0) && $0 != "30954-2" }
        return PatientIPSCard(
            title: age.map { "\(patientName) · \($0) \($0 == 1 ? "ano" : "anos")" } ?? patientName,
            versionLine: versionLine, isEarlier: isEarlier, allergyText: allergyText, allergies: allergies,
            grid: gridCodes.map(group), others: otherCodes.filter { sections[$0] != nil }.map(group))
    }

    static func displayDate(_ timestamp: String) -> String {
        guard let date = ISO8601DateFormatter().date(from: timestamp) else { return timestamp }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR")
        formatter.dateFormat = "dd/MM/yyyy"
        return formatter.string(from: date)
    }

    private struct Block: Equatable {
        let label: String
        let detail: String
        let date: String
    }

    /// Each item of a section narrative: its label and a short detail (dose, value, situation, date).
    private static func narrativeBlocks(_ section: [String: Any]) -> [Block] {
        guard let div = (section["text"] as? [String: Any])?["div"] as? String,
              let open = div.firstIndex(of: ">"), let close = div.range(of: "</div>", options: .backwards) else { return [] }
        let text = String(div[div.index(after: open)..<close.lowerBound])
            .replacingOccurrences(of: "<br/>", with: "\n").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
        return text.components(separatedBy: "\n\n").compactMap { raw in
            let lines = raw.components(separatedBy: "\n").filter {
                !$0.isEmpty && !$0.hasPrefix("Alergia com estado clínico não informado")
            }
            guard let first = lines.first, let colon = first.range(of: ": ") else { return nil }
            func value(after prefix: String, in line: String) -> String? {
                guard let range = line.range(of: prefix) else { return nil }
                let rest = line[range.upperBound...]
                let end = rest.range(of: ". ")?.lowerBound ?? rest.endIndex
                let result = String(rest[..<end]).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                return result.hasPrefix("não informad") ? nil : result
            }
            var date = ""
            var parts: [String] = []
            for (index, line) in lines.enumerated() {
                if line.hasPrefix("Data: "), let found = value(after: "Data: ", in: line) { date = found }
                if line.hasPrefix("Uso: ") {
                    if let dose = value(after: "Posologia: ", in: line) { parts.append(dose) }
                    if lines.indices.contains(index + 1), lines[index + 1].contains(" · ") || !lines[index + 1].contains(":"),
                       !lines[index + 1].hasPrefix("Observação") {
                        parts.append(lines[index + 1])
                    }
                }
                if line.range(of: "^[0-9]+(?:\\.[0-9]+)? \\S+\\. Situação", options: .regularExpression) != nil {
                    parts.append(String(line[..<line.range(of: ". Situação")!.lowerBound]))
                }
                for status in ["Realizado", "A avaliar", "Realização não confirmada"] where line.hasPrefix(status) {
                    parts.append(status)
                }
            }
            if !date.isEmpty { parts.append(PatientWikiFact.ipsDate(date)) }
            return Block(label: String(first[..<colon.lowerBound]), detail: parts.joined(separator: " · "), date: date)
        }
    }
}

/// The IPS export as one icon beside "Reconstruir": approving the current IPS, earlier versions,
/// the wiki export and the terminology credits all live in its menu, out of the reading.
struct PatientIPSExportMenu: View {
    let patient: PatientSummary
    let context: PatientHistoryContext
    let canWrite: Bool
    /// 0 or nil is the current IPS; another number opens that exported version, read only.
    @Binding var selectedVersion: Int?
    var onExportWiki: () -> Void = {}
    @State private var publications: [PatientIPSPublication] = []
    @State private var hasCurrent = false
    @State private var changes: PatientIPSCard.Changes?
    @State private var busy = false
    @State private var issue: String?
    @State private var showingCredits = false
    @State private var refresh = UUID()
    @Environment(\.authenticateDeviceOwner) private var authenticate

    private var reviewer: String { PatientWikiProfessionalIdentity.displayName }

    var body: some View {
        Menu {
            Button("Aprovar e exportar…", systemImage: "checkmark.seal") { approveAndExport() }
                .disabled(!canWrite || busy || !hasCurrent || reviewer.isEmpty)
            if let latest = publications.last {
                Text("Última exportação: versão \(latest.version), \(PatientIPSCard.displayDate(latest.publishedAt))"
                     + " · " + (changes?.text ?? "sem mudanças"))
                Menu("Versões exportadas") {
                    ForEach(publications.reversed(), id: \.version) { item in
                        Button("Versão \(item.version) · \(PatientIPSCard.displayDate(item.publishedAt))") {
                            selectedVersion = item.version
                        }
                    }
                }
            }
            Divider()
            Button("Exportar wiki OKF…", action: onExportWiki)
            Button("Créditos de terminologia…") { showingCredits = true }
        } label: {
            if busy { ProgressView().controlSize(.small) } else {
                Image(systemName: "square.and.arrow.up")
                    .overlay(alignment: .topTrailing) {
                        if (changes?.total ?? 0) > 0 { Circle().fill(.tint).frame(width: 6, height: 6).offset(x: 3, y: -2) }
                    }
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(reviewer.isEmpty ? "Exportar · configure seu nome profissional nos ajustes do Solo para aprovar"
              : "Exportar · a aprovação do IPS acontece ao exportar")
        .task(id: (patient.ips.publication?.sha256 ?? "") + refresh.uuidString) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: PatientClinicalChange.notification).receive(on: RunLoop.main)) { change in
            if PatientClinicalChange.matches(change, patientURL: patient.url) { refresh = UUID() }
        }
        .alert("Exportação do IPS", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
        .sheet(isPresented: $showingCredits) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Créditos de terminologia").font(.title3.weight(.semibold))
                PatientIPSCredits()
                HStack { Spacer(); Button("Fechar") { showingCredits = false }.keyboardShortcut(.cancelAction) }
            }.padding(24).frame(width: 520)
        }
    }

    @MainActor private func load() async {
        let patient = patient, context = context
        let result = await Task.detached { () -> ([PatientIPSPublication], Bool, PatientIPSCard.Changes?) in
            let access = context.authorizationURL.startAccessingSecurityScopedResource()
            defer { if access { context.authorizationURL.stopAccessingSecurityScopedResource() } }
            let publications = PatientIPSInspector().publications(patientURL: patient.url)
            // Reading only: the current IPS follows the wiki and the sources; nothing is written.
            let store = PatientWikiStore()
            guard let saved = try? store.load(for: patient), let summary = saved.summary,
                  let wiki = try? PatientWikiContext.load(context: context, corrections: saved.corrections?.markdown ?? ""),
                  let reviews = try? store.loadReviews(for: wiki.patient).0 else { return (publications, false, nil) }
            let current = reviews.exportable(for: summary, in: wiki)
            return (publications, true, publications.last.map { PatientIPSCard.changes(current: current, since: $0) })
        }.value
        publications = result.0
        hasCurrent = result.1
        changes = result.2
        if let selectedVersion, selectedVersion != 0, !publications.contains(where: { $0.version == selectedVersion }) {
            self.selectedVersion = nil
        }
    }

    /// Chooses the destination first, so cancelling writes nothing; then approves, publishes and copies.
    private func approveAndExport() {
        let since = publications.last.map { latest in
            "Desde a versão \(latest.version): " + (changes?.text ?? "sem mudanças") + ". "
        } ?? ""
        guard let parent = PatientIPSExportFlow.chooseDestination(
            message: since + "Aprovar pede a autenticação deste Mac e registra você como responsável pela nova versão do IPS. A assinatura digital ICP-Brasil ainda não está disponível.")
        else { return }
        busy = true; issue = nil
        let context = context, patient = patient, author = reviewer
        Task { @MainActor in
            defer { busy = false }
            do {
                try await authenticate("Aprovar e exportar o IPS no OpenPEP")
                let publication = try await Task.detached {
                    try PatientIPSActions.approveCurrent(historyContext: context, author: author)
                }.value
                let destination = try PatientIPSExportFlow.copy(publication, patient: patient, context: context, to: parent)
                NSWorkspace.shared.activateFileViewerSelecting([destination])
                selectedVersion = nil
                refresh = UUID()
            } catch { issue = error.localizedDescription }
        }
    }
}

/// An exported IPS version, read only, shown in place of the editable boxes until the professional
/// goes back to the current IPS. Also the only place that warns about a version altered on disk.
struct PatientIPSVersionView: View {
    let patient: PatientSummary
    let context: PatientHistoryContext
    @Binding var selectedVersion: Int?
    @State private var publications: [PatientIPSPublication] = []
    @State private var expanded: String?
    @State private var issue: String?

    private var shown: PatientIPSPublication? {
        guard let selectedVersion, selectedVersion != 0 else { return nil }
        return publications.first { $0.version == selectedVersion }
    }

    private var patientName: String { patient.record?.fullName ?? patient.displayName }

    /// The same icons as the boxes of the current IPS, by section code.
    private static let symbols = ["11450-4": "heart.text.square", "10160-0": "pills", "30954-2": "testtube.2"]

    var body: some View {
        Group {
            if case let .altered(message) = patient.ips {
                Label("O IPS exportado tem alteração detectada fora do aplicativo e não é exibido. " + message,
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding([.horizontal, .top], 24)
            } else if let shown {
                card(PatientIPSCard.make(shown, isLatest: shown.version == publications.last?.version,
                                         patientName: patientName, age: patient.age()), publication: shown)
                    .padding([.horizontal, .top], 24)
            } else {
                // Something must exist for `.task` to run: an empty group never loads.
                Color.clear.frame(height: 0)
            }
        }
        .task(id: (patient.ips.publication?.sha256 ?? "") + String(selectedVersion ?? 0)) {
            let patient = patient, context = context
            publications = await Task.detached {
                let access = context.authorizationURL.startAccessingSecurityScopedResource()
                defer { if access { context.authorizationURL.stopAccessingSecurityScopedResource() } }
                return PatientIPSInspector().publications(patientURL: patient.url)
            }.value
        }
    }

    private func card(_ card: PatientIPSCard, publication: PatientIPSPublication) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(card.versionLine).font(.callout).foregroundStyle(.secondary)
                    if card.isEarlier {
                        Label("Versão anterior · somente leitura", systemImage: "clock.arrow.circlepath")
                            .font(.caption.weight(.medium)).foregroundStyle(.orange)
                    }
                }
                Spacer()
                Button("Exportar cópia", systemImage: "square.and.arrow.up") { export(publication) }
                Button("Voltar ao IPS atual") { selectedVersion = nil }
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("Alergias", systemImage: "allergens").font(.headline)
                if let text = card.allergyText { Text(text) }
                ForEach(card.allergies) { line in lineView(line) }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(card.allergies.isEmpty ? Color.secondary.opacity(0.08) : Color.red.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 8))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), alignment: .top)], alignment: .leading, spacing: 14) {
                ForEach(card.grid) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(group.title, systemImage: Self.symbols[group.id] ?? "list.bullet").font(.headline)
                        if group.lines.isEmpty { Text(group.emptyText).foregroundStyle(.secondary) }
                        ForEach(group.lines) { line in lineView(line) }
                    }.frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            if card.othersSummary != nil {
                HStack(spacing: 6) {
                    Text("Também:").foregroundStyle(.secondary)
                    ForEach(card.others.filter { !$0.lines.isEmpty }) { group in
                        Button("\(group.title.lowercased()) \(group.lines.count)") {
                            expanded = expanded == group.id ? nil : group.id
                        }.buttonStyle(.link)
                    }
                }.font(.callout)
                if let group = card.others.first(where: { $0.id == expanded }) {
                    VStack(alignment: .leading, spacing: 4) { ForEach(group.lines) { line in lineView(line) } }
                }
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
    }

    private func lineView(_ line: PatientIPSCard.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(line.label).fontWeight(.medium)
            if !line.detail.isEmpty { Text(line.detail).foregroundStyle(.secondary) }
        }.font(.callout).textSelection(.enabled)
    }

    private func export(_ publication: PatientIPSPublication) {
        guard let parent = PatientIPSExportFlow.chooseDestination(message: nil) else { return }
        do {
            let destination = try PatientIPSExportFlow.copy(publication, patient: patient, context: context, to: parent)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}

/// The LOINC and UCUM notices the exported IPS requires; shown on request, not in the reading.
struct PatientIPSCredits: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This material contains content from LOINC (http://loinc.org). LOINC is copyright © Regenstrief Institute, Inc. and the Logical Observation Identifiers Names and Codes (LOINC) Committee and is available at no cost under the license at http://loinc.org/license. LOINC® is a registered United States trademark of Regenstrief Institute, Inc.")
            Link("Licença LOINC", destination: URL(string: "https://loinc.org/license")!)
            Link("UCUM — copyright ©1999–2024 Regenstrief Institute, Inc.; licença e ausência de garantias", destination: URL(string: "https://ucum.org/license")!)
        }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
    }
}

enum PatientIPSExportFlow {
    @MainActor static func chooseDestination(message: String?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = message == nil ? "Exportar aqui" : "Aprovar e exportar aqui"
        if let message { panel.message = message }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    static func copy(_ publication: PatientIPSPublication, patient: PatientSummary, context: PatientHistoryContext,
                     to parent: URL) throws -> URL {
        let parentAccess = parent.startAccessingSecurityScopedResource()
        let vaultAccess = context.authorizationURL.startAccessingSecurityScopedResource()
        defer {
            if parentAccess { parent.stopAccessingSecurityScopedResource() }
            if vaultAccess { context.authorizationURL.stopAccessingSecurityScopedResource() }
        }
        return try PatientIPSActions.export(publication, patient: patient, vaultURL: context.vaultURL, to: parent)
    }
}
