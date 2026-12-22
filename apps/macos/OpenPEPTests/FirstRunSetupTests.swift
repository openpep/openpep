// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import Foundation
import Security
import Testing
@testable import OpenPEP
@testable import OpenPEPDocumentos

@MainActor struct FirstRunSetupTests {
    private func defaults() -> (String, UserDefaults) {
        let name = "openpep.onboarding.test." + UUID().uuidString
        return (name, UserDefaults(suiteName: name)!)
    }
    private func store(update: @escaping (CFDictionary, CFDictionary) -> OSStatus) -> IntegrationCredentialStore {
        .init(service: "synthetic.onboarding", operations: .init(copy: { _, _ in errSecItemNotFound },
            add: { _ in errSecSuccess }, update: update, delete: { _ in errSecSuccess }))
    }
    @Test func activationRequiresSuccessfulRequestAndCredentialStorage() async throws {
        let (name, settings) = defaults(); defer { settings.removePersistentDomain(forName: name) }
        var saved = 0
        let credentials = store { _, _ in saved += 1; return errSecSuccess }
        do {
            try await FirstRunSetup.activateOpenAI(key: "sk-synthetic-onboarding-key-123", defaults: settings, store: credentials,
                test: { _, _ in throw OpenAITextIssue.credentialsRejected })
            Issue.record("Rejected key was accepted")
        } catch { }
        #expect(saved == 0)
        #expect(FirstRunSetup.cloudKeys.allSatisfy { !settings.bool(forKey: $0) })
        try await FirstRunSetup.activateOpenAI(key: "sk-synthetic-onboarding-key-123", defaults: settings, store: credentials,
            test: { _, model in #expect(model == FirstRunSetup.textModel) })
        #expect(saved == 1)
        #expect(FirstRunSetup.cloudKeys.allSatisfy { settings.bool(forKey: $0) })
        #expect(settings.string(forKey: ConsultationCaptureSettings.transcriptionModeKey) == ConsultationTranscriptionMode.openAILive.rawValue)
        #expect(!settings.bool(forKey: FirstRunSetup.completedKey))
        #expect(settings.dictionaryRepresentation().values.allSatisfy { ($0 as? String)?.hasPrefix("sk-") != true })
    }
    @Test func storageFailureAndCancellationDoNotEnableCloud() async {
        for cancelled in [false, true] {
            let (name, settings) = defaults(); defer { settings.removePersistentDomain(forName: name) }
            do {
                try await FirstRunSetup.activateOpenAI(key: "sk-synthetic-onboarding-key-123", defaults: settings,
                    store: store { _, _ in errSecInteractionNotAllowed }, test: { _, _ in
                        if cancelled { throw CancellationError() }
                    })
                Issue.record("Failure was accepted")
            } catch { }
            #expect(FirstRunSetup.cloudKeys.allSatisfy { !settings.bool(forKey: $0) })
        }
    }
    @Test func preservesChosenModelsAndLocalModeDisablesRemoteFeatures() async throws {
        let (name, settings) = defaults(); defer { settings.removePersistentDomain(forName: name) }
        settings.set("previous-text-model", forKey: AITextSettings.modelKey)
        settings.set("previous-summary-model", forKey: AITextSettings.consultationSummaryModelKey)
        try await FirstRunSetup.activateOpenAI(key: "sk-synthetic-onboarding-key-123", defaults: settings,
            store: store { _, _ in errSecSuccess }, test: { _, model in #expect(model == "previous-text-model") })
        #expect(settings.string(forKey: AITextSettings.consultationSummaryModelKey) == "previous-summary-model")
        FirstRunSetup.useLocal(defaults: settings)
        #expect(FirstRunSetup.cloudKeys.allSatisfy { !settings.bool(forKey: $0) })
        #expect(settings.string(forKey: AITextSettings.consultationSummaryProviderKey) == "apple")
    }
    @Test func backgroundWikiIsASeparateSwitchOffForExistingSetups() async throws {
        let (name, settings) = defaults(); defer { settings.removePersistentDomain(forName: name) }
        #expect(!FirstRunSetup.cloudKeys.contains(AITextSettings.backgroundWikiKey))
        // An existing setup (or a key change without the checkbox) keeps it off.
        try await FirstRunSetup.activateOpenAI(key: "sk-synthetic-onboarding-key-123", defaults: settings,
            store: store { _, _ in errSecSuccess }, test: { _, _ in })
        #expect(settings.bool(forKey: AITextSettings.enabledKey))
        #expect(!AITextSettings.backgroundWikiEnabled(settings))
        // The checkbox the doctor saw is what is stored.
        try await FirstRunSetup.activateOpenAI(key: "sk-synthetic-onboarding-key-123", backgroundWiki: true,
            defaults: settings, store: store { _, _ in errSecSuccess }, test: { _, _ in })
        #expect(AITextSettings.backgroundWikiEnabled(settings))
        try await FirstRunSetup.activateOpenAI(key: "sk-synthetic-onboarding-key-123", backgroundWiki: false,
            defaults: settings, store: store { _, _ in errSecSuccess }, test: { _, _ in })
        #expect(!AITextSettings.backgroundWikiEnabled(settings))
        // It never runs with text processing off, and local mode turns it off.
        settings.set(true, forKey: AITextSettings.backgroundWikiKey)
        settings.set(false, forKey: AITextSettings.enabledKey)
        #expect(!AITextSettings.backgroundWikiEnabled(settings))
        settings.set(true, forKey: AITextSettings.enabledKey)
        FirstRunSetup.useLocal(defaults: settings)
        #expect(!settings.bool(forKey: AITextSettings.backgroundWikiKey))
    }
    @Test func existingSetupIsReportedOnlyWhenAKeyIsStored() {
        let (name, settings) = defaults(); defer { settings.removePersistentDomain(forName: name) }
        func store(_ status: OSStatus) -> IntegrationCredentialStore {
            .init(service: "synthetic.onboarding", operations: .init(
                copy: { _, result in
                    if status == errSecSuccess { result?.pointee = Data("sk-synthetic".utf8) as CFData }
                    return status
                },
                add: { _ in errSecSuccess }, update: { _, _ in errSecSuccess }, delete: { _ in errSecSuccess }))
        }
        #expect(FirstRunSetup.existingOpenAIModel(defaults: settings, store: store(errSecItemNotFound)) == nil)
        #expect(FirstRunSetup.existingOpenAIModel(defaults: settings, store: store(errSecMissingEntitlement)) == nil)
        #expect(FirstRunSetup.existingOpenAIModel(defaults: settings, store: store(errSecSuccess)) == AITextSettings.defaultModel)
        settings.set("gpt-synthetic-model", forKey: AITextSettings.modelKey)
        #expect(FirstRunSetup.existingOpenAIModel(defaults: settings, store: store(errSecSuccess)) == "gpt-synthetic-model")
    }
    @Test func doctorEssentialsRequireNameValidCRMAndSpecialty() {
        var profile = DoctorProfile()
        #expect(!FirstRunSetup.doctorEssentialsComplete(profile))
        profile.fullName = "Dra. Sintética Exemplo"
        profile.specialty = "Clínica médica"
        profile.registration = "CRM 12 / XX"
        #expect(!FirstRunSetup.doctorEssentialsComplete(profile))
        profile.registration = "CRM 123456 / RS"
        #expect(FirstRunSetup.doctorEssentialsComplete(profile))
        profile.specialty = "  "
        #expect(!FirstRunSetup.doctorEssentialsComplete(profile))
    }

    @Test func savingDoctorEssentialsKeepsTheRestOfTheProfile() throws {
        let (name, settings) = defaults(); defer { settings.removePersistentDomain(forName: name) }
        var profile = DoctorProfile()
        profile.cpf = "000.000.000-00"
        profile.offices = [DoctorOffice(name: "Consultório sintético")]
        profile.signaturePNG = Data([1, 2, 3])
        try DoctorProfileStore.save(profile, defaults: settings)
        try FirstRunSetup.saveDoctorEssentials(fullName: " Dra. Sintética ", registration: "crm 123456 rs",
                                               specialty: "Cardiologia", defaults: settings)
        let saved = DoctorProfileStore.load(defaults: settings)
        #expect(saved.fullName == "Dra. Sintética")
        #expect(saved.registration == DoctorProfileInput.crm("crm 123456 rs"))
        #expect(DoctorProfileInput.crmIssue(saved.registration) == nil)
        #expect(saved.specialty == "Cardiologia")
        #expect(saved.cpf == profile.cpf && saved.offices == profile.offices && saved.signaturePNG == profile.signaturePNG)
        #expect(FirstRunSetup.doctorEssentialsComplete(saved))
    }

    @Test func existingOpenAITestUsesStoredKeyAndModelOnly() async throws {
        let (name, settings) = defaults(); defer { settings.removePersistentDomain(forName: name) }
        func store(_ key: String?) -> IntegrationCredentialStore {
            .init(service: "synthetic.onboarding", operations: .init(
                copy: { _, result in
                    guard let key else { return errSecItemNotFound }
                    result?.pointee = Data(key.utf8) as CFData
                    return errSecSuccess
                },
                add: { _ in errSecSuccess }, update: { _, _ in errSecSuccess }, delete: { _ in errSecSuccess }))
        }
        await #expect(throws: AITextSettingsIssue.self) {
            _ = try await FirstRunSetup.testExistingOpenAI(defaults: settings, store: store(nil)) { _, _ in "unused" }
        }
        settings.set("gpt-synthetic-model", forKey: AITextSettings.modelKey)
        var sent: (String, String)?
        let model = try await FirstRunSetup.testExistingOpenAI(defaults: settings, store: store("sk-synthetic-stored")) {
            sent = ($0, $1); return "gpt-synthetic-model-2026"
        }
        #expect(sent?.0 == "sk-synthetic-stored" && sent?.1 == "gpt-synthetic-model")
        #expect(model == "gpt-synthetic-model-2026")
    }

    @Test func microphoneLevelIsBoundedRMS() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        buffer.frameLength = 480
        #expect(MicrophoneLevelMeter.rms(buffer) == 0)
        for index in 0..<480 { buffer.floatChannelData![0][index] = index.isMultiple(of: 2) ? 0.5 : -0.5 }
        #expect(MicrophoneLevelMeter.rms(buffer) == 1)
        for index in 0..<480 { buffer.floatChannelData![0][index] = 0.01 }
        #expect(abs(MicrophoneLevelMeter.rms(buffer) - 0.04) < 0.0001)
        #expect(MicrophoneLevelMeter.rms(buffer) >= MicrophoneLevelMeter.soundThreshold)
    }
}
