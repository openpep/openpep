// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The synthesis of a concept page, written only when the professional asks for it on the concept
/// screen. It sends each linked patient's page about the concept (summary.md when there is none) to
/// the text provider already enabled. The app adds no names or identifiers, but the page text goes as
/// written. The code keeps what it read and flags it when those pages change.
enum VaultConceptSynthesizer {
    static let prompt = AIPromptCatalog.vaultConceptSynthesis
    static let maximumInputCharacters = 200_000
    static let maximumTextCharacters = 4_000
    static let citationPattern = #"\[P([0-9]+)\](?!\()"#

    struct Request: Equatable, Sendable {
        let input: String
        let sources: [VaultConceptSynthesisSource]
    }

    /// One labelled page per linked patient: the page the concept points to, as the patient wiki has it
    /// now, without its source markers and links.
    static func request(for page: VaultConceptPage, vault: VaultSummary,
                        store: PatientWikiStore = PatientWikiStore()) throws -> Request {
        var parts = ["Conceito: \(page.header.title)", "Tipo: \(page.header.kind.title)"]
        if let coding = page.header.coding {
            parts.append("SNOMED CT: \(coding.code) · \(coding.display)")
        }
        parts.append("\nPáginas da wiki dos pacientes, cada uma com seu rótulo:")
        var sources: [VaultConceptSynthesisSource] = []
        for (index, link) in page.header.backlinks.enumerated() {
            guard let patient = vault.patients.first(where: { $0.patientID == link.patientID }) else {
                throw PatientAIIssue.changed
            }
            let snapshot = try store.load(for: patient)
            guard let summary = snapshot.summary, let pages = snapshot.pages,
                  let wikiPage = pages.first(where: { $0.path == link.page }),
                  let digest = link.page == PatientWikiPagePath.summary
                    ? PatientAIContext.digest(summary.persistedData)
                    : summary.pageEntries?.first(where: { $0.path == link.page })?.sha256 else {
                throw PatientAIIssue.changed
            }
            let label = "P\(index + 1)"
            let text = PatientWikiMarkdown.plainLinks(PatientWikiMarkdown.removingCitations(
                Set(PatientWikiMarkdown.citationLabels(in: wikiPage.markdown)), from: wikiPage.markdown))
            parts.append("\n[\(label)] página \(link.page)\n\(text)")
            sources.append(VaultConceptSynthesisSource(label: label, patientID: link.patientID, page: link.page,
                                                       sha256: digest))
        }
        let input = parts.joined(separator: "\n")
        guard !sources.isEmpty else { throw PatientAIIssue.noSources }
        guard input.count <= maximumInputCharacters else { throw PatientAIIssue.tooLong }
        return Request(input: input, sources: sources)
    }

    private struct Response: Decodable {
        let text: String
        let sources: [String]
    }

    /// The answer's text, sanitized, with every [P#] that names no page sent removed. At least one
    /// valid citation is required.
    static func decode(_ response: String, sent: [VaultConceptSynthesisSource]) throws -> String {
        guard let decoded = try? JSONDecoder().decode(Response.self, from: Data(response.utf8)) else {
            throw OpenAITextIssue.invalidResponse
        }
        var text = VaultConceptBuilder.sanitizedSynthesis(decoded.text)
        let labels = Set(sent.map(\.label))
        guard let expression = try? NSRegularExpression(pattern: " ?" + citationPattern) else {
            throw OpenAITextIssue.invalidResponse
        }
        var cited = false
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let number = Range(match.range(at: 1), in: text), let range = Range(match.range, in: text) else { continue }
            if labels.contains("P" + text[number]) { cited = true } else { text.removeSubrange(range) }
        }
        guard !text.isEmpty, cited, text.count <= maximumTextCharacters else { throw OpenAITextIssue.invalidResponse }
        return text
    }

    /// Reads the pages, asks the model and saves the synthesis in the concept page. The pages must be
    /// the same, byte for byte, when the answer is written.
    @MainActor
    static func run(page: VaultConceptPage, vaultURL: URL, authorizationURL: URL,
                    requester: PatientWikiUpdater.TextRequester, now: @Sendable () -> Date = { Date() }) async throws {
        let request = try await Task.detached {
            let granted = authorizationURL.startAccessingSecurityScopedResource()
            defer { if granted { authorizationURL.stopAccessingSecurityScopedResource() } }
            let vault = try VaultReader().open(vaultURL)
            guard vault.writingAllowed else { throw PatientAIIssue.changed }
            return try Self.request(for: page, vault: vault)
        }.value
        try Task.checkCancellation()
        let result = try await requester(request.input, prompt.instructions, .vaultConceptSynthesis)
        let text = try decode(result.text, sent: request.sources)
        try Task.checkCancellation()
        let synthesis = VaultConceptSynthesis(text: text, model: VaultConceptBuilder.clean(result.model),
            promptVersion: prompt.id, generatedAt: ISO8601DateFormatter().string(from: now()), sources: request.sources)
        let date = now()
        try await Task.detached {
            let granted = authorizationURL.startAccessingSecurityScopedResource()
            defer { if granted { authorizationURL.stopAccessingSecurityScopedResource() } }
            let store = VaultConceptStore()
            try store.rebuild(vaultURL: vaultURL, now: date, synthesis: (page.path, synthesis)) {
                let vault = try VaultReader().open(vaultURL)
                guard try Self.request(for: page, vault: vault).sources == request.sources else {
                    throw PatientAIIssue.changed
                }
            }
        }.value
    }
}
