// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Combine
import Foundation
import SwiftUI

/// The model's answer for the opening of a patient's page: a short summary and the open items.
struct PatientOverviewGeneration: Decodable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        let text: String
        let sources: [String]
    }

    let summary: Item
    let pending: [Item]

    static let prompt = AIPromptCatalog.patientOverview
    static let maximumSummaryWords = 80
    static let maximumSummaryCharacters = 700
    static let maximumPendingItems = 8
    static let maximumPendingCharacters = 160

    static func decode(_ text: String, sourceCount: Int) throws -> Self {
        guard text.utf8.count <= 65_536, (1...1_000).contains(sourceCount),
              let result = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else {
            throw OpenAITextIssue.invalidResponse
        }
        try result.validate(sourceCount: sourceCount)
        return result
    }

    fileprivate func validate(sourceCount: Int) throws {
        let words = summary.text.split(whereSeparator: \.isWhitespace).count
        guard (1...Self.maximumSummaryWords).contains(words), pending.count <= Self.maximumPendingItems else {
            throw OpenAITextIssue.invalidResponse
        }
        try Self.validate(summary, maximum: Self.maximumSummaryCharacters, sourceCount: sourceCount)
        for item in pending {
            try Self.validate(item, maximum: Self.maximumPendingCharacters, sourceCount: sourceCount)
        }
    }

    private static func validate(_ item: Item, maximum: Int, sourceCount: Int) throws {
        let allowed = Set((0..<sourceCount).map { "F\($0 + 1)" })
        guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              item.text.count <= maximum,
              !item.text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !item.text.contains("["), !item.text.contains("]"),
              !item.sources.isEmpty, item.sources.count <= 50,
              Set(item.sources).count == item.sources.count,
              item.sources.allSatisfy(allowed.contains) else {
            throw OpenAITextIssue.invalidResponse
        }
    }
}

/// The saved opening, a derived cache in the patient's wiki folder. It is rebuilt only when
/// the sources it was written from (consultations, documents, corrections) or its prompt change.
struct PatientOverview: Codable, Equatable, Sendable {
    static let currentSchema = "openpep/patient-overview@1"
    static let fileName = "overview.json"

    let schema: String
    let patientID: String
    let sourceFingerprint: String
    let promptVersion: String
    let model: String
    let generatedAt: String
    let sources: [PatientWikiSource]
    let summary: PatientOverviewGeneration.Item
    let pending: [PatientOverviewGeneration.Item]

    enum CodingKeys: String, CodingKey {
        case schema, model, sources, summary, pending
        case patientID = "patient_id"
        case sourceFingerprint = "source_fingerprint"
        case promptVersion = "prompt_version"
        case generatedAt = "generated_at"
    }

    static func needsGeneration(_ overview: PatientOverview?, sourceFingerprint: String?) -> Bool {
        guard let sourceFingerprint else { return false }
        guard let overview else { return true }
        return overview.sourceFingerprint != sourceFingerprint
            || overview.promptVersion != PatientOverviewGeneration.prompt.id
    }

    /// The first sentence, for the one-line excerpt in the patient list.
    var firstSentence: String {
        let text = summary.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let end = text.range(of: #"[.!?](\s|$)"#, options: .regularExpression) else { return text }
        return String(text[..<end.upperBound]).trimmingCharacters(in: .whitespaces)
    }

    fileprivate func validate(for patient: PatientSummary) throws {
        let hex = CharacterSet(charactersIn: "0123456789abcdef")
        guard schema == Self.currentSchema, patientID == patient.patientID,
              sourceFingerprint.count == 64, sourceFingerprint.unicodeScalars.allSatisfy(hex.contains),
              AIPromptCatalog.definition(id: promptVersion)?.purpose == .patientOverview,
              !model.isEmpty, model.count <= 200,
              ISO8601DateFormatter().date(from: generatedAt) != nil,
              (1...1_000).contains(sources.count) else {
            throw OpenAITextIssue.invalidResponse
        }
        try PatientOverviewGeneration(summary: summary, pending: pending).validate(sourceCount: sources.count)
    }
}

extension PatientWikiStore {
    func loadOverview(for patient: PatientSummary) throws -> (overview: PatientOverview?, data: Data?) {
        let url = try validatedWikiDirectory(for: patient).appending(path: PatientOverview.fileName)
        guard let data = try readManagedFileIfPresent(url) else { return (nil, nil) }
        // A damaged cache is only rewritten; it never blocks the patient's page.
        guard let overview = try? JSONDecoder().decode(PatientOverview.self, from: data),
              (try? overview.validate(for: patient)) != nil else { return (nil, data) }
        return (overview, data)
    }

    func saveOverview(_ overview: PatientOverview, for patient: PatientSummary,
                      expectedData: Data?, validateSources: () throws -> Void) throws {
        try overview.validate(for: patient)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let candidate = try encoder.encode(overview)
        guard candidate.count <= 2_097_152 else { throw OpenAITextIssue.responseTooLarge }
        let wiki = try validatedWikiDirectory(for: patient)
        try coordinatedWrite(wiki) { directory in
            try publish(candidate, to: directory.appending(path: PatientOverview.fileName),
                        expectedData: expectedData, validateCompanion: validateSources)
        }
    }
}

/// The summary and open items at the top of the patient's page. With "Atualizar resumos ao abrir
/// paciente" on, a missing or outdated opening is written on arrival; otherwise only on request.
/// It sends the same sources, to the same configured service, as the wiki.
struct PatientOverviewView: View {
    let patient: PatientSummary
    let context: PatientHistoryContext
    let canWrite: Bool
    var textRequester: PatientWikiView.TextRequester? = nil
    @AppStorage(AITextSettings.enabledKey) private var allowsText = false
    @AppStorage(AITextSettings.autoWikiKey) private var updatesOnOpen = false
    @State private var overview: PatientOverview?
    @State private var overviewData: Data?
    @State private var sourceFingerprint: String?
    @State private var sourceCount: Int?
    @State private var task: Task<Void, Never>?
    @State private var issue: String?
    @State private var refreshID = UUID()
    /// Sources already tried automatically, so a failing generation is not retried in a loop.
    @State private var attemptedFingerprint: String?

    private var stale: Bool {
        overview != nil && PatientOverview.needsGeneration(overview, sourceFingerprint: sourceFingerprint)
    }
    private var canGenerate: Bool { canWrite && allowsText && task == nil && (sourceCount ?? 0) > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let overview {
                Text(overview.summary.text)
                    .font(.title3)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 860, alignment: .leading)
                caption(overview)
                if !overview.pending.isEmpty { pendingList(overview.pending) }
            } else {
                emptyState
            }
            if let issue {
                Text(issue).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: patient.url.standardizedFileURL.path + refreshID.uuidString) { await load() }
        .onChange(of: patient) { _, _ in refreshID = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: PatientClinicalChange.notification)
            .receive(on: RunLoop.main)) { change in
                guard PatientClinicalChange.matches(change, patientURL: patient.url),
                      !PatientClinicalChange.isReview(change) else { return }
                refreshID = UUID()
            }
        .onDisappear { task?.cancel() }
    }

    private func caption(_ overview: PatientOverview) -> some View {
        HStack(spacing: 12) {
            Label("Resumo por IA · \(PatientWikiView.displayDate(overview.generatedAt))", systemImage: "sparkles")
            if task != nil {
                ProgressView().controlSize(.small)
                Text("Atualizando…")
            } else if stale {
                Text("Há registros novos desde este resumo.")
                if canGenerate { Button("Atualizar", action: generate).buttonStyle(.link) }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func pendingList(_ items: [PatientOverviewGeneration.Item]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pendências").font(.headline)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Circle().fill(Color.orange).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(item.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var emptyState: some View {
        if task != nil {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Preparando resumo e pendências…").foregroundStyle(.secondary)
            }
        } else if sourceCount == 0 {
            Text("Ainda não há consultas ou documentos para resumir.").foregroundStyle(.secondary)
        } else if !allowsText {
            Text("Ative a IA de texto em Configurações para ver o resumo e as pendências.")
                .foregroundStyle(.secondary)
        } else if sourceCount != nil {
            Button("Gerar resumo e pendências", systemImage: "sparkles", action: generate)
                .disabled(!canGenerate)
        }
    }

    /// Current sources, read with the same contract and corrections as the wiki.
    nonisolated private static func currentSources(_ patient: PatientSummary,
                                                   _ context: PatientHistoryContext) throws -> PatientWikiContext {
        let granted = context.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
        let corrections = try PatientWikiStore().load(for: patient).corrections?.markdown ?? ""
        return try PatientWikiContext.load(context: context, corrections: corrections)
    }

    @MainActor
    private func load() async {
        guard task == nil else { return }
        do {
            let patient = patient, context = context
            let (stored, current) = try await Task.detached {
                let granted = context.authorizationURL.startAccessingSecurityScopedResource()
                defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
                return (try PatientWikiStore().loadOverview(for: patient), try Self.currentSources(patient, context))
            }.value
            try Task.checkCancellation()
            overview = stored.overview
            overviewData = stored.data
            sourceFingerprint = current.fingerprint
            sourceCount = current.entries.count
            if updatesOnOpen, canGenerate, current.writingAllowed, !current.patient.isArchived,
               attemptedFingerprint != current.fingerprint,
               PatientOverview.needsGeneration(stored.overview, sourceFingerprint: current.fingerprint) {
                generate()
            }
        } catch is CancellationError {
        } catch {
            issue = "Não foi possível ler o resumo. " + error.localizedDescription
        }
    }

    private func generate() {
        guard task == nil, canWrite, allowsText else { return }
        let expected = overviewData
        let patient = patient, context = context
        issue = nil
        attemptedFingerprint = sourceFingerprint
        task = Task { @MainActor in
            defer { task = nil; refreshID = UUID() }
            do {
                let captured = try await Task.detached { try Self.currentSources(patient, context) }.value
                guard !captured.entries.isEmpty else { throw PatientAIIssue.noSources }
                guard captured.writingAllowed, !captured.patient.isArchived else { throw PatientAIIssue.changed }
                let prompt = PatientOverviewGeneration.prompt
                let result = try await requestText(input: captured.input, instructions: prompt.instructions)
                let generation = try PatientOverviewGeneration.decode(result.text, sourceCount: captured.entries.count)
                let overview = PatientOverview(schema: PatientOverview.currentSchema, patientID: patient.patientID,
                    sourceFingerprint: captured.fingerprint, promptVersion: prompt.id, model: result.model,
                    generatedAt: ISO8601DateFormatter().string(from: Date()),
                    sources: captured.entries.map { PatientWikiSource(id: $0.id, path: $0.source,
                        sha256: PatientAIContext.digest(Data($0.text.utf8))) },
                    summary: generation.summary, pending: generation.pending)
                try Task.checkCancellation()
                try await Task.detached {
                    let granted = context.authorizationURL.startAccessingSecurityScopedResource()
                    defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
                    try PatientWikiStore().saveOverview(overview, for: captured.patient, expectedData: expected,
                        validateSources: {
                            let latest = try Self.currentSources(patient, context)
                            guard latest.writingAllowed, !latest.patient.isArchived,
                                  latest.fingerprint == captured.fingerprint else { throw PatientAIIssue.changed }
                        })
                }.value
            } catch is CancellationError {
            } catch {
                issue = "O resumo não foi atualizado. " + error.localizedDescription
            }
        }
    }

    @MainActor
    private func requestText(input: String, instructions: String) async throws -> OpenAITextResult {
        if let textRequester { return try await textRequester(input, instructions, .patientOverview) }
        return try await AITextSettings.configuredRequest(input: input, instructions: instructions,
                                                          responseFormat: .patientOverview)
    }
}
