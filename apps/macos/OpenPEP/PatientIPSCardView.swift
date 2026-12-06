// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Combine
import SwiftUI

/// What the compact card shows for one published version. Everything comes from the stored
/// document, never from the wiki, and only in plain clinical Portuguese.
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

    static func pendingText(_ count: Int) -> String {
        count == 1 ? "1 mudança a publicar" : "\(count) mudanças a publicar"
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
        let bundle = (try? JSONSerialization.jsonObject(with: publication.data)) as? [String: Any] ?? [:]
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
            versionLine: "IPS versão \(publication.version) · publicado em \(displayDate(publication.publishedAt))"
                + " · validado por \(publication.publishedBy)",
            isEarlier: !isLatest, allergyText: allergyText, allergies: allergies,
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

/// The compact card of the published IPS on the patient page. It reads the stored versions;
/// publishing uses the same authenticated action as the publication sheet.
struct PatientIPSCardView: View {
    let patient: PatientSummary
    let context: PatientHistoryContext
    let canWrite: Bool
    @State private var publications: [PatientIPSPublication] = []
    @State private var selectedVersion: Int?
    @State private var pending = 0
    @State private var expanded: String?
    @State private var busy = false
    @State private var issue: String?
    @State private var refresh = UUID()
    @Environment(\.authenticateDeviceOwner) private var authenticate

    private var shown: PatientIPSPublication? {
        publications.first { $0.version == selectedVersion } ?? publications.last
    }

    var body: some View {
        Group {
            if case let .altered(message) = patient.ips {
                Label("O IPS publicado tem alteração detectada fora do aplicativo e não é exibido. " + message,
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let shown {
                card(PatientIPSCard.make(shown, isLatest: shown.version == publications.last?.version,
                                         patientName: patient.record?.fullName ?? patient.displayName, age: patient.age()),
                     publication: shown)
            }
        }
        .task(id: (patient.ips.publication?.sha256 ?? "") + refresh.uuidString) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: PatientClinicalChange.notification).receive(on: RunLoop.main)) { change in
            if PatientClinicalChange.matches(change, patientURL: patient.url) { refresh = UUID() }
        }
    }

    private func card(_ card: PatientIPSCard, publication: PatientIPSPublication) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(card.title).font(.title3.weight(.semibold))
                    Text(card.versionLine).font(.callout).foregroundStyle(.secondary)
                    if card.isEarlier {
                        Label("Versão anterior · somente leitura", systemImage: "clock.arrow.circlepath")
                            .font(.caption.weight(.medium)).foregroundStyle(.orange)
                    }
                }
                Spacer()
                if publications.count > 1 {
                    Picker("Versão", selection: Binding(get: { shown?.version ?? 0 }, set: { selectedVersion = $0 })) {
                        ForEach(publications.reversed(), id: \.version) { item in
                            Text("Versão \(item.version) · \(PatientIPSCard.displayDate(item.publishedAt))").tag(item.version)
                        }
                    }.fixedSize()
                }
                Button("Exportar") { export(publication) }.disabled(busy)
            }
            if pending > 0 && !card.isEarlier {
                HStack {
                    Text(PatientIPSCard.pendingText(pending)).font(.callout).foregroundStyle(.orange)
                    Button("Publicar versão do IPS", systemImage: "checkmark.seal") { publish() }
                        .disabled(!canWrite || busy || PatientWikiProfessionalIdentity.displayName.isEmpty)
                    if busy { ProgressView().controlSize(.small) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("Alergias", systemImage: "allergens").font(.headline)
                if let text = card.allergyText { Text(text) }
                ForEach(card.allergies) { line in lineView(line) }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), alignment: .top)], alignment: .leading, spacing: 14) {
                ForEach(card.grid) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.title).font(.headline)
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

    @MainActor private func load() async {
        let patient = patient, context = context
        let result = await Task.detached { () -> ([PatientIPSPublication], Int) in
            let access = context.authorizationURL.startAccessingSecurityScopedResource()
            defer { if access { context.authorizationURL.stopAccessingSecurityScopedResource() } }
            let publications = PatientIPSInspector().publications(patientURL: patient.url)
            guard let latest = publications.last else { return ([], 0) }
            let pending: Int = (try? { () throws -> Int in
                let store = PatientWikiStore()
                let saved = try store.load(for: patient)
                let wiki = try PatientWikiContext.load(context: context, corrections: saved.corrections?.markdown ?? "")
                let reviews = try store.loadReviews(for: wiki.patient).0
                guard PatientIPSArtifact.hasUnpublishedChanges(latest, context: wiki, reviews: reviews) else { return 0 }
                let current = Set(PatientWikiExport.publishableFacts(context: wiki, reviews: reviews).map(\.id))
                let published = Set(latest.items.compactMap(\.itemKey))
                return max(1, current.symmetricDifference(published).count)
            }()) ?? 0
            return (publications, pending)
        }.value
        publications = result.0
        pending = result.1
        if let selectedVersion, !publications.contains(where: { $0.version == selectedVersion }) { self.selectedVersion = nil }
    }

    private func publish() {
        busy = true; issue = nil
        let context = context, author = PatientWikiProfessionalIdentity.displayName
        Task { @MainActor in
            defer { busy = false }
            do {
                try await authenticate("Publicar versão do IPS no OpenPEP")
                let publication = try await Task.detached { try PatientIPSActions.publish(historyContext: context, author: author) }.value
                selectedVersion = nil
                issue = "IPS publicado: versão \(publication.version)."
                refresh = UUID()
            } catch { issue = error.localizedDescription }
        }
    }

    private func export(_ publication: PatientIPSPublication) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Escolher destino"
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let parentAccess = parent.startAccessingSecurityScopedResource()
        let vaultAccess = context.authorizationURL.startAccessingSecurityScopedResource()
        defer {
            if parentAccess { parent.stopAccessingSecurityScopedResource() }
            if vaultAccess { context.authorizationURL.stopAccessingSecurityScopedResource() }
        }
        do {
            let destination = try PatientIPSActions.export(publication, patient: patient, vaultURL: context.vaultURL, to: parent)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            issue = "Versão \(publication.version) exportada."
        } catch { issue = error.localizedDescription }
    }
}
