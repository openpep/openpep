// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Preferences contain no credential or patient content.
enum AITextSettings {
    static let enabledKey = "openpep.ai.openai.text-enabled"
    static let assistantVoiceEnabledKey = "openpep.ai.assistant.voice-enabled"
    /// Consent to send the audio of voice commands to OpenAI. Separate from
    /// the consultation audio consent and off until the doctor turns it on.
    static let assistantVoiceOpenAIEnabledKey = "openpep.ai.assistant.voice-openai-enabled"
    static let assistantEnabledKey = "openpep.ai.openai.assistant-enabled"
    /// Questions about many patients. On unless the doctor turns it off (alpha decision).
    static let assistantRecordsSearchKey = "openpep.ai.openai.assistant-records-search"
    static func assistantRecordsSearchEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: assistantRecordsSearchKey) as? Bool ?? true
    }
    static let assistantWebSearchKey = "openpep.ai.openai.assistant-web-search"
    /// On by default in the alpha; the toggle in Settings says what is sent.
    static func assistantWebSearchEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: assistantWebSearchKey) as? Bool ?? true
    }
    static let assistantLiveConsultationKey = "openpep.ai.openai.assistant-live-consultation"
    /// On by default in the alpha; the toggle in Settings says what is sent.
    static func assistantLiveConsultationEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: assistantLiveConsultationKey) as? Bool ?? true
    }
    static let autoWikiKey = "openpep.ai.openai.auto-wiki"
    /// Updates the wiki after a final note, addendum, complementary note or imported document is
    /// saved, without the wiki screen open. A separate consent: off unless the doctor turns it on,
    /// and it never runs with text processing off.
    static let backgroundWikiKey = "openpep.ai.openai.background-wiki"
    static func backgroundWikiEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey) && defaults.bool(forKey: backgroundWikiKey)
    }
    static let modelKey = "openpep.ai.openai.text-model"
    static let defaultModel = "gpt-6.2-sol-healthcare"
    static let consultationSummaryEnabledKey = "openpep.ai.openai.consultation-summary-enabled"
    static let consultationSummaryProviderKey = "openpep.ai.consultation-summary-provider"
    static let consultationSummaryModelKey = "openpep.ai.openai.consultation-summary-model"
    static let defaultConsultationSummaryProvider = "openai"
    static let defaultConsultationSummaryModel = defaultModel
    static let liveTranscriptionEnabledKey = "openpep.ai.openai.live-transcription-enabled"
    static let liveTranscriptionModelKey = "openpep.ai.openai.live-transcription-model"
    static let defaultLiveTranscriptionModel = "gpt-live-transcribe"

    @MainActor
    static func configuredRequest(input: String, instructions: String,
                                  responseFormat: OpenAITextResponseFormat? = nil, webSearch: Bool = false,
                                  onText progress: OpenAITextService.Progress? = nil) async throws -> OpenAITextResult {
        guard UserDefaults.standard.bool(forKey: enabledKey) else {
            throw AITextSettingsIssue.disabled
        }
        let model = UserDefaults.standard.string(forKey: modelKey) ?? defaultModel
        guard let data = try IntegrationCredentialStore().read(account: OpenAIKeyInput.account),
              let key = String(data: data, encoding: .utf8) else {
            throw AITextSettingsIssue.missingKey
        }
        try Task.checkCancellation()
        let result = try await OpenAITextService().respond(input: input, instructions: instructions,
                                                        model: model, apiKey: key, responseFormat: responseFormat,
                                                        webSearch: webSearch, onText: progress)
        try Task.checkCancellation()
        guard UserDefaults.standard.bool(forKey: enabledKey),
              (UserDefaults.standard.string(forKey: modelKey) ?? defaultModel) == model else {
            throw AITextSettingsIssue.changed
        }
        return result
    }

    /// The same consent, model and key as `configuredRequest`, for a request whose model reads with tools.
    @MainActor
    static func configuredToolRequest(input: String, instructions: String, tools: [OpenAITextTool],
                                      limits: OpenAIToolLoopLimits, history: [OpenAIConversationTurn] = [],
                                      onToolCall progress: OpenAITextService.ToolProgress? = nil) async throws -> OpenAIToolLoopResult {
        guard UserDefaults.standard.bool(forKey: enabledKey) else {
            throw AITextSettingsIssue.disabled
        }
        let model = UserDefaults.standard.string(forKey: modelKey) ?? defaultModel
        guard let data = try IntegrationCredentialStore().read(account: OpenAIKeyInput.account),
              let key = String(data: data, encoding: .utf8) else {
            throw AITextSettingsIssue.missingKey
        }
        try Task.checkCancellation()
        let result = try await OpenAITextService().respondWithTools(input: input, instructions: instructions,
            model: model, apiKey: key, tools: tools, history: history, limits: limits, onToolCall: progress)
        try Task.checkCancellation()
        guard UserDefaults.standard.bool(forKey: enabledKey),
              (UserDefaults.standard.string(forKey: modelKey) ?? defaultModel) == model else {
            throw AITextSettingsIssue.changed
        }
        return result
    }

    @MainActor
    static func configuredConsultationSummaryRequest(
        input: String,
        instructions: String,
        model expectedModel: String? = nil,
        responseFormat: OpenAITextResponseFormat? = nil
    ) async throws -> OpenAITextResult {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: consultationSummaryEnabledKey) else {
            throw AITextSettingsIssue.summaryDisabled
        }
        let model = defaults.string(forKey: consultationSummaryModelKey)
            ?? defaultConsultationSummaryModel
        guard expectedModel == nil || expectedModel == model else {
            throw AITextSettingsIssue.changed
        }
        let key = try apiKey()
        let result = try await OpenAITextService().respond(
            input: input,
            instructions: instructions,
            model: model,
            apiKey: key,
            responseFormat: responseFormat
        )
        try Task.checkCancellation()
        guard defaults.bool(forKey: consultationSummaryEnabledKey),
              (defaults.string(forKey: consultationSummaryModelKey)
               ?? defaultConsultationSummaryModel) == model,
              expectedModel == nil || expectedModel == model else {
            throw AITextSettingsIssue.changed
        }
        return result
    }

    @MainActor
    static func configuredLiveTranscription() throws -> (apiKey: String, model: String) {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: liveTranscriptionEnabledKey) else {
            throw AITextSettingsIssue.transcriptionDisabled
        }
        let model = defaults.string(forKey: liveTranscriptionModelKey)
            ?? defaultLiveTranscriptionModel
        return (try apiKey(), model)
    }

    /// The key for OpenAI to listen to a voice command, or nil when the doctor
    /// did not allow it or no key is stored: the command then uses Apple.
    @MainActor
    static func assistantVoiceOpenAIKey(defaults: UserDefaults = .standard) -> String? {
        guard defaults.bool(forKey: assistantVoiceOpenAIEnabledKey) else { return nil }
        return try? apiKey()
    }

    @MainActor
    static func consultationSummaryProvider() -> String {
        UserDefaults.standard.string(forKey: consultationSummaryProviderKey)
            ?? defaultConsultationSummaryProvider
    }

    /// Coding of IPS problems and procedures by a decision model. Off until the doctor turns it on:
    /// the labels of problems and procedures go to the decision provider.
    static let decisionCodingKey = "openpep.ai.decision.ips-coding"
    /// Uses TypeSafe Jev instead of the OpenAI Decisions API. A separate recipient, off by default.
    static let decisionJevKey = "openpep.ai.decision.jev-enabled"

    /// The English search terms come from the OpenAI text model, so coding also needs it on.
    static func decisionProvider(_ defaults: UserDefaults = .standard) -> DecisionProvider? {
        guard defaults.bool(forKey: enabledKey), defaults.bool(forKey: decisionCodingKey) else { return nil }
        return defaults.bool(forKey: decisionJevKey) ? .jev : .openAI
    }

    @MainActor
    static func configuredDecision(state: String, questions: [DecisionQuestion]) async throws -> DecisionResult {
        guard let provider = decisionProvider() else { throw AITextSettingsIssue.decisionDisabled }
        let key = provider == .jev ? try jevKey() : try apiKey()
        let result = try await DecisionService().decide(state: state, questions: questions, provider: provider, apiKey: key)
        try Task.checkCancellation()
        guard decisionProvider() == provider else { throw AITextSettingsIssue.changed }
        return result
    }

    /// Codes the labels with the configured decision model, or returns nothing when it is off.
    @MainActor
    static func configuredSNOMEDCodings(_ items: [SNOMEDDecisionCoder.Item]) async throws -> [String: PatientIPSCoding] {
        try await configuredSNOMEDCodingsWithUsage(items).codings
    }

    /// The same coding, with the tokens the bridge and the decision calls reported.
    @MainActor
    static func configuredSNOMEDCodingsWithUsage(_ items: [SNOMEDDecisionCoder.Item]) async throws
        -> SNOMEDDecisionCoder.Outcome {
        guard decisionProvider() != nil, let terms = PatientIPSTerminology.bundled else { return .init() }
        let meter = SNOMEDDecisionCoder.UsageMeter()
        let codings = try await SNOMEDDecisionCoder(terminology: terms).code(items,
            bridge: { items in
                let (terms, usage) = try await SNOMEDDecisionCoder.englishTermsWithUsage(for: items)
                await meter.addBridge(usage)
                return terms
            },
            decide: { state, questions in
                let result = try await configuredDecision(state: state, questions: questions)
                await meter.addDecision(result.inputTokens)
                return result
            })
        return .init(codings: codings, usage: await meter.usage)
    }

    @MainActor
    private static func jevKey() throws -> String {
        guard let data = try IntegrationCredentialStore().read(account: JevKeyInput.account),
              let key = String(data: data, encoding: .utf8) else { throw AITextSettingsIssue.missingJevKey }
        return key
    }

    @MainActor
    private static func apiKey() throws -> String {
        guard let data = try IntegrationCredentialStore().read(account: OpenAIKeyInput.account),
              let key = String(data: data, encoding: .utf8) else {
            throw AITextSettingsIssue.missingKey
        }
        return key
    }
}

enum AITextSettingsIssue: LocalizedError {
    case disabled, summaryDisabled, transcriptionDisabled, missingKey, changed, decisionDisabled, missingJevKey
    var errorDescription: String? {
        switch self {
        case .disabled: "Ative o processamento de texto pela OpenAI em Configurações para gerar. O texto local continua disponível."
        case .summaryDisabled: "Ative o envio de texto da consulta à OpenAI ou escolha o resumo local da Apple."
        case .transcriptionDisabled: "Ative o envio de áudio à OpenAI antes de iniciar a transcrição ao vivo."
        case .missingKey: "Guarde uma chave OpenAI em Configurações antes de gerar."
        case .changed: "A configuração de IA mudou durante a geração. O resultado não foi aplicado."
        case .decisionDisabled: "Ative a codificação por modelo de decisão na Configuração rápida."
        case .missingJevKey: "Guarde a chave TypeSafe na Configuração rápida para usar o Jev."
        }
    }
}
