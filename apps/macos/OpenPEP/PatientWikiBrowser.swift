// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// Reads the existing full summaries without changing the originating screen or its draft: each
/// patient's summary (the wiki on disk) and the conditions shared between patients (the vault's
/// concept pages), which link to each other.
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
    let initialScreen: Screen
    let onClose: () -> Void
    @State private var vault: VaultSummary?
    @State private var screen: Screen
    @State private var history: [Screen] = []
    @State private var catalog: VaultConceptCatalog?
    @State private var query = ""
    @State private var issue: String?
    @State private var catalogReload = 0
    @State private var confirmingSynthesis: String?
    @State private var writingSynthesis = false
    @State private var synthesisIssue: String?
    @AppStorage(AITextSettings.enabledKey) private var allowsText = false
    @Environment(\.patientWikiJobs) private var injectedJobs

    init(vault: VaultSummary, authorizationURL: URL, initialPatientID: String?, onClose: @escaping () -> Void) {
        self.vaultURL = vault.url
        self.authorizationURL = authorizationURL
        self.initialPatientID = initialPatientID
        initialScreen = Self.start(initialPatientID)
        self.onClose = onClose
        _screen = State(initialValue: initialScreen)
    }

    /// Opens on `start`, as on one condition from a patient's summary, or on that patient.
    init(context: PatientHistoryContext, start: Screen? = nil, onClose: @escaping () -> Void) {
        vaultURL = context.vaultURL
        authorizationURL = context.authorizationURL
        initialPatientID = context.patientID
        initialScreen = start ?? Self.start(context.patientID)
        self.onClose = onClose
        _screen = State(initialValue: initialScreen)
    }

    /// Opens on `start`, as on every condition from the patient list.
    init(vault: VaultSummary, authorizationURL: URL, start: Screen, onClose: @escaping () -> Void) {
        vaultURL = vault.url
        self.authorizationURL = authorizationURL
        initialPatientID = nil
        initialScreen = start
        self.onClose = onClose
        _screen = State(initialValue: start)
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
        case .concepts: "Por condição"
        case let .concept(path): catalog?.pages[path]?.header.title ?? "Condição"
        }
    }

    private func open(_ next: Screen) {
        guard next != screen else { return }
        history.append(screen)
        screen = next
    }

    private var title: String {
        switch screen {
        case .patients, .patient: "Resumo completo"
        case .concepts, .concept: "Outros pacientes"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label(title, systemImage: "book").font(.title2.bold())
                    Text(subtitle).font(.headline)
                }
                Spacer()
                if !history.isEmpty {
                    Button("Voltar", systemImage: "chevron.left") { screen = history.removeLast() }
                }
                if catalog != nil, screen != .concepts {
                    Button("Por condição", systemImage: "square.grid.2x2") { open(.concepts) }
                }
                Button("Fechar", action: onClose).keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            content
        }
        .frame(minWidth: 700, idealWidth: 900, minHeight: 600, idealHeight: 800)
        .task(id: loadIdentity) {
            screen = initialScreen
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
        .task(id: loadIdentity + "\n\(jobs.conceptRevision)-\(catalogReload)") {
            let url = vaultURL, access = authorizationURL
            let loaded = try? await Task.detached {
                let granted = access.startAccessingSecurityScopedResource()
                defer { if granted { access.stopAccessingSecurityScopedResource() } }
                return try VaultConceptStore().load(vaultURL: url)
            }.value
            if !Task.isCancelled { catalog = loaded }
        }
        .alert("Escrever síntese com IA?", isPresented: Binding(get: { confirmingSynthesis != nil },
                                                                 set: { if !$0 { confirmingSynthesis = nil } }),
               presenting: confirmingSynthesis) { path in
            Button("Enviar e escrever") { writeSynthesis(path) }
            Button("Cancelar", role: .cancel) {}
        } message: { path in
            Text(Self.synthesisConfirmation(patients: (catalog?.pages[path]?.header.backlinks ?? [])
                .map { (names[$0.patientID] ?? $0.patientID, $0.page == PatientWikiPagePath.summary) }))
        }
    }

    /// Names every patient whose page goes out, before anything is sent, and says when the whole
    /// narrative goes instead of a page about the concept.
    static func synthesisConfirmation(patients: [(name: String, summary: Bool)]) -> String {
        "Será enviada à OpenAI, o provedor de IA de texto já ativado, a página do resumo completo de cada um destes "
            + "pacientes sobre a condição; quem não tem página própria envia a visão geral do resumo: "
            + patients.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { $0.name + ($0.summary ? " (resumo)" : "") }.joined(separator: ", ")
            + ". O aplicativo não acrescenta nomes nem identificadores, mas o texto das páginas vai como foi escrito "
            + "e pode conter dados do paciente. A síntese fica na página da condição, separada da lista de pacientes "
            + "calculada pelo aplicativo."
    }

    private func writeSynthesis(_ path: String) {
        guard let page = catalog?.pages[path], !writingSynthesis, allowsText else { return }
        writingSynthesis = true
        synthesisIssue = nil
        let vaultURL = vaultURL, authorizationURL = authorizationURL
        Task { @MainActor in
            defer {
                writingSynthesis = false
                catalogReload += 1
            }
            do {
                try await VaultConceptSynthesizer.run(page: page, vaultURL: vaultURL, authorizationURL: authorizationURL,
                                                      requester: PatientWikiUpdater.configuredRequester)
            } catch {
                synthesisIssue = "A síntese não foi escrita. " + error.localizedDescription
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let issue {
            ContentUnavailableView("Não foi possível abrir o resumo", systemImage: "exclamationmark.triangle",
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
                            isEmbedded: true, part: .summary, initialPage: page, concepts: catalog?.concepts(of: id) ?? [],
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
                        if let conceptIssue = jobs.conceptIssue {
                            Text(conceptIssue).font(.caption).foregroundStyle(.secondary).padding([.top, .horizontal], 20)
                        }
                        VaultConceptListView(catalog: catalog) { open(.concept($0)) }.padding(20)
                    }
                } else {
                    ContentUnavailableView("Nenhuma condição ainda", systemImage: "square.grid.2x2",
                        description: Text("A lista aparece depois do primeiro resumo completo de um paciente."))
                }
            case let .concept(path):
                if let page = catalog?.pages[path] {
                    ScrollView {
                        VaultConceptPageView(page: page, names: names, outdated: catalog?.outdatedSyntheses[path] ?? [],
                            canWriteSynthesis: allowsText && vault.writingAllowed, writingSynthesis: writingSynthesis,
                            synthesisIssue: synthesisIssue, onWriteSynthesis: { confirmingSynthesis = path }) {
                            open(.patient($0, page: $1))
                        }.padding(20)
                    }
                } else {
                    ContentUnavailableView("Condição indisponível", systemImage: "square.grid.2x2")
                }
            case .patients:
                patientList
            }
        } else {
            ProgressView("Abrindo resumo…").frame(maxWidth: .infinity, maxHeight: .infinity)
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
            }.buttonStyle(.plain).accessibilityLabel("Abrir resumo completo de \(patient.displayName)")
        }
        if matches.isEmpty { Text("Nenhum paciente encontrado").foregroundStyle(.secondary).padding() }
    }
}
