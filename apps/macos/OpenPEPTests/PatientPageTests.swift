// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import Testing
@testable import OpenPEP

@MainActor struct PatientPageTests {
    private func phone(_ value: String) -> PatientContact {
        PatientContact(type: .phone, value: value, authorizedForCare: true)
    }

    @Test("WhatsApp opens wa.me only for numbers with a country code, with nothing pre-filled")
    func whatsAppChatURL() {
        #expect(WhatsAppShare.chatURL(for: phone("+1 202-555-0102"))?.absoluteString == "https://wa.me/12025550102")
        #expect(WhatsAppShare.chatURL(for: phone("(11) 90000-0102")) == nil)
        #expect(WhatsAppShare.chatURL(for: phone("+0 11 90000-0102")) == nil)
        #expect(WhatsAppShare.chatURL(for: PatientContact(type: .email, value: "paciente@example.invalid",
                                                          authorizedForCare: true)) == nil)
    }

    @Test("records are grouped as consultations, transcripts and documents")
    func recordKinds() {
        func entry(_ title: String, asset: Bool, media: String? = "text/plain", text: String = "texto") -> PatientHistoryEntry {
            PatientHistoryEntry(id: title, title: title, timestamp: "2026-11-30T19:31:00Z", status: "Finalizada",
                text: text, source: title, assetID: asset ? "ast_\(title)" : nil, issue: nil, mediaType: media)
        }
        let transcript = entry("transcricao-0198.txt", asset: true,
                               text: "schema: openpep/transcript@1\nlocale: pt-BR\n---\n\nPaciente relata melhora.")
        #expect(PatientHistoryPresentation.kind(of: transcript) == "transcripts")
        #expect(PatientHistoryPresentation.title(transcript) == "Transcrição da consulta")
        #expect(PatientHistoryPresentation.text(transcript) == "Paciente relata melhora.")
        let document = entry("Pedido de exames.pdf", asset: true, media: "application/pdf")
        #expect(PatientHistoryPresentation.kind(of: document) == "documents")
        #expect(PatientHistoryPresentation.title(document) == "Pedido de exames.pdf")
        // A text document that merely mentions a transcript is still a document.
        #expect(PatientHistoryPresentation.kind(of: entry("Ficha de atendimento.txt", asset: true)) == "documents")
        #expect(PatientHistoryPresentation.kind(of: entry("Consulta", asset: false, media: nil)) == "encounters")
    }

    @Test("the IPS count on the page matches the items awaiting review, and is absent without an IPS")
    func ipsPendingCount() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ips-count-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try SyntheticReleaseSeeder().seed(in: root, at: Date())
        let patient = try #require(vault.patients.first)
        let context = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                            vaultURL: vault.url, authorizationURL: root)
        let store = PatientWikiStore()
        let summary = try #require(try store.load(for: patient).summary)
        let sources = try PatientWikiContext.load(context: context,
            corrections: try store.load(for: patient).corrections?.markdown ?? "")
        let reviews = try? store.loadReviews(for: patient).0
        let facts = PatientIPSReviewState.facts(summary: summary, reviews: reviews, context: sources)
        #expect(!facts.isEmpty)
        let expected = facts.filter { PatientIPSReviewState.isPending($0, reviews: reviews, context: sources) }.count
        #expect(try PatientIPSReviewState.pendingCount(patient: patient, context: context) == expected)

        let empty = FileManager.default.temporaryDirectory.appending(path: "ips-none-\(UUID())")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let created = try VaultCreator().create(in: empty, identity: .init(
            vaultID: "vlt_0198f5c0-7f36-7b65-9f31-11a0d536a21f",
            deviceID: "dev_0198f5c1-0d8f-7f8f-82a2-0e4390d41a22"), createdAt: Date())
        _ = try PatientCreator().createRegistered(in: created.url,
            identity: .init(patientID: "pt_0198f5c2-0000-7000-8000-000000000001"),
            input: .init(fullName: "Ana Fictícia", preferredName: nil, birthDate: nil, contacts: [], identifiers: [], alerts: []))
        let ana = try #require(try VaultReader().open(created.url).patients.first)
        #expect(try PatientIPSReviewState.pendingCount(patient: ana, context: PatientHistoryContext(
            patientID: ana.patientID, patientName: ana.displayName, vaultURL: created.url, authorizationURL: empty)) == nil)
    }

    @Test("an answer points at the records it cites, newest first, and at nothing when it cites none")
    func pointerFollowsCitations() {
        func entry(_ id: String, _ timestamp: String) -> PatientHistoryEntry {
            PatientHistoryEntry(id: id, title: "Consulta", timestamp: timestamp, status: "Finalizada",
                                text: "texto", source: id, assetID: nil, issue: nil)
        }
        let entries = [entry("enc_a", "2026-09-02T10:00:00Z"), entry("enc_b", "2026-11-30T19:31:00Z"),
                       entry("enc_c", "2026-11-01T09:00:00Z")]
        func answer(_ text: String) -> PatientAIAnswer {
            PatientAIAnswer(result: .init(text: text, model: "synthetic", responseID: "synthetic"),
                generationID: "gen", promptVersion: AIPromptCatalog.patientHistoryOpenAI.id, sourceText: "",
                sourceFingerprint: String(repeating: "a", count: 64), entries: entries, corrections: "")
        }
        let pointer = PatientPagePointer.cited(by: answer("Sono fragmentado [F1]; queixa de sono [F2]. [F9]"),
                                               patientID: "pt_x")
        #expect(pointer?.recordIDs == ["enc_b", "enc_a"])
        #expect(pointer?.patientID == "pt_x")
        #expect(PatientPagePointer.cited(by: answer("Sem registro sobre isso."), patientID: "pt_x") == nil)
        // The same citations in a new answer still move the page.
        #expect(PatientPagePointer.cited(by: answer("[F1]"), patientID: "pt_x")
            != PatientPagePointer.cited(by: answer("[F1]"), patientID: "pt_x"))
    }

    @Test("the photo placeholder shows the first and last initials")
    func initials() {
        #expect(PatientPageView<EmptyView>.initials(of: "Rafael Pires") == "RP")
        #expect(PatientPageView<EmptyView>.initials(of: "lívia de souza monteiro") == "LM")
        #expect(PatientPageView<EmptyView>.initials(of: "Ana") == "A")
        #expect(PatientPageView<EmptyView>.initials(of: "  ") == "")
    }
}
