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
    case records
    case ips

    var id: String { rawValue }

    var title: String {
        switch self {
        case .records: "Consultas e documentos"
        case .ips: "IPS · resumo internacional"
        }
    }

    var icon: String {
        switch self {
        case .records: "clock.arrow.circlepath"
        case .ips: "cross.case"
        }
    }
}

/// One page per patient: identification and actions on top, then the records and the IPS,
/// opened in place. It replaces the separate history and wiki sheets.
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
    @State private var question = ""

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
                case .records:
                    PatientHistoryView(context: context, onOpen: onOpenEntry, onClose: {}, onAccept: onAccept,
                        isEmbedded: true, patientRevision: patient, onExportEncounter: onExportEncounter,
                        highlighted: Set(pointedRecords))
                        .id(context.patientID)
                case .ips:
                    PatientWikiView(patient: patient, context: context, canWrite: canWrite, automaticallyUpdates: true,
                                    isEmbedded: true)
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
        .safeAreaInset(edge: .bottom) {
            if let onAsk { askBar(onAsk) }
        }
        .navigationTitle(patient.displayName)
        .task(id: patient.url.standardizedFileURL.path + ipsRefresh.uuidString) {
            let patient = patient, context = context
            let count = try? await Task.detached { try PatientIPSReviewState.pendingCount(patient: patient, context: context) }.value
            ipsPending = count ?? nil
        }
        .onChange(of: patient) { _, _ in ipsRefresh = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: PatientClinicalChange.notification)
            .receive(on: RunLoop.main)) { change in
                if PatientClinicalChange.matches(change, patientURL: patient.url) { ipsRefresh = UUID() }
            }
    }

    private func askBar(_ onAsk: @escaping (String) -> Void) -> some View {
        let send = {
            let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            onAsk(text)
            question = ""
        }
        // An opaque band: the records scroll under it without showing through.
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                TextField("Pergunte ao assistente sobre \(patient.displayName)…", text: $question)
                    .textFieldStyle(.plain)
                    .onSubmit(send)
                Button("Perguntar", action: send)
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private func sectionSubtitle(_ item: PatientPageSection) -> some View {
        switch item {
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
                    VStack(alignment: .leading, spacing: 3) {
                        Label(item.title, systemImage: item.icon).font(.headline)
                        sectionSubtitle(item).font(.caption)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minWidth: 230, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isSelected ? 2 : 1))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}
