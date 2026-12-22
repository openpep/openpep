// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import OpenPEPAssinador
import AVFoundation
import Combine
import SwiftUI
import OpenPEPDocumentos

@MainActor
enum FirstRunSetup {
    static let completedKey = "openpep.first-run.completed.v1"
    static let textModel = AITextSettings.defaultModel
    static let cloudKeys = [AITextSettings.enabledKey, AITextSettings.assistantEnabledKey,
        AITextSettings.assistantVoiceEnabledKey, AITextSettings.assistantVoiceOpenAIEnabledKey, AITextSettings.autoWikiKey,
        AITextSettings.assistantRecordsSearchKey, AITextSettings.assistantWebSearchKey, AITextSettings.assistantLiveConsultationKey,
        AITextSettings.consultationSummaryEnabledKey, AITextSettings.liveTranscriptionEnabledKey]

    /// `backgroundWiki` is the checkbox the doctor saw next to the activation; nil leaves the stored
    /// choice as it is. It stays outside `cloudKeys`, so activating never turns it on by itself.
    static func activateOpenAI(key input: String, backgroundWiki: Bool? = nil, defaults: UserDefaults = .standard,
        store: IntegrationCredentialStore = .init(),
        test: (String, String) async throws -> Void = { key, model in
            _ = try await OpenAITextService().respond(input: "Responda apenas: conexão funcionando.",
                instructions: "Este é um teste sintético de conexão, sem dados de pacientes.", model: model, apiKey: key)
        }) async throws {
        let key = try OpenAIKeyInput.normalized(input)
        let model = defaults.string(forKey: AITextSettings.modelKey) ?? textModel
        try await test(key, model)
        try Task.checkCancellation()
        try store.save(Data(key.utf8), account: OpenAIKeyInput.account)
        for setting in cloudKeys { defaults.set(true, forKey: setting) }
        if let backgroundWiki { defaults.set(backgroundWiki, forKey: AITextSettings.backgroundWikiKey) }
        if defaults.string(forKey: AITextSettings.modelKey) == nil { defaults.set(model, forKey: AITextSettings.modelKey) }
        if defaults.string(forKey: AITextSettings.consultationSummaryModelKey) == nil {
            defaults.set(model, forKey: AITextSettings.consultationSummaryModelKey)
        }
        defaults.set(ConsultationTranscriptionMode.openAILive.rawValue, forKey: ConsultationCaptureSettings.transcriptionModeKey)
        defaults.set(ProgressiveSummaryProvider.openAI.rawValue, forKey: AITextSettings.consultationSummaryProviderKey)
    }

    /// Text model of an OpenAI setup already stored on this Mac, or nil when
    /// no key is stored or the Keychain cannot be read (the setup is offered).
    static func existingOpenAIModel(defaults: UserDefaults = .standard,
                                    store: IntegrationCredentialStore = .init()) -> String? {
        guard (try? store.read(account: OpenAIKeyInput.account)) != nil else { return nil }
        return defaults.string(forKey: AITextSettings.modelKey) ?? AITextSettings.defaultModel
    }

    /// Sends the synthetic connection test with the stored key and model.
    static func testExistingOpenAI(defaults: UserDefaults = .standard,
        store: IntegrationCredentialStore = .init(),
        test: (String, String) async throws -> String = { key, model in
            try await OpenAITextService().respond(input: "Responda apenas: conexão funcionando.",
                instructions: "Este é um teste sintético de conexão, sem dados de pacientes.", model: model, apiKey: key).model
        }) async throws -> String {
        guard let data = try store.read(account: OpenAIKeyInput.account),
              let key = String(data: data, encoding: .utf8) else { throw AITextSettingsIssue.missingKey }
        return try await test(key, defaults.string(forKey: AITextSettings.modelKey) ?? AITextSettings.defaultModel)
    }

    /// Name, CRM/UF and specialty identify the professional on every document.
    static func doctorEssentialsComplete(_ profile: DoctorProfile) -> Bool {
        let name = profile.fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        let specialty = profile.specialty.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !specialty.isEmpty && !profile.registration.isEmpty
            && DoctorProfileInput.crmIssue(profile.registration) == nil
    }

    /// Saves only the essential fields, keeping offices, CPF and signature image.
    static func saveDoctorEssentials(fullName: String, registration: String, specialty: String,
                                     defaults: UserDefaults = .standard) throws {
        var profile = DoctorProfileStore.load(defaults: defaults)
        profile.fullName = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.registration = DoctorProfileInput.crm(registration.trimmingCharacters(in: .whitespacesAndNewlines))
        profile.specialty = specialty.trimmingCharacters(in: .whitespacesAndNewlines)
        try DoctorProfileStore.save(profile, defaults: defaults)
    }

    /// Decision coding stays outside `cloudKeys`: activating OpenAI never turns it on.
    static let decisionKeys = [AITextSettings.decisionCodingKey, AITextSettings.decisionJevKey]

    static func useLocal(defaults: UserDefaults = .standard) {
        for setting in cloudKeys + decisionKeys + [AITextSettings.backgroundWikiKey] { defaults.set(false, forKey: setting) }
        defaults.set(ConsultationTranscriptionMode.appleLive.rawValue, forKey: ConsultationCaptureSettings.transcriptionModeKey)
        defaults.set(ProgressiveSummaryProvider.apple.rawValue, forKey: AITextSettings.consultationSummaryProviderKey)
    }

    static func saveJevKey(_ input: String, store: IntegrationCredentialStore = .init()) throws {
        try store.save(Data(try JevKeyInput.normalized(input).utf8), account: JevKeyInput.account)
    }

    static func jevKeyStored(store: IntegrationCredentialStore = .init()) -> Bool {
        ((try? store.read(account: JevKeyInput.account)) ?? nil) != nil
    }

    /// Removing the key also turns Jev off, so no request is attempted without it.
    static func removeJevKey(defaults: UserDefaults = .standard, store: IntegrationCredentialStore = .init()) throws {
        try store.delete(account: JevKeyInput.account)
        defaults.set(false, forKey: AITextSettings.decisionJevKey)
    }
}

/// Measures microphone level in memory for a few seconds. Nothing is recorded or sent.
@MainActor
final class MicrophoneLevelMeter: ObservableObject {
    @Published private(set) var level: Float = 0
    @Published private(set) var isRunning = false
    @Published private(set) var heardSound = false
    private var engine: AVAudioEngine?
    private var timer: Task<Void, Never>?

    func start(seconds: Double = 5) throws {
        stop()
        heardSound = false
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate.isFinite, format.sampleRate >= 8_000, format.channelCount > 0 else {
            throw MicrophoneLevelIssue.unavailable
        }
        input.installTap(onBus: 0, bufferSize: 2_048, format: format) { @Sendable [weak self] buffer, _ in
            let value = Self.rms(buffer)
            Task { @MainActor in self?.receive(value) }
        }
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw MicrophoneLevelIssue.unavailable
        }
        self.engine = engine
        isRunning = true
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.stop() }
        }
    }

    func stop() {
        timer?.cancel(); timer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop(); engine = nil
        isRunning = false
        level = 0
    }

    private func receive(_ value: Float) {
        guard isRunning else { return }
        level = value
        if value >= Self.soundThreshold { heardSound = true }
    }

    static let soundThreshold: Float = 0.02

    nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let samples = UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength))
        let mean = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        return min(1, mean.squareRoot() * 4)
    }
}

enum MicrophoneLevelIssue: LocalizedError {
    case unavailable
    var errorDescription: String? { "O microfone não pôde ser aberto. Confira a permissão e o dispositivo de entrada do Mac." }
}

/// One screen to check and adjust what the first consultation needs: OpenAI,
/// microphone and the doctor's identification, plus the optional certificate.
struct FirstRunSetupView: View {
    var onFinish: () -> Void
    var onCancel: (() -> Void)?
    @State private var key = ""
    @State private var existingModel: String?
    @State private var reconfigures = false
    @State private var openAIMessage: String?
    @State private var openAIIssue: String?
    @State private var task: Task<Void, Never>?
    @State private var microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var microphoneIssue: String?
    @StateObject private var meter = MicrophoneLevelMeter()
    @State private var fullName = ""
    @State private var registration = ""
    @State private var specialty = ""
    @State private var doctorComplete = false
    @State private var doctorMessage: String?
    @State private var certificates: [String]?
    @State private var certificateIssue: String?
    @State private var checkingCertificates = false
    @AppStorage(AITextSettings.decisionCodingKey) private var decisionCoding = false
    @AppStorage(AITextSettings.decisionJevKey) private var decisionJev = false
    @State private var jevKey = ""
    @State private var jevStored = false
    @State private var decisionMessage: String?
    /// Shown next to the activation: checked for a first activation, the stored choice when the key changes.
    @State private var backgroundWiki = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("OpenPEP · versão alfa").font(.largeTitle.bold())
                    Spacer()
                    if let onCancel { Button("Fechar", action: onCancel).keyboardShortcut(.cancelAction) }
                }
                Text("Configuração rápida").font(.title2.weight(.semibold))
                Text("Confira e teste aqui o que a primeira consulta precisa. Google Meet, SNCR e outros ajustes ficam em Configurações.")
                    .foregroundStyle(.secondary)
                alphaNotice
                openAISection
                decisionSection
                microphoneSection
                doctorSection
                certificateSection
                HStack {
                    Button("Concluir") {
                        meter.stop()
                        UserDefaults.standard.set(true, forKey: FirstRunSetup.completedKey); onFinish()
                    }
                    .buttonStyle(.borderedProminent).disabled(task != nil)
                    if !(existingModel != nil && microphoneAllowed && doctorComplete) {
                        Text("Itens pendentes podem ser ajustados depois em Configurações.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Text("Alfa experimental. Use somente dados de demonstração.").font(.caption).foregroundStyle(.secondary)
            }.padding(32).frame(maxWidth: 680, alignment: .leading).frame(maxWidth: .infinity)
        }
        .onAppear(perform: load)
        .onDisappear { key = ""; jevKey = ""; task?.cancel(); meter.stop() }
    }

    private var alphaNotice: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Label("Versão alfa pré-operacional", systemImage: "exclamationmark.triangle").font(.headline)
                Text("Não use com pacientes reais. O OpenPEP não tem liberação clínica, certificação SBIS ou registro sanitário, e as garantias de segurança ainda estão em discussão.")
                Text("Com a IA ativada, abrir um paciente envia à OpenAI o histórico dele, inclusive o texto de documentos importados, para atualizar o resumo completo; com a atualização em segundo plano, salvar um registro também envia. A transcrição envia o áudio da consulta, e a voz do assistente, o áudio de cada comando. Use apenas os dados de demonstração.")
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func section<Content: View>(_ title: String, done: Bool, optional: Bool = false,
                                         @ViewBuilder content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(title, systemImage: done ? "checkmark.circle.fill" : (optional ? "circle.dashed" : "circle"))
                        .font(.headline)
                        .foregroundStyle(done ? Color.green : Color.primary)
                    Spacer()
                    Text(done ? "Pronto" : (optional ? "Opcional" : "Pendente"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                content()
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title): \(done ? "pronto" : (optional ? "opcional" : "pendente"))")
    }

    @ViewBuilder private var openAISection: some View {
        section("OpenAI", done: existingModel != nil && !reconfigures) {
            if let existingModel, !reconfigures {
                Text("Chave guardada no Chaves deste Mac. Modelo de texto: \(existingModel). Não é preciso criar outra chave.")
                HStack {
                    Button("Testar conexão") { testOpenAI() }.disabled(task != nil)
                    Button("Trocar a chave") { reconfigures = true; openAIMessage = nil; openAIIssue = nil }
                        .disabled(task != nil)
                    if task != nil { ProgressView().controlSize(.small) }
                }
            } else {
                Text("Cole a chave da OpenAI. Vamos testar a conexão e preparar transcrição, resumos, assistente e atualização da história do paciente de uma vez.")
                SecureField("Chave da API OpenAI", text: $key).textFieldStyle(.roundedBorder)
                    .textContentType(.password).disabled(task != nil)
                Text("Ao ativar, você autoriza o envio de áudio durante a transcrição e de texto para os recursos de IA, incluindo atualização automática dos resumos. A API tem cobrança própria. Tudo pode ser ajustado depois em Configurações.")
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("Atualizar resumos em segundo plano", isOn: $backgroundWiki).disabled(task != nil)
                Text("Ao salvar uma nota final, um adendo, uma nota complementar ou um documento importado, o histórico do paciente é enviado à OpenAI para atualizar o resumo completo, mesmo sem o paciente aberto na tela. Com a codificação por modelo de decisão ligada, os rótulos de problemas e procedimentos vão também ao provedor escolhido.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Testar chave e ativar IA") { activate() }
                        .buttonStyle(.borderedProminent).disabled(key.isEmpty || task != nil)
                    if task != nil { ProgressView().controlSize(.small); Button("Cancelar") { task?.cancel() } }
                    if reconfigures, existingModel != nil {
                        Button("Manter a chave atual") { reconfigures = false; key = ""; openAIIssue = nil }
                            .disabled(task != nil)
                    }
                }
                DisclosureGroup("Como conseguir a chave") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Entre no painel da OpenAI, configure a cobrança da API e crie uma chave para o projeto. Copie a chave e cole no campo acima. Ela será guardada no Chaves deste Mac.")
                        Link("Criar chave na OpenAI", destination: URL(string: "https://platform.openai.com/api-keys")!)
                        Link("Configurar cobrança da API", destination: URL(string: "https://platform.openai.com/settings/organization/billing/overview")!)
                        Link("Guia oficial de primeiros passos", destination: URL(string: "https://developers.openai.com/api/docs/quickstart")!)
                    }.padding(.top, 8)
                }
                Button("Usar recursos locais neste Mac") {
                    FirstRunSetup.useLocal(); key = ""; openAIIssue = nil
                    openAIMessage = "Recursos locais ativados. A IA da OpenAI fica desligada."
                }.disabled(task != nil)
                Text("O teste envia somente uma frase de exemplo. Não grava áudio nem verifica todas as permissões de modelos da conta.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let openAIMessage { Text(openAIMessage).foregroundStyle(.secondary) }
            if let openAIIssue { Text(openAIIssue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
    }

    @ViewBuilder private var decisionSection: some View {
        section("Modelo de decisão", done: decisionCoding && (!decisionJev || jevStored), optional: true) {
            Text("Codifica problemas e procedimentos do IPS em SNOMED CT. Só os rótulos vão ao provedor; o código sempre vem do catálogo deste Mac e só é aceito com probabilidade suficiente.")
                .foregroundStyle(.secondary)
            Toggle("Codificar o IPS com modelo de decisão", isOn: $decisionCoding)
                .disabled(existingModel == nil)
            Toggle("Incluir Jev (TypeSafe) no lugar da OpenAI", isOn: $decisionJev)
                .disabled(!decisionCoding)
            if decisionJev {
                if jevStored {
                    HStack {
                        Text("Chave TypeSafe guardada no Chaves deste Mac.")
                        Button("Remover a chave") { removeJevKey() }
                    }
                } else {
                    SecureField("Chave da API TypeSafe", text: $jevKey).textFieldStyle(.roundedBorder)
                        .textContentType(.password)
                    Button("Guardar chave TypeSafe") { saveJevKey() }.disabled(jevKey.isEmpty)
                }
                Text("Com o Jev, os rótulos vão também à TypeSafe, um destinatário separado da OpenAI. A OpenAI continua traduzindo os rótulos para a busca no catálogo.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if existingModel == nil {
                Text("Ative a OpenAI acima para usar o modelo de decisão.").font(.callout).foregroundStyle(.secondary)
            }
            if let decisionMessage { Text(decisionMessage).foregroundStyle(.secondary) }
        }
    }

    private func saveJevKey() {
        do {
            try FirstRunSetup.saveJevKey(jevKey)
            jevKey = ""; jevStored = true; decisionMessage = "Chave TypeSafe guardada."
        } catch { decisionMessage = error.localizedDescription }
    }

    private func removeJevKey() {
        do {
            try FirstRunSetup.removeJevKey()
            jevStored = false; decisionMessage = "Chave TypeSafe removida; o Jev foi desligado."
        } catch { decisionMessage = error.localizedDescription }
    }

    @ViewBuilder private var microphoneSection: some View {
        section("Microfone", done: microphoneAllowed) {
            if microphoneAllowed {
                Text("Microfone autorizado. O teste mede o nível por 5 segundos, em memória; nada é gravado nem enviado.")
                HStack {
                    Button(meter.isRunning ? "Parar" : "Testar microfone") { toggleMeter() }
                    ProgressView(value: Double(meter.level)).frame(maxWidth: 220)
                        .accessibilityLabel("Nível do microfone")
                }
                if meter.heardSound { Label("Som captado", systemImage: "waveform").foregroundStyle(.green) }
                else if meter.isRunning { Text("Fale alguma coisa…").foregroundStyle(.secondary) }
            } else {
                Text("Autorize o microfone para transcrever suas consultas. Este passo não inicia uma gravação.")
                HStack {
                    Button("Autorizar microfone") { requestMicrophone() }.disabled(task != nil)
                    Link("Abrir permissões do microfone", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
            }
            Text("Ao escolher a pasta do prontuário, os áudios ficarão nela, na subpasta recordings.")
                .font(.callout).foregroundStyle(.secondary)
            if let microphoneIssue { Text(microphoneIssue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
    }

    @ViewBuilder private var doctorSection: some View {
        section("Dados do médico", done: doctorComplete) {
            Text("Identificam você nos documentos. Endereço do consultório, RQE, CPF e imagem da assinatura ficam em Configurações › Documentos.")
                .foregroundStyle(.secondary)
            DoctorProfileField("Nome completo", text: $fullName)
            HStack(alignment: .top, spacing: 16) {
                DoctorProfileField("CRM / UF", text: $registration, prompt: "CRM 123456 / RS",
                    formatter: DoctorProfileInput.crm, issue: DoctorProfileInput.crmIssue(registration))
                DoctorProfileField("Especialidade", text: $specialty)
            }
            HStack {
                Button("Salvar dados do médico") { saveDoctor() }
                    .disabled(fullName.isEmpty || registration.isEmpty || specialty.isEmpty
                              || DoctorProfileInput.crmIssue(registration) != nil)
                if let doctorMessage { Text(doctorMessage).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var certificateSection: some View {
        section("Assinatura digital", done: certificates?.isEmpty == false, optional: true) {
            Text("Para assinar documentos, abra o VIDaaS Connect e deixe o certificado disponível neste Mac. O OpenPEP só verifica se há um certificado; não guarda PIN nem senha.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Verificar certificado") { checkCertificates() }.disabled(checkingCertificates)
                if checkingCertificates { ProgressView("Procurando certificados…").controlSize(.small) }
            }
            if let certificates {
                if certificates.isEmpty {
                    if !checkingCertificates {
                        Text("Nenhum certificado disponível agora. Abra o VIDaaS Connect e verifique de novo.")
                    }
                } else {
                    ForEach(certificates, id: \.self) { Label($0, systemImage: "checkmark.seal") }
                }
            }
            if let certificateIssue { Text(certificateIssue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func load() {
        existingModel = FirstRunSetup.existingOpenAIModel()
        if existingModel != nil { backgroundWiki = UserDefaults.standard.bool(forKey: AITextSettings.backgroundWikiKey) }
        jevStored = FirstRunSetup.jevKeyStored()
        let profile = DoctorProfileStore.load()
        fullName = profile.fullName; registration = profile.registration; specialty = profile.specialty
        doctorComplete = FirstRunSetup.doctorEssentialsComplete(profile)
    }

    private func activate() {
        openAIIssue = nil; openAIMessage = nil
        task = Task { @MainActor in
            defer { task = nil }
            do {
                try await FirstRunSetup.activateOpenAI(key: key, backgroundWiki: backgroundWiki)
                key = ""; reconfigures = false
                existingModel = FirstRunSetup.existingOpenAIModel()
                openAIMessage = "Conexão funcionando. IA ativada."
            }
            catch is CancellationError { openAIIssue = "Teste cancelado. Nenhum recurso foi ativado." }
            catch { openAIIssue = error.localizedDescription }
        }
    }

    private func testOpenAI() {
        openAIIssue = nil; openAIMessage = nil
        task = Task { @MainActor in
            defer { task = nil }
            do { openAIMessage = "Conexão funcionando com \(try await FirstRunSetup.testExistingOpenAI())." }
            catch is CancellationError { }
            catch { openAIIssue = error.localizedDescription }
        }
    }

    private func requestMicrophone() {
        task = Task { @MainActor in
            defer { task = nil }
            microphoneAllowed = await AVCaptureDevice.requestAccess(for: .audio)
            microphoneIssue = microphoneAllowed ? nil : "O microfone não foi autorizado. Você pode permitir o acesso nos Ajustes do macOS."
        }
    }

    private func toggleMeter() {
        microphoneIssue = nil
        if meter.isRunning { meter.stop(); return }
        do { try meter.start() } catch { microphoneIssue = error.localizedDescription }
    }

    private func saveDoctor() {
        do {
            try FirstRunSetup.saveDoctorEssentials(fullName: fullName, registration: registration, specialty: specialty)
            load()
            doctorMessage = "Dados salvos."
        } catch {
            doctorMessage = "Não foi possível salvar os dados."
        }
    }

    /// The keychain shows up at once; VIDaaS Connect, when open but not answering, can take half a minute.
    private func checkCertificates() {
        guard !checkingCertificates else { return }
        checkingCertificates = true
        certificateIssue = nil
        certificates = nil
        Task { @MainActor in
            defer { checkingCertificates = false }
            do { try await DocumentCertificate.allIdentities { certificates = $0.map(\.name) } }
            catch { certificates = nil; certificateIssue = error.localizedDescription }
        }
    }
}
