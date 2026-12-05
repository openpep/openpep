// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// Reads the existing wiki without changing the originating screen or its draft: the patient
/// wikis and the vault's concept pages, which link to each other.
struct PatientWikiBrowser: View {
    enum Screen: Equatable {
        case patients
        case patient(String, page: String?)
        case concepts
        case concept(String)
    }

    let vaultURL: URL
    let authorizationURL: URL
    let initialPatientID: String?
    let onClose: () -> Void
    @State private var vault: VaultSummary?
    @State private var screen: Screen
    @State private var history: [Screen] = []
    @State private var catalog: VaultConceptCatalog?
    @State private var query = ""
    @State private var issue: String?
    @Environment(\.patientWikiJobs) private var injectedJobs

    init(vault: VaultSummary, authorizationURL: URL, initialPatientID: String?, onClose: @escaping () -> Void) {
        self.vaultURL = vault.url
        self.authorizationURL = authorizationURL
        self.initialPatientID = initialPatientID
        self.onClose = onClose
        _screen = State(initialValue: Self.start(initialPatientID))
    }

    init(context: PatientHistoryContext, onClose: @escaping () -> Void) {
        vaultURL = context.vaultURL
        authorizationURL = context.authorizationURL
        initialPatientID = context.patientID
        self.onClose = onClose
        _screen = State(initialValue: Self.start(context.patientID))
    }

    private static func start(_ patientID: String?) -> Screen {
        patientID.map { .patient($0, page: nil) } ?? .patients
    }

    private var jobs: PatientWikiJobs { injectedJobs ?? .shared }
    private var patientID: String? {
        if case let .patient(id, _) = screen { id } else { nil }
    }
    private var patient: PatientSummary? { vault?.patients.first { $0.patientID == patientID } }
    private var loadIdentity: String {
        vaultURL.standardizedFileURL.path + "\n" + (initialPatientID ?? "")
    }
    private var matches: [PatientSummary] {
        (vault?.patients ?? []).filter {
            query.isEmpty || $0.displayName.localizedStandardContains(query)
        }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
    private var names: [String: String] {
        Dictionary((vault?.patients ?? []).map { ($0.patientID, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }
    private var subtitle: String {
        switch screen {
        case .patients: "Escolha um paciente"
        case .patient: patient?.displayName ?? "Paciente"
        case .concepts: "Conceitos do prontuário"
        case let .concept(path): catalog?.pages[path]?.header.title ?? "Conceito"
        }
    }

    private func open(_ next: Screen) {
        guard next != screen else { return }
        history.append(screen)
        screen = next
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Wiki", systemImage: "book.closed").font(.title2.bold())
                    Text(subtitle).font(.headline)
                }
                Spacer()
                if !history.isEmpty {
                    Button("Voltar", systemImage: "chevron.left") { screen = history.removeLast() }
                }
                if catalog != nil, screen != .concepts {
                    Button("Conceitos", systemImage: "square.grid.2x2") { open(.concepts) }
                }
                Button("Fechar", action: onClose).keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            content
        }
        .frame(minWidth: 700, idealWidth: 900, minHeight: 600, idealHeight: 800)
        .task(id: loadIdentity) {
            screen = Self.start(initialPatientID)
            history = []
            query = ""
            vault = nil
            issue = nil
            do {
                let url = vaultURL, access = authorizationURL
                let loaded = try await Task.detached {
                    let granted = access.startAccessingSecurityScopedResource()
                    defer { if granted { access.stopAccessingSecurityScopedResource() } }
                    return try VaultReader().open(url)
                }.value
                try Task.checkCancellation()
                vault = loaded
            } catch is CancellationError { }
            catch { issue = error.localizedDescription }
        }
        // The concept pages follow every rebuild; an unreadable tree just hides them.
        .task(id: loadIdentity + "\n\(jobs.conceptRevision)") {
            let url = vaultURL, access = authorizationURL
            let loaded = try? await Task.detached {
                let granted = access.startAccessingSecurityScopedResource()
                defer { if granted { access.stopAccessingSecurityScopedResource() } }
                return try VaultConceptStore().load(vaultURL: url)
            }.value
            if !Task.isCancelled { catalog = loaded }
        }
    }

    @ViewBuilder private var content: some View {
        if let issue {
            ContentUnavailableView("Não foi possível abrir a wiki", systemImage: "exclamationmark.triangle",
                description: Text(issue))
        } else if let vault {
            switch screen {
            case let .patient(id, page):
                if let patient {
                    ScrollView {
                        PatientWikiView(patient: patient,
                            context: PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                vaultURL: vaultURL, authorizationURL: authorizationURL),
                            canWrite: vault.writingAllowed && !patient.isArchived, automaticallyUpdates: true,
                            initialPage: page, concepts: catalog?.concepts(of: id) ?? [],
                            onOpenConcept: { open(.concept($0)) })
                            .id(id + "\n" + (page ?? ""))
                            .padding(20)
                    }
                } else {
                    ContentUnavailableView("Paciente indisponível", systemImage: "person.crop.circle.badge.questionmark")
                }
            case .concepts:
                if let catalog {
                    ScrollView {
                        VaultConceptListView(catalog: catalog) { open(.concept($0)) }.padding(20)
                    }
                } else {
                    ContentUnavailableView("Sem páginas de conceitos", systemImage: "square.grid.2x2",
                        description: Text("Elas aparecem depois da primeira wiki em páginas de um paciente."))
                }
            case let .concept(path):
                if let page = catalog?.pages[path] {
                    ScrollView {
                        VaultConceptPageView(page: page, names: names) { open(.patient($0, page: $1)) }.padding(20)
                    }
                } else {
                    ContentUnavailableView("Conceito indisponível", systemImage: "square.grid.2x2")
                }
            case .patients:
                patientList
            }
        } else {
            ProgressView("Abrindo wiki…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var patientList: some View {
        TextField("Buscar paciente", text: $query).searchClearButton($query)
            .textFieldStyle(.roundedBorder).padding(20)
        List(matches, id: \.patientID) { patient in
            Button { open(.patient(patient.patientID, page: nil)) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(patient.displayName).font(.headline)
                        if let birthDate = patient.record?.birthDate { Text(birthDate).font(.caption).foregroundStyle(.secondary) }
                        if patient.isArchived { Text("Arquivado").font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                }.padding(.vertical, 6).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Abrir wiki de \(patient.displayName)")
        }
        if matches.isEmpty { Text("Nenhum paciente encontrado").foregroundStyle(.secondary).padding() }
    }
}
