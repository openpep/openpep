// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import AVFoundation
import SwiftUI
import OpenPEPDocumentos

enum HomePatientAction: String, Identifiable {
    case startEncounter
    case issueDocument

    var id: String { rawValue }

    var title: String {
        switch self {
        case .startEncounter: "Iniciar atendimento"
        case .issueDocument: "Emitir documento"
        }
    }

    var instruction: String {
        switch self {
        case .startEncounter: "Escolha o paciente do atendimento."
        case .issueDocument: "Escolha o paciente que receberá o documento."
        }
    }

    var confirmationLabel: String {
        switch self {
        case .startEncounter: "Iniciar atendimento"
        case .issueDocument: "Abrir documentos"
        }
    }
}

struct HomeView: View {
    @Binding var searchText: String
    let canWrite: Bool
    let onStartEncounter: () -> Void
    let onOpenAgenda: () -> Void
    let onIssueDocument: () -> Void
    let onSearch: () -> Void
    var voiceOccupied = false
    var onVoice: () -> Void = {}
    var onAssistantSettings: () -> Void = {}
    var doctorProfile: DoctorProfile = DoctorProfileStore.load()

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Text(greeting)
                    .font(.system(size: 32, weight: .medium, design: .serif))
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 8)

                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Pergunte ou peça ao assistente", text: $searchText)
                        .textFieldStyle(.plain)
                        .onSubmit(onSearch)
                    Button("Enviar", systemImage: "arrow.right", action: onSearch)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .help("Pergunte ou peça ao assistente")
                        .disabled(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .searchClearButton($searchText)
                .padding(.horizontal, 16)
                .frame(maxWidth: 650, minHeight: 44)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .contain)
                HomeVoiceButton(occupied: voiceOccupied, onVoice: onVoice, onSettings: onAssistantSettings)
                    .padding(.top, -10)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
                    homeCard("Atender", icon: "stethoscope", enabled: canWrite, action: onStartEncounter)
                    homeCard("Agenda", icon: "calendar", enabled: true, action: onOpenAgenda)
                    homeCard("Emitir documentos", icon: "doc.text", enabled: canWrite, action: onIssueDocument)
                }.frame(maxWidth: 650)

            }
            .frame(maxWidth: 960)
            .padding(.horizontal, 24)
            .padding(.top, 100)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .navigationTitle("Início")
    }
    private var greeting: String {
        let name = doctorProfile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Olá." : "Olá, \(name.trimmingCharacters(in: CharacterSet(charactersIn: ".")))."
    }

    private func homeCard(_ title: String, icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 26, weight: .light)).foregroundStyle(.tint)
                Text(title).font(.callout.weight(.medium)).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity, minHeight: 110).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator.opacity(0.6)))
        .disabled(!enabled)
    }

}

/// What the Home microphone shows and does, in order of precedence.
enum HomeVoiceState: Equatable {
    case assistantOff, preparing, occupied, blocked, needsVoice, ready

    static func resolve(allowsText: Bool, allowsAssistant: Bool, voiceEnabled: Bool,
                        authorization: AVAuthorizationStatus, occupied: Bool, preparing: Bool) -> HomeVoiceState {
        guard allowsText, allowsAssistant else { return .assistantOff }
        if preparing { return .preparing }
        if occupied { return .occupied }
        switch authorization {
        case .denied, .restricted: return .blocked
        case .authorized: return voiceEnabled ? .ready : .needsVoice
        default: return .needsVoice
        }
    }

    var label: String {
        switch self {
        case .assistantOff: "Ativar assistente"
        case .preparing: "Preparando…"
        case .occupied: "Em uso na consulta"
        case .blocked: "Microfone bloqueado"
        case .needsVoice: "Ativar voz"
        case .ready: "Falar com o assistente"
        }
    }
}

/// Same geometry as the consultation "Transcrição" button, but tinted: the
/// solid blue circle means recording a consultation into the vault, while
/// this one is a temporary command with no audio file.
struct HomeVoiceButton: View {
    let occupied: Bool
    let onVoice: () -> Void
    let onSettings: () -> Void
    @AppStorage(AITextSettings.enabledKey) private var allowsText = false
    @AppStorage(AITextSettings.assistantEnabledKey) private var allowsAssistant = false
    @AppStorage(AITextSettings.assistantVoiceEnabledKey) private var voiceEnabled = false
    @State private var authorization = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var preparation = AssistantVoicePreparation()
    @State private var showsDetails = false

    private var state: HomeVoiceState {
        .resolve(allowsText: allowsText, allowsAssistant: allowsAssistant, voiceEnabled: voiceEnabled,
                 authorization: authorization, occupied: occupied, preparing: preparation.isPreparing)
    }
    private var tint: Color {
        switch state {
        case .assistantOff, .occupied: .secondary
        case .blocked: .orange
        case .preparing, .needsVoice, .ready: .accentColor
        }
    }

    var body: some View {
        Button(action: tap) {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(tint.opacity(0.15))
                    Circle().strokeBorder(tint.opacity(0.35))
                    if state == .preparing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: state == .blocked ? "mic.slash" : "mic")
                            .font(.system(size: 24)).foregroundStyle(tint)
                    }
                }
                .frame(width: 56, height: 56)
                .overlay(alignment: .topTrailing) {
                    if state == .ready {
                        Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tint).padding(4)
                            .background(.background, in: Circle())
                            .offset(x: 4, y: -4)
                    }
                }
                Text(state.label).font(.caption).foregroundStyle(tint)
            }
            .padding(8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(state == .occupied)
        .help(state == .occupied ? AssistantVoiceIssue.occupied.localizedDescription : state.label)
        .accessibilityLabel(state.label)
        .popover(isPresented: $showsDetails, arrowEdge: .bottom) { details }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onChange(of: preparation.isPreparing) { refresh() }
        .onChange(of: state) { _, current in if current == .ready { showsDetails = false } }
        .onAppear(perform: refresh)
    }

    private func tap() {
        switch state {
        case .assistantOff: onSettings()
        case .ready: onVoice()
        case .preparing, .needsVoice, .blocked: showsDetails = true
        case .occupied: break
        }
    }
    private func refresh() { authorization = AVCaptureDevice.authorizationStatus(for: .audio) }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state == .blocked {
                Label("Microfone bloqueado para o OpenPEP", systemImage: "mic.slash").font(.headline)
                Text("O macOS não deixa o app perguntar de novo. Libere o OpenPEP em Ajustes do Sistema › Privacidade e Segurança › Microfone.")
                    .foregroundStyle(.secondary)
                Link("Abrir ajustes do microfone", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
            } else {
                Label("Usar o assistente por voz", systemImage: "sparkle").font(.headline)
                Text(AssistantVoicePreparation.consent)
                Text("Cada comando dura até um minuto. Para desligar, use Configurações › Assistência de IA.")
                    .font(.callout).foregroundStyle(.secondary)
                if let message = preparation.message {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    if preparation.isPreparing { ProgressView().controlSize(.small) }
                    Spacer()
                    if preparation.isPreparing {
                        Button("Cancelar") { preparation.cancel() }
                    } else {
                        Button("Agora não") { showsDetails = false }.keyboardShortcut(.cancelAction)
                        Button("Ativar voz e autorizar microfone") { preparation.prepare(listensWithOpenAI: true) }
                            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20).frame(width: 400)
    }
}

private struct HomeActionCard: View {
    let title: String
    let systemImage: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 16) {
                Image(systemName: systemImage)
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 72, height: 72)
                    .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
                Text(title)
                    .font(.title3)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 160)
            .padding(18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.separator.opacity(0.7)))
        .shadow(color: .black.opacity(0.07), radius: 10, y: 4)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.55)
        .accessibilityHint(isEnabled ? "Abre a próxima etapa" : "O prontuário está disponível somente para leitura")
    }
}

struct HomePatientSelectionView: View {
    let action: HomePatientAction
    let patients: [PatientSummary]
    let patientLabel: (PatientSummary) -> String
    let canCreatePatient: Bool
    let onSelect: (PatientSummary) -> Void
    let onCreatePatient: () -> Void
    let onCancel: () -> Void
    @State private var query = ""

    private var filteredPatients: [PatientSummary] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return patients }
        return patients.filter { PatientSearch.matches($0, query: query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(action.title).font(.title2).fontWeight(.semibold)
                    Text(action.instruction).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancelar", action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }

            TextField("Buscar paciente", text: $query).searchClearButton($query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Buscar paciente para \(action.title.lowercased())")

            if filteredPatients.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "Nenhum paciente cadastrado" : "Nenhum paciente encontrado",
                    systemImage: "person.crop.circle.badge.questionmark",
                    description: Text(query.isEmpty ? "Cadastre o primeiro paciente para continuar." : "Tente outro nome ou cadastre um paciente.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredPatients, id: \.patientID) { patient in
                    Button {
                        onSelect(patient)
                    } label: {
                        HStack {
                            Label(patientLabel(patient), systemImage: "person.crop.circle")
                            Spacer()
                            Text(action.confirmationLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(action.confirmationLabel)
                }
                .listStyle(.inset)
            }

            HStack {
                Button("Novo paciente", systemImage: "person.badge.plus", action: onCreatePatient)
                    .disabled(!canCreatePatient)
                Spacer()
            }
        }
        .padding(24)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 420, idealHeight: 540)
    }
}

struct WelcomeView: View {
    let onCreate: () -> Void
    let onOpen: () -> Void
    let onDemo: () -> Void
    let onRestore: () -> Void
    var isGeneratingDemo = false

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Text("OpenPEP · versão alfa").font(.largeTitle.weight(.semibold))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) {
                        welcomeCard("Explorar demonstração", icon: "person.3", action: onDemo).frame(width: 250)
                        welcomeCard("Criar prontuário", icon: "folder.badge.plus", action: onCreate).frame(width: 250)
                        welcomeCard("Abrir prontuário", icon: "folder", action: onOpen).frame(width: 250)
                    }
                    VStack(spacing: 16) {
                        welcomeCard("Explorar demonstração", icon: "person.3", action: onDemo)
                        welcomeCard("Criar prontuário", icon: "folder.badge.plus", action: onCreate)
                        welcomeCard("Abrir prontuário", icon: "folder", action: onOpen)
                    }.frame(maxWidth: 480)
                }
                .disabled(isGeneratingDemo)
                if isGeneratingDemo {
                    ProgressView("Preparando os dez pacientes…")
                } else {
                    Text("A demonstração usa apenas pessoas e histórias fictícias.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Restaurar backup…", action: onRestore).buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 24).padding(.top, 56).padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    private func welcomeCard(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        HomeActionCard(title: title, systemImage: icon, isEnabled: true, action: action)
    }
}

struct NewPatientActionsView: View {
    let patientName: String
    let onStart: () -> Void
    let onSchedule: () -> Void
    let onDocuments: () -> Void
    let onClose: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text(patientName).font(.title2.weight(.semibold))
                Spacer()
                Button("Fechar", systemImage: "xmark", action: onClose)
                    .labelStyle(.iconOnly).buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 16) {
                HomeActionCard(title: "Iniciar atendimento", systemImage: "stethoscope", isEnabled: true, action: onStart)
                HomeActionCard(title: "Realizar agendamento", systemImage: "calendar", isEnabled: true, action: onSchedule)
                HomeActionCard(title: "Enviar documentos", systemImage: "doc.text", isEnabled: true, action: onDocuments)
            }
        }.padding(28).frame(width: 660)
    }
}
