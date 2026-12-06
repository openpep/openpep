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

/// Exports the patient's wiki as OKF files. The IPS is approved and exported from its card, not here.
struct PatientWikiExportView: View {
    let summary: PatientWikiSummary
    let context: PatientWikiContext
    let historyContext: PatientHistoryContext
    let expectedReviews: Data?
    @State private var issue: String?
    @State private var exporting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Exportar a wiki").font(.title2)
            Text("Grava as páginas da wiki de \(context.patient.displayName) em formato OKF numa pasta fora do cofre clínico. O IPS é aprovado e exportado no cartão do IPS.")
            HStack {
                if exporting { ProgressView().controlSize(.small) }
                Button("Exportar wiki OKF…") { exportWiki() }
                    .buttonStyle(.borderedProminent)
                    .disabled(summary.sourceFingerprint != context.fingerprint || exporting)
                Spacer()
                Button("Fechar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let issue { Text(issue).foregroundStyle(.secondary).textSelection(.enabled) }
        }.padding(24).frame(minWidth: 520)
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

    private func exportWiki() {
        guard !exporting, let parent = chooseDestination() else { return }
        exporting = true
        let parentAccess = parent.startAccessingSecurityScopedResource()
        let vaultAccess = historyContext.authorizationURL.startAccessingSecurityScopedResource()
        defer {
            if parentAccess { parent.stopAccessingSecurityScopedResource() }
            if vaultAccess { historyContext.authorizationURL.stopAccessingSecurityScopedResource() }
            exporting = false
        }
        do {
            let vaultPath = historyContext.vaultURL.resolvingSymlinksInPath().standardizedFileURL.path
            let parentPath = parent.resolvingSymlinksInPath().standardizedFileURL.path
            guard parentPath != vaultPath, !parentPath.hasPrefix(vaultPath + "/") else {
                throw VaultValidationIssue(rule: "wiki.export_destination", path: parent.path,
                    message: "Escolha uma pasta fora do cofre clínico para exportar.")
            }
            let files = try PatientWikiExport.okf(summary: summary, context: context)
            let expected = expectedReviews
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
}
