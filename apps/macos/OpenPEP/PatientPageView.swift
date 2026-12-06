// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Combine
import SwiftUI

/// The records an assistant answer about this patient cited; the page outlines them and scrolls
/// to the first. Each answer is a new pointer, even when it cites the same records.
struct PatientPagePointer: Equatable, Sendable {
    let patientID: String
    let recordIDs: [String]
    let answerID = UUID()

    /// The records cited by an answer, in the list's order: newest first.
    static func cited(by answer: PatientAIAnswer, patientID: String) -> Self? {
        let ids = answer.citedSourceNumbers.sorted().map { answer.entries[$0 - 1] }
            .sorted { $0.timestamp > $1.timestamp }.map(\.id)
        return ids.isEmpty ? nil : Self(patientID: patientID, recordIDs: ids)
    }
}

enum PatientPageSection: String, CaseIterable, Identifiable, Sendable {
    case summary
    case records
    case ips

    var id: String { rawValue }

    var title: String {
        switch self {
        case .summary: "Resumo completo"
        case .records: "Consultas e documentos"
        case .ips: "IPS · resumo internacional"
        }
    }

    var icon: String {
        switch self {
        case .summary: "book"
        case .records: "clock.arrow.circlepath"
        case .ips: "cross.case"
        }
    }
}

/// What the patient page knows of the full summary before opening it.
struct PatientSummaryAvailability: Equatable, Sendable {
    /// Subject pages besides the overview and the index; zero for a single-page summary.
    let subjects: Int
    let notes: Int

    /// Whether a full summary was ever written, as pages or as the older single narrative.
    static func load(patient: PatientSummary, context: PatientHistoryContext) -> Self? {
        let granted = context.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
        guard let saved = try? PatientWikiStore().load(for: patient), saved.summary != nil else { return nil }
        let subjects = saved.pages?.filter { $0.path != PatientWikiPagePath.index && $0.path != PatientWikiPagePath.summary }.count ?? 0
        return Self(subjects: subjects, notes: patient.complementaryNotes.count)
    }

    /// A cheap check for the tab to open: summary.md exists, whatever its state.
    static func exists(patient: PatientSummary, authorizationURL: URL) -> Bool {
        let granted = authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { authorizationURL.stopAccessingSecurityScopedResource() } }
        let url = patient.url.appending(path: "wiki", directoryHint: .isDirectory)
            .appending(path: PatientWikiPagePath.summary, directoryHint: .notDirectory)
        return FileManager.default.fileExists(atPath: url.path)
    }

    var subtitle: String {
        var parts = [subjects == 0 ? "Narrativa e fontes" : "\(subjects) \(subjects == 1 ? "assunto" : "assuntos")"]
        if notes > 0 { parts.append("\(notes) \(notes == 1 ? "nota complementar" : "notas complementares")") }
        return parts.joined(separator: " · ")
    }
}

/// The condition list opened over the patient page, on one condition or on all of them.
struct PatientConditionBrowsing: Identifiable {
    let id = UUID()
    let screen: PatientWikiBrowser.Screen
}

/// One page per patient: identification and actions on top, then the full summary, the records
/// and the IPS, opened in place. It replaces the separate history and wiki sheets.
struct PatientPageView<Actions: View>: View {
    let patient: PatientSummary
    let context: PatientHistoryContext
    let canWrite: Bool
    @Binding var section: PatientPageSection
    var onEdit: (() -> Void)? = nil
    var onBack: (() -> Void)? = nil
    let onOpenEntry: (PatientHistoryEntry) -> Void
    var onAccept: ((PatientAIAnswer, String) throws -> Void)? = nil
    var onExportEncounter: ((String) -> Void)? = nil
    var pointer: PatientPagePointer? = nil
    /// Sends a question to the window's assistant, the same session as ⌘J.
    var onAsk: ((String) -> Void)? = nil
    @ViewBuilder let actions: () -> Actions
    @State private var copiedCPF = false
    @State private var ipsPending: Int?
    @State private var ipsRefresh = UUID()
    @State private var summaryAvailability: PatientSummaryAvailability?
    @State private var summaryChecked = false
    @State private var catalog: VaultConceptCatalog?
    @State private var conditionBrowsing: PatientConditionBrowsing?
    @Environment(\.patientWikiJobs) private var injectedJobs

    private var jobs: PatientWikiJobs { injectedJobs ?? .shared }

    private var pointedRecords: [String] {
        pointer?.patientID == patient.patientID ? pointer?.recordIDs ?? [] : []
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let onBack {
                    Button(action: onBack) { Label("Pacientes", systemImage: "chevron.left") }
                        .buttonStyle(.borderless)
                        .help("Voltar à lista de pacientes")
                        .padding(.horizontal, 24)
                        .padding(.top, 16)
                }
                header.padding(.horizontal, 24).padding(.vertical, onBack == nil ? 24 : 12)
                PatientOverviewView(patient: patient, context: context, canWrite: canWrite)
                    .id(context.patientID)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 22)
                sectionPicker.padding(.horizontal, 24)
                Divider().padding(.top, 18)
                switch section {
                case .summary:
                    // Opening the tab does not start an update: that stays with the IPS tab and the switches.
                    PatientWikiView(patient: patient, context: context, canWrite: canWrite, automaticallyUpdates: false,
                                    isEmbedded: true, part: .summary,
                                    concepts: catalog?.concepts(of: patient.patientID) ?? [],
                                    onOpenConcept: { conditionBrowsing = PatientConditionBrowsing(screen: .concept($0)) })
                        .id(context.patientID)
                        .padding(24)
                case .records:
                    PatientHistoryView(context: context, onOpen: onOpenEntry, onClose: {}, onAccept: onAccept,
                        isEmbedded: true, patientRevision: patient, onExportEncounter: onExportEncounter,
                        highlighted: Set(pointedRecords), onAsk: onAsk)
                        .id(context.patientID)
                case .ips:
                    // The published version first; the review of AI proposals follows.
                    PatientIPSCardView(patient: patient, context: context, canWrite: canWrite)
                        .id(context.patientID)
                        .padding([.horizontal, .top], 24)
                    PatientWikiView(patient: patient, context: context, canWrite: canWrite, automaticallyUpdates: true,
                                    isEmbedded: true, part: .ips)
                        .id(context.patientID)
                        .padding(24)
                }
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: pointer) { _, _ in
            guard let first = pointedRecords.first else { return }
            section = .records
            Task { @MainActor in
                // Let the records load and lay out before scrolling to the cited one.
                try? await Task.sleep(for: .milliseconds(450))
                withAnimation { proxy.scrollTo(first, anchor: .center) }
            }
        }
        }
        .navigationTitle(patient.displayName)
        .task(id: patient.url.standardizedFileURL.path + ipsRefresh.uuidString) {
            let patient = patient, context = context
            let count = try? await Task.detached { try PatientIPSReviewState.pendingCount(patient: patient, context: context) }.value
            ipsPending = count ?? nil
            summaryAvailability = await Task.detached { PatientSummaryAvailability.load(patient: patient, context: context) }.value
            summaryChecked = true
        }
        // The condition lists follow every rebuild of the summaries; an unreadable tree just hides them.
        .task(id: context.vaultURL.standardizedFileURL.path + "\n\(jobs.conceptRevision)") {
            let url = context.vaultURL, access = context.authorizationURL
            let loaded = try? await Task.detached {
                let granted = access.startAccessingSecurityScopedResource()
                defer { if granted { access.stopAccessingSecurityScopedResource() } }
                return try VaultConceptStore().load(vaultURL: url)
            }.value
            if !Task.isCancelled { catalog = loaded }
        }
        .sheet(item: $conditionBrowsing) { browsing in
            PatientWikiBrowser(context: context, start: browsing.screen) { conditionBrowsing = nil }
        }
        .onChange(of: patient) { _, _ in ipsRefresh = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: PatientClinicalChange.notification)
            .receive(on: RunLoop.main)) { change in
                if PatientClinicalChange.matches(change, patientURL: patient.url) { ipsRefresh = UUID() }
            }
    }

    @ViewBuilder private func sectionSubtitle(_ item: PatientPageSection) -> some View {
        switch item {
        case .summary:
            Text(summaryAvailability?.subtitle ?? (summaryChecked ? "Aparece depois da primeira atualização" : " "))
                .foregroundStyle(.secondary)
        case .records:
            Text("Consultas, transcrições e documentos").foregroundStyle(.secondary)
        case .ips:
            if let ipsPending, ipsPending > 0 {
                Text("\(ipsPending) \(ipsPending == 1 ? "item" : "itens") a revisar").foregroundStyle(.orange)
            } else if ipsPending == 0 {
                Text("IPS revisado").foregroundStyle(.secondary)
            } else {
                Text("Problemas, medicamentos, alergias e exames").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Identification

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 18) {
                avatar
                identity
                Spacer(minLength: 16)
                actionRow
            }
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 18) { avatar; identity }
                actionRow
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 10) { actions() }
    }

    nonisolated static func initials(of name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        let letters = [words.first, words.count > 1 ? words.last : nil].compactMap { $0?.first }
        return String(letters).uppercased()
    }

    private var avatar: some View {
        Circle()
            .fill(Color.secondary.opacity(0.22))
            .overlay(Text(Self.initials(of: patient.displayName)).font(.system(size: 26, weight: .semibold)))
            .overlay(Circle().stroke(.separator))
            .frame(width: 72, height: 72)
            .accessibilityHidden(true)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(patient.displayName)
                    .font(.largeTitle.weight(.bold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let onEdit {
                    Button(action: onEdit) { Image(systemName: "pencil") }
                        .buttonStyle(.borderless)
                        .font(.title3)
                        .help("Editar cadastro")
                        .accessibilityLabel("Editar cadastro")
                }
            }
            if patient.isArchived {
                Text("Arquivado").font(.callout).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { details }
                VStack(alignment: .leading, spacing: 8) { details }
            }
            .font(.callout)
        }
    }

    @ViewBuilder private var details: some View {
        Text(ageAndBirth).foregroundStyle(.secondary).fixedSize()
        cpf
        ForEach(patient.record?.contacts ?? []) { contact in
            contactView(contact)
        }
    }

    private var ageAndBirth: String {
        let birth = PatientDateText.displayValue(fromStorage: patient.record?.birthDate)
        let age = patient.age().map(PatientAge.label(for:))
        let parts = [age, birth.isEmpty ? nil : birth].compactMap { $0 }
        return parts.isEmpty ? "Nascimento não informado" : parts.joined(separator: " · ")
    }

    @ViewBuilder private var cpf: some View {
        if let value = patient.record?.identifiers.first(where: { $0.type == .cpf })?.value {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                copiedCPF = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    copiedCPF = false
                }
            } label: {
                Label(copiedCPF ? "CPF copiado" : "CPF \(value)",
                      systemImage: copiedCPF ? "checkmark" : "doc.on.doc")
                    .fixedSize()
            }
            .buttonStyle(.borderless)
            .help("Copiar CPF")
            .accessibilityLabel("Copiar CPF \(value)")
        } else {
            Text("CPF não informado").foregroundStyle(.secondary).fixedSize()
        }
    }

    @ViewBuilder private func contactView(_ contact: PatientContact) -> some View {
        switch contact.type {
        case .phone:
            if let url = WhatsAppShare.chatURL(for: contact) {
                Link(destination: url) {
                    Label("WhatsApp \(contact.value)", systemImage: "message").fixedSize()
                }
                .help("Abrir conversa no WhatsApp; nenhuma mensagem é enviada")
            } else {
                Label(contact.value, systemImage: "phone").foregroundStyle(.secondary).fixedSize()
                    .help("Sem código do país: cadastre com +55 para abrir no WhatsApp")
            }
        case .email:
            if let url = URL(string: "mailto:" + contact.value) {
                Link(destination: url) { Label(contact.value, systemImage: "envelope").fixedSize() }
            }
        }
    }

    // MARK: Sections

    private var sectionPicker: some View {
        HStack(spacing: 10) {
            ForEach(PatientPageSection.allCases) { item in
                let isSelected = section == item
                Button { section = item } label: {
                    // Three tabs share the width and wrap their text, so a narrow window with the
                    // assistant open does not push the page past its edge.
                    VStack(alignment: .leading, spacing: 3) {
                        Label(item.title, systemImage: item.icon).font(.headline)
                        sectionSubtitle(item).font(.caption)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 300, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isSelected ? 2 : 1))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
