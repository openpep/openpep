// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI

/// Implements the one deliberate review action used by the IPS preview.
/// The UI chooses the destination before calling this operation, so cancelling
/// that panel cannot write a review. Every selected fact is recorded in one
/// coordinated batch and the source/summary snapshot is checked again before
/// publication.
struct PatientWikiApproval {
    typealias ReloadContext = () throws -> PatientWikiContext

    static func candidates(reviews: PatientWikiReviews, summary: PatientWikiSummary,
                           context: PatientWikiContext, proposals: [PatientWikiFact]) -> [PatientWikiFact] {
        var byID: [String: PatientWikiFact] = [:]
        for fact in reviews.candidates(for: summary, in: context) + proposals
            where fact.matches(context.entries) && !reviews.supersededIDs.contains(fact.id) {
            byID[fact.id] = fact
        }
        return byID.values.sorted {
            $0.draft.label.localizedStandardCompare($1.draft.label) == .orderedAscending
                || ($0.draft.label == $1.draft.label && $0.id < $1.id)
        }
    }

    static func approve(summary: PatientWikiSummary, context: PatientWikiContext,
                        historyContext: PatientHistoryContext, reviews: PatientWikiReviews,
                        expectedReviews: Data?, proposals: [PatientWikiFact], selectedIDs: Set<String>,
                        reviewer: String, reviewedAt: String? = nil,
                        reloadContext: ReloadContext? = nil) throws -> (reviews: PatientWikiReviews, data: Data?) {
        guard summary.sourceFingerprint == context.fingerprint,
              !reviewer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PatientAIIssue.changed
        }
        let store = PatientWikiStore()
        let (_, currentData) = try store.loadReviews(for: context.patient)
        guard currentData == expectedReviews else { throw PatientAIIssue.changed }
        let available = candidates(reviews: reviews, summary: summary, context: context, proposals: proposals)
        let availableIDs = Set(available.map(\.id))
        guard selectedIDs.isSubset(of: availableIDs) else { throw PatientAIIssue.changed }
        let selected = available.filter { selectedIDs.contains($0.id) }
        guard selected.allSatisfy({ $0.matches(context.entries) }) else { throw PatientAIIssue.changed }
        let saved = try store.load(for: context.patient)
        guard saved.summary?.persistedData == summary.persistedData else { throw PatientAIIssue.changed }

        let stamp = reviewedAt ?? ISO8601DateFormatter().string(from: Date())
        let newReviews = selected.map { fact in
            PatientWikiReview(fact: fact, decision: .accepted, reviewer: reviewer, reviewedAt: stamp,
                note: reviews.latestReview(for: fact)?.note)
        }
        if !newReviews.isEmpty {
            try store.saveReviews(newReviews, for: context.patient, expectedData: currentData) {
                let latest: PatientWikiContext
                if let reloadContext {
                    latest = try reloadContext()
                } else {
                    let latestSaved = try store.load(for: context.patient)
                    latest = try PatientWikiContext.load(context: historyContext,
                        corrections: latestSaved.corrections?.markdown ?? "")
                }
                let latestSaved = try store.load(for: context.patient)
                guard latestSaved.summary?.persistedData == summary.persistedData,
                      latest.writingAllowed, latest.fingerprint == context.fingerprint,
                      selected.allSatisfy({ $0.matches(latest.entries) }) else {
                    throw PatientAIIssue.changed
                }
            }
        }
        return try store.loadReviews(for: context.patient)
    }
}

struct PatientWikiExportView: View {
    let summary: PatientWikiSummary
    let context: PatientWikiContext
    let historyContext: PatientHistoryContext
    let reviews: PatientWikiReviews
    let expectedReviews: Data?
    let reviewer: String
    let proposals: [PatientWikiFact]
    let canWrite: Bool
    @State private var issue: String?
    @State private var selectedIDs = Set<String>()
    @State private var approvalInProgress = false
    @State private var currentExpectedReviews: Data?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.authenticateDeviceOwner) private var authenticate
    @FocusedValue(\.openPEPSettings) private var openSettings

    init(summary: PatientWikiSummary, context: PatientWikiContext,
         historyContext: PatientHistoryContext, reviews: PatientWikiReviews,
         expectedReviews: Data?, reviewer: String,
         proposals: [PatientWikiFact] = [], canWrite: Bool = true) {
        self.summary = summary
        self.context = context
        self.historyContext = historyContext
        self.reviews = reviews
        self.expectedReviews = expectedReviews
        self.reviewer = reviewer
        self.proposals = proposals
        self.canWrite = canWrite
        _currentExpectedReviews = State(initialValue: expectedReviews)
    }

    /// The same items the IPS shows, so nothing dropped by the wiki is offered for publication.
    private var candidateFacts: [PatientWikiFact] {
        let shown = Set(PatientIPSReviewState.facts(summary: summary, reviews: reviews, context: context).map(\.id))
        return PatientWikiApproval.candidates(reviews: reviews, summary: summary, context: context, proposals: proposals)
            .filter { shown.contains($0.id) }
    }

    private var reviewerIsConfigured: Bool {
        !reviewer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canApprove: Bool {
        canWrite && context.writingAllowed && !context.patient.isArchived
            && summary.sourceFingerprint == context.fingerprint
            && reviewerIsConfigured && !approvalInProgress
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Publicar o IPS").font(.title2)
            Text("Marque as propostas que deseja aceitar. A publicação grava uma nova versão do IPS com todas as informações aceitas; as versões anteriores são preservadas. Para tirar uma informação já aceita, retire-a na revisão do IPS.")
            if summary.omittedFactCount > 0 {
                Text("Dados não incluídos no IPS: \(summary.omittedFactCount). Confira as fontes.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if reviewerIsConfigured {
                Label("Profissional do Solo: \(reviewer)", systemImage: "person.crop.circle")
                    .font(.callout)
            } else {
                Label("Perfil do Solo não configurado", systemImage: "person.crop.circle.badge.exclamationmark")
                    .font(.callout)
                Text("O IPS precisa da identidade do profissional configurada no Solo; não há campo para digitar outro nome.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Abrir Configurações…", systemImage: "gearshape") { openSettings?() }
                    .disabled(openSettings == nil)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(context.patient.displayName).font(.headline)
                    Text(context.patient.record?.birthDate.map { "Nascimento: " + $0 } ?? "Nascimento não informado")
                    if candidateFacts.isEmpty { Text("Nenhum dado elegível nesta geração.") }
                    ForEach(candidateFacts) { fact in
                        let previousDecision = reviews.decision(for: fact)
                        Toggle(isOn: selectionBinding(for: fact)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(PatientWikiExport.factDescription(fact, note: reviews.latestReview(for: fact)?.note)).textSelection(.enabled)
                                if previousDecision == .rejected {
                                    Text("Rejeitada anteriormente · marque para reconsiderar explicitamente")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else if previousDecision == .accepted {
                                    Text("Aceita · entra na publicação").font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text("Proposta nova").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                        // Accepted facts are always published; withdrawing one is a reviewed retirement.
                        .disabled(!fact.matches(context.entries) || !canWrite || approvalInProgress
                                  || previousDecision == .accepted)
                        .accessibilityLabel("Incluir \(fact.draft.label) no recorte do IPS")
                        DisclosureGroup("Ver trecho original") {
                            Text(fact.draft.quote).textSelection(.enabled)
                            Text(fact.source.path).font(.caption).foregroundStyle(.secondary)
                        }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Publicar pede a autenticação deste Mac e registra você como responsável pela versão. A assinatura digital ICP-Brasil ainda não está disponível nesta versão.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Créditos de terminologia") {
                Text("This material contains content from LOINC (http://loinc.org). LOINC is copyright © Regenstrief Institute, Inc. and the Logical Observation Identifiers Names and Codes (LOINC) Committee and is available at no cost under the license at http://loinc.org/license. LOINC® is a registered United States trademark of Regenstrief Institute, Inc.")
                Link("Licença LOINC", destination: URL(string: "https://loinc.org/license")!)
                Link("UCUM — copyright ©1999–2024 Regenstrief Institute, Inc.; licença e ausência de garantias", destination: URL(string: "https://ucum.org/license")!)
            }.font(.caption).foregroundStyle(.secondary)
            HStack {
                if approvalInProgress { ProgressView().controlSize(.small) }
                Button("Publicar versão do IPS", systemImage: "checkmark.seal") { publish() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canApprove)
                Button("Exportar IPS publicado…") { exportPublished() }
                    .disabled(approvalInProgress)
                Button("Exportar wiki OKF…") { exportWiki() }
                    .disabled(summary.sourceFingerprint != context.fingerprint || approvalInProgress)
                Spacer()
                Button("Fechar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let issue { Text(issue).foregroundStyle(.secondary).textSelection(.enabled) }
        }.padding(24).frame(minWidth: 700, minHeight: 560)
            .onAppear {
                selectedIDs = Set(candidateFacts.filter { reviews.decision(for: $0) != .rejected }.map(\.id))
            }
    }

    private func selectionBinding(for fact: PatientWikiFact) -> Binding<Bool> {
        Binding(get: { selectedIDs.contains(fact.id) }, set: { selected in
            if selected { selectedIDs.insert(fact.id) }
            else { selectedIDs.remove(fact.id) }
        })
    }

    private func chooseDestination() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Escolher destino"
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// Records the new acceptances, then publishes every accepted fact as the next version.
    private func publish() {
        guard canApprove else { return }
        approvalInProgress = true
        issue = nil
        let author = reviewer, history = historyContext
        Task { @MainActor in
            var approvalSaved = false
            defer { approvalInProgress = false }
            do {
                try await authenticate("Publicar versão do IPS no OpenPEP")
                let vaultAccess = history.authorizationURL.startAccessingSecurityScopedResource()
                defer { if vaultAccess { history.authorizationURL.stopAccessingSecurityScopedResource() } }
                let approved = try approveSelection()
                approvalSaved = true
                currentExpectedReviews = approved.data
                let publication = try await Task.detached {
                    try PatientIPSActions.publish(historyContext: history, author: author)
                }.value
                issue = "IPS publicado: versão \(publication.version)."
            } catch {
                issue = approvalSaved
                    ? "As decisões foram salvas, mas a versão não foi publicada. " + error.localizedDescription
                    : error.localizedDescription
            }
        }
    }

    /// Copies the latest stored version; nothing is rebuilt from the wiki.
    private func exportPublished() {
        guard !approvalInProgress, let parent = chooseDestination() else { return }
        let parentAccess = parent.startAccessingSecurityScopedResource()
        defer { if parentAccess { parent.stopAccessingSecurityScopedResource() } }
        do {
            let destination = try PatientIPSActions.exportLatest(historyContext: historyContext, to: parent)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            issue = "IPS publicado exportado."
        } catch { issue = error.localizedDescription }
    }

    private func exportWiki() {
        guard !approvalInProgress, let parent = chooseDestination() else { return }
        approvalInProgress = true
        let parentAccess = parent.startAccessingSecurityScopedResource()
        let vaultAccess = historyContext.authorizationURL.startAccessingSecurityScopedResource()
        defer {
            if parentAccess { parent.stopAccessingSecurityScopedResource() }
            if vaultAccess { historyContext.authorizationURL.stopAccessingSecurityScopedResource() }
            approvalInProgress = false
        }
        do {
            let vaultPath = historyContext.vaultURL.resolvingSymlinksInPath().standardizedFileURL.path
            let parentPath = parent.resolvingSymlinksInPath().standardizedFileURL.path
            guard parentPath != vaultPath, !parentPath.hasPrefix(vaultPath + "/") else {
                throw VaultValidationIssue(rule: "wiki.export_destination", path: parent.path,
                    message: "Escolha uma pasta fora do cofre clínico para exportar.")
            }
            let files = try PatientWikiExport.okf(summary: summary, context: context)
            let expected = currentExpectedReviews
            let destination = parent.appending(path: "OpenPEP-Wiki-OKF-" + UUID().uuidString)
            try PatientWikiExport.write(files, to: destination) {
                let store = PatientWikiStore()
                let saved = try store.load(for: context.patient)
                let latest = try PatientWikiContext.load(context: historyContext, corrections: saved.corrections?.markdown ?? "")
                let (_, reviewsData) = try store.loadReviews(for: context.patient)
                guard latest.fingerprint == context.fingerprint,
                      saved.summary?.persistedData == summary.persistedData,
                      reviewsData == expected else { throw PatientAIIssue.changed }
            }
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            issue = "Wiki exportada."
        } catch { issue = error.localizedDescription }
    }

    private func approveSelection() throws -> (reviews: PatientWikiReviews, data: Data?) {
        let store = PatientWikiStore()
        return try PatientWikiApproval.approve(summary: summary, context: context,
            historyContext: historyContext, reviews: reviews,
            expectedReviews: currentExpectedReviews, proposals: proposals,
            // Only new acceptances are written; earlier ones keep their review records.
            selectedIDs: selectedIDs.filter { id in reviews.records.last { $0.fact.id == id }?.decision != .accepted },
            reviewer: reviewer) {
                let latestSaved = try store.load(for: context.patient)
                return try PatientWikiContext.load(context: historyContext,
                    corrections: latestSaved.corrections?.markdown ?? "")
            }
    }
}
