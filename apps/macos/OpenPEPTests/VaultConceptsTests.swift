// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import OpenPEP

@Suite("Vault concept pages")
struct VaultConceptsTests {
    static let encounterID = "enc_0198f5c3-0000-7000-8000-000000000071"
    static let textHash = String(repeating: "a", count: 64)
    static let fileHash = String(repeating: "b", count: 64)
    static let patients = [
        ("pt_0198f5c2-0000-7000-8000-000000000071", "Ana Conceito Sintética"),
        ("pt_0198f5c2-0000-7000-8000-000000000072", "Bruno Conceito Sintético"),
        ("pt_0198f5c2-0000-7000-8000-000000000073", "Carla Conceito Sintética"),
    ]

    static func fact(_ patientID: String, _ kind: PatientWikiFactKind, _ label: String, date: String = "",
                     certainty: String = "unknown", coding: PatientIPSCoding? = nil) -> PatientWikiFact {
        PatientWikiFact(patientID: patientID,
            draft: PatientWikiFactDraft(kind: kind, label: label, text: "Texto sintético.", source: encounterID,
                                        quote: "Trecho sintético.", date: date, certainty: certainty),
            source: PatientWikiSource(id: encounterID, path: "content/notes/final/\(encounterID).md", sha256: textHash),
            terminology: coding)
    }

    static var hypertension: PatientIPSCoding? {
        PatientIPSTerminology.bundled?.match(label: "Hipertensão arterial", kind: .problem)
    }

    static func decision(_ code: String) -> PatientIPSCoding? {
        guard let name = PatientIPSTerminology.bundled?.names[code] else { return nil }
        return PatientIPSCoding(system: PatientIPSTerminology.system, version: PatientIPSTerminology.version, code: code,
                                display: name, mapping: "decision/openAI/synthetic-model@1", probability: 0.9)
    }

    private func patient(_ index: Int, facts: [PatientWikiFact], pages: [String: String] = [:]) -> VaultConceptPatient {
        VaultConceptPatient(patientID: Self.patients[index].0, name: Self.patients[index].1,
                            pages: ["index.md": "Índice", "summary.md": "Resumo"].merging(pages) { $1 }, facts: facts)
    }

    private func header(_ files: [String: Data], _ path: String) throws -> VaultConceptHeader {
        try conceptHeader(files, path)
    }

    // MARK: Identity

    @Test("a coded fact is identified by its SNOMED code and an uncoded one by kind and label")
    func identity() throws {
        let coding = try #require(Self.hypertension)
        let id = Self.patients[0].0
        #expect(VaultConceptKey(Self.fact(id, .problem, "Hipertensão arterial", coding: coding))?.path
                == "problemas/snomed-\(coding.code).md")
        #expect(VaultConceptKey(Self.fact(id, .medication, "Losartana  potássica 50 mg"))?.path
                == "medicamentos/losartana-potassica-50-mg.md")
        #expect(VaultConceptKey(Self.fact(id, .allergy, "Dipirona (metamizol)"))?.path == "alergias/dipirona-metamizol.md")
        // Kinds without concept pages, and labels with nothing left, get no concept.
        #expect(VaultConceptKey(Self.fact(id, .measurement, "Peso")) == nil)
        #expect(VaultConceptKey(Self.fact(id, .problem, "—")) == nil)
        // A label that reads as a code page never takes a coded concept's path.
        #expect(VaultConceptKey.slug("SNOMED 38341003") == "snomed-38341003-rotulo")
        #expect(VaultConceptKey.slug(String(repeating: "ab ", count: 60))?.count ?? 0 <= 96)
    }

    @Test("same code groups different labels and codings; same label of different kinds stays apart")
    func grouping() throws {
        let exact = try #require(Self.hypertension)
        let decision = try #require(Self.decision(exact.code))
        let files = VaultConceptBuilder.build([
            patient(0, facts: [Self.fact(Self.patients[0].0, .problem, "Hipertensão arterial", date: "2025-03-12",
                                         coding: exact)]),
            patient(1, facts: [Self.fact(Self.patients[1].0, .problem, "HAS sistêmica", date: "2024-01-02",
                                         coding: decision),
                               Self.fact(Self.patients[1].0, .problem, "Pressão alta", date: "2025-07-30",
                                         coding: decision)]),
            patient(2, facts: [Self.fact(Self.patients[2].0, .procedure, "Gesso"),
                               Self.fact(Self.patients[2].0, .allergy, "Gesso")]),
        ])
        #expect(Set(files.keys) == ["index.md", "problemas/snomed-\(exact.code).md", "procedimentos/gesso.md",
                                    "alergias/gesso.md"])
        let coded = try header(files, "problemas/snomed-\(exact.code).md")
        // The title is the doctors' label (ties by alphabetical order); the English SNOMED CT display stays in the coding.
        #expect(coded.title == "HAS sistêmica")
        #expect(coded.coding == VaultConceptCoding(system: exact.system, version: exact.version, code: exact.code,
                                                   display: exact.display))
        #expect(coded.backlinks == [
            VaultConceptBacklink(patientID: Self.patients[0].0, page: "summary.md", labels: ["Hipertensão arterial"],
                                 latestDate: "2025-03-12"),
            VaultConceptBacklink(patientID: Self.patients[1].0, page: "summary.md",
                                 labels: ["HAS sistêmica", "Pressão alta"], latestDate: "2025-07-30"),
        ])
        let markdown = String(decoding: try #require(files["problemas/snomed-\(exact.code).md"]), as: UTF8.self)
        #expect(markdown.contains("- [Ana Conceito Sintética](../../../patients/\(Self.patients[0].0)/wiki/summary.md)"
                                  + " · rótulos: Hipertensão arterial · última data: 12/03/2025"))
        #expect(try header(files, "alergias/gesso.md").backlinks.map(\.patientID) == [Self.patients[2].0])
    }

    @Test("an uncoded concept takes its most frequent label as title and links the best patient page")
    func titleAndPage() throws {
        let files = VaultConceptBuilder.build([
            patient(0, facts: [Self.fact(Self.patients[0].0, .medication, "Losartana")],
                    pages: ["medicamentos/losartana.md": "Losartana", "problemas/losartana.md": "Outra"]),
            patient(1, facts: [Self.fact(Self.patients[1].0, .medication, "losartana")],
                    pages: ["medicamentos/anti-hipertensivo.md": "LOSARTANA"]),
            patient(2, facts: [Self.fact(Self.patients[2].0, .medication, "Losartana")]),
        ])
        let page = try header(files, "medicamentos/losartana.md")
        #expect(page.title == "Losartana" && page.coding == nil)
        #expect(page.backlinks.map(\.page) == ["medicamentos/losartana.md", "medicamentos/anti-hipertensivo.md",
                                               "summary.md"])
        #expect(page.backlinks[0].latestDate == nil)
        let indexData = try #require(files["index.md"])
        let index = try #require(VaultConceptBuilder.decode(VaultConceptIndexHeader.self, from: indexData))
        #expect(index.header.concepts == [VaultConceptIndexEntry(kind: .medications, path: "medicamentos/losartana.md",
                                                                 title: "Losartana", patients: 3)])
        #expect(index.markdown.contains("## Medicamentos\n\n- [Losartana](medicamentos/losartana.md) · 3 pacientes\n"))
    }

    @Test("the same wikis give the same bytes in any order, and labels cannot break the Markdown")
    func deterministic() throws {
        let coding = try #require(Self.hypertension)
        let patients = [
            patient(0, facts: [Self.fact(Self.patients[0].0, .problem, "Hipertensão arterial", coding: coding),
                               Self.fact(Self.patients[0].0, .allergy, "Pó\n## Injetado [x](y)")]),
            patient(1, facts: [Self.fact(Self.patients[1].0, .medication, "Losartana"),
                               Self.fact(Self.patients[1].0, .problem, "Hipertensão arterial", coding: coding)]),
            patient(2, facts: [Self.fact(Self.patients[2].0, .medication, "Losartana", date: "2026-01-01")]),
        ]
        let first = VaultConceptBuilder.build(patients)
        #expect(VaultConceptBuilder.build(patients.reversed()) == first)
        #expect(VaultConceptBuilder.build(patients.map { patient in
            VaultConceptPatient(patientID: patient.patientID, name: patient.name, pages: patient.pages,
                                facts: patient.facts.reversed())
        }) == first)
        let allergy = String(decoding: try #require(first["alergias/po-injetado-x-y.md"]), as: UTF8.self)
        #expect(!allergy.contains("\n## Injetado"))
        #expect(VaultConceptBuilder.build([]) == [:])
    }

    @Test("rejected, superseded and refuted facts do not count")
    func countedFacts() throws {
        let id = Self.patients[0].0
        let kept = Self.fact(id, .problem, "Asma")
        let rejected = Self.fact(id, .problem, "Rinite")
        let refuted = Self.fact(id, .problem, "Diabetes", certainty: "refuted")
        let measurement = Self.fact(id, .measurement, "Peso")
        let summary = PatientWikiSummary(markdown: "", sourceFingerprint: Self.fileHash, model: "m",
            generatedAt: "2026-09-05T12:00:00Z", sources: [], overview: "o", exclusions: PatientWikiExclusions(),
            proposals: [kept, rejected, refuted, measurement], pageEntries: [], persistedData: Data())
        let reviews = PatientWikiReviews(patientID: id, records: [
            PatientWikiReview(fact: rejected, decision: .rejected, reviewer: "Revisora", reviewedAt: "2026-09-05T13:00:00Z"),
            PatientWikiReview(fact: kept, decision: .accepted, reviewer: "Revisora", reviewedAt: "2026-09-05T13:00:00Z"),
        ])
        #expect(VaultConceptBuilder.facts(of: summary, reviews: reviews) == [kept])
    }
}

// MARK: Store

@Suite("Vault concept store", .serialized)
struct VaultConceptStoreTests {
    @Test("rebuild publishes once, keeps bytes on a repeat, follows rejections and removed wikis")
    func rebuildLifecycle() throws {
        let fixture = try ConceptVaultFixture()
        defer { fixture.remove() }
        let coding = try #require(VaultConceptsTests.hypertension)
        try fixture.publish(0, facts: [.init(.problem, "Hipertensão arterial", coding), .init(.medication, "Losartana", nil)])
        try fixture.publish(1, facts: [.init(.problem, "Hipertensão arterial", coding)])
        let store = VaultConceptStore()
        let now = ISO8601DateFormatter().date(from: "2026-09-06T10:00:00Z")!
        #expect(try store.rebuild(vaultURL: fixture.vault.url, now: now) == .published(concepts: 2))
        let first = try fixture.concepts()
        #expect(Set(first.keys) == ["index.md", "problemas/snomed-\(coding.code).md", "medicamentos/losartana.md"])
        let page = try conceptHeader(first, "problemas/snomed-\(coding.code).md")
        #expect(page.backlinks.map(\.patientID) == [fixture.patients[0].patientID, fixture.patients[1].patientID])
        #expect(page.backlinks.map(\.page) == ["problemas/hipertensao-arterial.md", "problemas/hipertensao-arterial.md"])

        // Same wikis: nothing is written and the log does not grow.
        let log = try fixture.log()
        #expect(try store.rebuild(vaultURL: fixture.vault.url, now: now) == .unchanged)
        #expect(try fixture.concepts() == first && fixture.log() == log)
        #expect(log.components(separatedBy: "\n## ").count - 1 == 1)
        #expect(log.contains("- Conceitos: 2 · problemas 1 · alergias 0 · medicamentos 1 · procedimentos 0"))
        #expect(!log.contains("Ana") && !log.contains("Losartana"))

        // A rejection removes that patient from the concept.
        let (reviews, data) = try PatientWikiStore().loadReviews(for: fixture.patients[1])
        #expect(reviews.records.isEmpty)
        let summary = try #require(try PatientWikiStore().load(for: fixture.patients[1]).summary)
        try PatientWikiStore().saveReview(PatientWikiReview(fact: summary.proposals[0], decision: .rejected,
            reviewer: "Revisora Sintética", reviewedAt: "2026-09-06T11:00:00Z"), for: fixture.patients[1],
            expectedData: data, validateSources: {})
        #expect(try store.rebuild(vaultURL: fixture.vault.url, now: now) == .published(concepts: 2))
        let rejected = try conceptHeader(try fixture.concepts(), "problemas/snomed-\(coding.code).md")
        #expect(rejected.backlinks.map(\.patientID) == [fixture.patients[0].patientID])

        // A patient whose wiki is gone disappears; the index stays while any wiki remains.
        try fixture.removeWiki(0)
        #expect(try store.rebuild(vaultURL: fixture.vault.url, now: now) == .published(concepts: 0))
        let afterRemoval = try fixture.concepts()
        #expect(Set(afterRemoval.keys) == ["index.md"])
        try fixture.removeWiki(1)
        #expect(try store.rebuild(vaultURL: fixture.vault.url, now: now) == .published(concepts: 0))
        #expect(try fixture.concepts().isEmpty)
        #expect(try fixture.log().components(separatedBy: "\n## ").count - 1 == 4)
        #expect(try VaultReader().open(fixture.vault.url).writingAllowed)
    }

    @Test("a vault without multi-page wikis is left untouched")
    func untouched() throws {
        let fixture = try ConceptVaultFixture()
        defer { fixture.remove() }
        #expect(try VaultConceptStore().rebuild(vaultURL: fixture.vault.url) == .unchanged)
        #expect(!FileManager.default.fileExists(atPath: fixture.vault.url.appending(path: "wiki").path))
    }

    @Test("a failure before or after the swap leaves the previous concept tree whole", arguments: [
        PatientWikiWriteStep.candidateWritten, .published,
    ])
    func failedPublicationKeepsTree(step: PatientWikiWriteStep) throws {
        let fixture = try ConceptVaultFixture()
        defer { fixture.remove() }
        try fixture.publish(0, facts: [.init(.medication, "Losartana", nil)])
        try VaultConceptStore().rebuild(vaultURL: fixture.vault.url)
        let before = try fixture.tree()
        try fixture.publish(1, facts: [.init(.medication, "Atenolol", nil)])
        let failing = VaultConceptStore(faultInjector: { current in
            if current == step { throw SyntheticConceptFailure() }
        })
        #expect(throws: SyntheticConceptFailure.self) { try failing.rebuild(vaultURL: fixture.vault.url) }
        #expect(try fixture.tree() == before)
        let recovery = fixture.vault.url.appending(path: "recovery")
        #expect(try FileManager.default.contentsOfDirectory(atPath: recovery.path).isEmpty)
        #expect(try VaultConceptStore().rebuild(vaultURL: fixture.vault.url) == .published(concepts: 2))
    }

    @Test("the catalog lists a patient's concepts with the page each one points to")
    func catalog() throws {
        let fixture = try ConceptVaultFixture()
        defer { fixture.remove() }
        #expect(try VaultConceptStore().load(vaultURL: fixture.vault.url) == nil)
        try fixture.publish(0, facts: [.init(.medication, "Losartana", nil), .init(.allergy, "Dipirona", nil)])
        try VaultConceptStore().rebuild(vaultURL: fixture.vault.url)
        let catalog = try #require(try VaultConceptStore().load(vaultURL: fixture.vault.url))
        #expect(catalog.entries.map(\.path) == ["alergias/dipirona.md", "medicamentos/losartana.md"])
        #expect(catalog.concepts(of: fixture.patients[0].patientID).map(\.page) == ["summary.md",
                                                                                     "medicamentos/losartana.md"])
        #expect(catalog.concepts(of: fixture.patients[1].patientID).isEmpty)
    }
}

// MARK: Synthesis

@Suite("Vault concept synthesis", .serialized)
@MainActor
struct VaultConceptSynthesisTests {
    private let path = "medicamentos/losartana.md"
    private let now = ISO8601DateFormatter().date(from: "2026-09-07T09:00:00Z")!

    private func linkedFixture() throws -> (ConceptVaultFixture, VaultConceptPage) {
        let fixture = try ConceptVaultFixture()
        try fixture.publish(0, facts: [.init(.medication, "Losartana", nil)])
        try fixture.publish(1, facts: [.init(.medication, "Losartana", nil), .init(.allergy, "Dipirona", nil)])
        try fixture.publish(2, facts: [.init(.allergy, "Dipirona", nil)], text: "Texto de quem não está no conceito")
        try VaultConceptStore().rebuild(vaultURL: fixture.vault.url)
        let catalog = try #require(try VaultConceptStore().load(vaultURL: fixture.vault.url))
        return (fixture, try #require(catalog.pages[path]))
    }

    @Test("the request carries exactly the linked patients' pages; the answer keeps their hashes and outlives rebuilds")
    func requestAndStorage() async throws {
        let (fixture, page) = try linkedFixture()
        defer { fixture.remove() }
        let answer = #"{"text":"Uso relatado de losartana [P1] [P2]. Dose não registrada [P7].\n# Título","sources":["P1","P2"]}"#
        let requester = ScriptedWikiRequester(responses: [answer])
        try await VaultConceptSynthesizer.run(page: page, vaultURL: fixture.vault.url, authorizationURL: fixture.vault.url,
                                              requester: requester.closure, now: { [now] in now })

        let inputs = await requester.inputs
        #expect(inputs.count == 1)
        let input = inputs.first ?? ""
        #expect(input.components(separatedBy: "página medicamentos/losartana.md").count - 1 == 2)
        #expect(input.contains("[P1]") && input.contains("[P2]") && !input.contains("[P3]"))
        #expect(!input.contains("quem não está no conceito") && !input.contains("[F1]"))
        for (id, name) in VaultConceptsTests.patients {
            #expect(!input.contains(id) && !input.contains(name))
        }
        #expect(await requester.formats.count == 1)
        #expect(await requester.instructions == [AIPromptCatalog.vaultConceptSynthesis.instructions])

        let store = VaultConceptStore()
        let catalog = try #require(try store.load(vaultURL: fixture.vault.url))
        let synthesis = try #require(catalog.pages[path]?.header.synthesis)
        #expect(synthesis.text == "Uso relatado de losartana [P1] [P2]. Dose não registrada.\nTítulo")
        #expect(synthesis.promptVersion == "openpep/vault-concept-pt-BR@1" && synthesis.model == "synthetic-model")
        #expect(synthesis.generatedAt == "2026-09-07T09:00:00Z")
        #expect(synthesis.sources.map(\.patientID) == [fixture.patients[0].patientID, fixture.patients[1].patientID])
        for source in synthesis.sources {
            #expect(store.pageDigest(vaultURL: fixture.vault.url, patientID: source.patientID, page: source.page)
                    == source.sha256)
        }
        #expect(catalog.outdatedSyntheses.isEmpty)
        let markdown = String(decoding: try Data(contentsOf: fixture.vault.url.appending(path: "wiki/conceitos/\(path)")),
                              as: UTF8.self)
        #expect(markdown.contains("\n## Síntese da IA\n") && !markdown.contains("\n# Título"))
        let log = try fixture.log()
        #expect(log.contains("- Síntese da IA: conceitos/\(path) · modelo synthetic-model · prompt openpep/vault-concept-pt-BR@1"))
        #expect(!log.contains("Uso relatado"))

        // A rebuild by code keeps the synthesis byte for byte.
        #expect(try store.rebuild(vaultURL: fixture.vault.url) == .unchanged)
        // A changed patient page flags it as outdated; the text stays until the professional rewrites it.
        try fixture.publish(1, facts: [.init(.medication, "Losartana", nil)], text: "Texto sintético revisto")
        #expect(try store.rebuild(vaultURL: fixture.vault.url) == .published(concepts: 2))
        let after = try #require(try store.load(vaultURL: fixture.vault.url))
        #expect(after.pages[path]?.header.synthesis == synthesis)
        #expect(after.outdatedSyntheses[path] == ["P2: a página do paciente mudou"])
    }

    @Test("an answer without a valid citation is refused and nothing is written")
    func invalidAnswer() async throws {
        let (fixture, page) = try linkedFixture()
        defer { fixture.remove() }
        let before = try fixture.tree()
        for answer in [#"{"text":"Sem citação válida [P9].","sources":["P9"]}"#, "não é JSON"] {
            let requester = ScriptedWikiRequester(responses: [answer])
            await #expect(throws: OpenAITextIssue.invalidResponse) {
                try await VaultConceptSynthesizer.run(page: page, vaultURL: fixture.vault.url,
                    authorizationURL: fixture.vault.url, requester: requester.closure)
            }
        }
        #expect(try fixture.tree() == before)
    }

    @Test("a patient page changed while the model answers refuses the write")
    func changedDuringRequest() async throws {
        let (fixture, page) = try linkedFixture()
        defer { fixture.remove() }
        let answer = #"{"text":"Uso relatado [P1].","sources":["P1"]}"#
        let requester = ScriptedWikiRequester(responses: [answer], hooks: [1: {
            try fixture.publish(0, facts: [.init(.medication, "Losartana", nil)], text: "Mudou durante a resposta")
        }])
        await #expect(throws: PatientAIIssue.self) {
            try await VaultConceptSynthesizer.run(page: page, vaultURL: fixture.vault.url,
                authorizationURL: fixture.vault.url, requester: requester.closure)
        }
        let catalog = try #require(try VaultConceptStore().load(vaultURL: fixture.vault.url))
        #expect(catalog.pages[path]?.header.synthesis == nil)
    }

    @Test("the confirmation names every patient whose page is sent and who sends the summary instead")
    func confirmation() {
        let text = PatientWikiBrowser.synthesisConfirmation(patients: [("Bruno Conceito Sintético", true),
                                                                       ("Ana Conceito Sintética", false)])
        #expect(text.contains("Ana Conceito Sintética, Bruno Conceito Sintético (resumo).") && text.contains("OpenAI"))
        #expect(text.contains("pode conter dados do paciente"))
    }

    @Test("a patient without a page on the concept sends the wiki summary")
    func summaryFallback() async throws {
        let (fixture, _) = try linkedFixture()
        defer { fixture.remove() }
        let catalog = try #require(try VaultConceptStore().load(vaultURL: fixture.vault.url))
        let page = try #require(catalog.pages["alergias/dipirona.md"])
        #expect(page.header.backlinks.map(\.page) == ["summary.md", "summary.md"])
        let vault = try VaultReader().open(fixture.vault.url)
        let request = try VaultConceptSynthesizer.request(for: page, vault: vault)
        #expect(request.input.components(separatedBy: "página summary.md\n# Resumo\n\nResumo sintético").count - 1 == 2)
        #expect(request.sources.map(\.page) == ["summary.md", "summary.md"])
    }

    @Test("the concept list and a page with an outdated synthesis render")
    func screensRender() throws {
        let (fixture, page) = try linkedFixture()
        defer { fixture.remove() }
        let catalog = try #require(try VaultConceptStore().load(vaultURL: fixture.vault.url))
        let synthesis = VaultConceptSynthesis(text: "Uso relatado [P1].\n- Dose não registrada [P2].", model: "synthetic-model",
            promptVersion: AIPromptCatalog.vaultConceptSynthesis.id, generatedAt: "2026-09-07T09:00:00Z", sources: [])
        var header = page.header
        header.synthesis = synthesis
        let names = Dictionary(uniqueKeysWithValues: VaultConceptsTests.patients.map { ($0.0, $0.1) })
        let views: [AnyView] = [
            AnyView(VaultConceptListView(catalog: catalog) { _ in }),
            AnyView(VaultConceptPageView(page: page, names: names) { _, _ in }),
            AnyView(VaultConceptPageView(page: VaultConceptPage(path: page.path, header: header, markdown: page.markdown),
                names: names, outdated: ["P2: a página do paciente mudou"], canWriteSynthesis: true) { _, _ in }),
        ]
        for view in views {
            let hosting = NSHostingView(rootView: view.frame(width: 640, height: 600))
            hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 600)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.height > 0)
        }
    }
}

struct SyntheticConceptFailure: Error {}

struct MissingConceptPage: Error {}

func conceptHeader(_ files: [String: Data], _ path: String) throws -> VaultConceptHeader {
    guard let data = files[path], let page = VaultConceptBuilder.decode(VaultConceptHeader.self, from: data) else {
        throw MissingConceptPage()
    }
    return page.header
}

/// A vault with three registered patients whose multi-page wikis are written by the real store.
final class ConceptVaultFixture: @unchecked Sendable {
    struct Fact {
        let kind: PatientWikiFactKind
        let label: String
        let coding: PatientIPSCoding?
        init(_ kind: PatientWikiFactKind, _ label: String, _ coding: PatientIPSCoding?) {
            self.kind = kind
            self.label = label
            self.coding = coding
        }
    }

    let root: URL
    let vault: VaultSummary
    private(set) var patients: [PatientSummary] = []

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "openpep-concepts-\(UUID().uuidString)",
                                                                directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        vault = try VaultCreator().create(in: root, identity: VaultCreationIdentity(
            vaultID: "vlt_0198f5c0-0000-7000-8000-000000000771", deviceID: "dev_0198f5c1-0000-7000-8000-000000000771"),
            createdAt: ISO8601DateFormatter().date(from: "2026-09-01T12:00:00Z")!)
        for (id, name) in VaultConceptsTests.patients {
            patients.append(try PatientCreator().createRegistered(in: vault.url,
                identity: PatientCreationIdentity(patientID: id),
                input: PatientRecordInput(fullName: name, preferredName: nil, birthDate: nil, contacts: [],
                                          identifiers: [], alerts: []),
                createdAt: ISO8601DateFormatter().date(from: "2026-09-01T12:01:00Z")!))
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    /// Publishes a wiki with one page per fact, named after its label, and the facts as proposals.
    func publish(_ index: Int, facts: [Fact], text: String = "Texto sintético") throws {
        let patient = patients[index]
        let encounterID = VaultConceptsTests.encounterID
        let citation = PatientWikiCitation(label: "F1", id: encounterID, path: "content/notes/final/\(encounterID).md",
                                           sha256: VaultConceptsTests.fileHash)
        let proposals = facts.map {
            VaultConceptsTests.fact(patient.patientID, $0.kind, $0.label, date: "2026-09-02", coding: $0.coding)
        }
        let pages = facts.filter { $0.kind != .allergy }.compactMap { fact -> PatientWikiPage? in
            guard let slug = VaultConceptKey.slug(fact.label), let kind = VaultConceptKind(fact.kind) else { return nil }
            return PatientWikiPage(path: "\(kind.rawValue)/\(slug).md", title: fact.label,
                                   markdown: "# \(fact.label)\n\n\(text) [F1]", citations: [citation])
        }
        let index = "# Índice\n\n- [Resumo](summary.md)\n" + pages.map { "- [\($0.title)](\($0.path))" }.joined(separator: "\n")
        let current = try PatientWikiStore().load(for: patient).summary
        _ = try PatientWikiStore().publishWiki(for: patient, publication: PatientWikiPublication(
            summary: PatientWikiSummaryInput(markdown: "# Resumo\n\nResumo sintético [F1]",
                sourceFingerprint: VaultConceptsTests.fileHash, model: "synthetic-model",
                generatedAt: "2026-09-05T12:34:56Z",
                sources: [PatientWikiSource(id: encounterID, path: citation.path, sha256: VaultConceptsTests.textHash)],
                overview: "Resumo sintético", exclusions: PatientWikiExclusions(), proposals: proposals,
                promptVersion: AIPromptCatalog.patientWiki.id, evidenceFingerprint: VaultConceptsTests.textHash,
                citations: [citation]),
            pages: [PatientWikiPage(path: "index.md", title: "Índice", markdown: index, citations: [])] + pages,
            log: PatientWikiLogEntry(generatedAt: "2026-09-05T12:34:56Z", model: "synthetic-model",
                promptVersion: AIPromptCatalog.patientWiki.id, sourceFingerprint: VaultConceptsTests.fileHash,
                evidenceFingerprint: VaultConceptsTests.textHash, sent: [citation], pages: [], findings: [])),
            expectedSummaryData: current?.persistedData, expectedCorrectionsData: nil)
    }

    /// Leaves the patient's wiki directory empty, as before any generation.
    func removeWiki(_ index: Int) throws {
        let wiki = patients[index].url.appending(path: "wiki")
        for name in try FileManager.default.contentsOfDirectory(atPath: wiki.path) {
            try FileManager.default.removeItem(at: wiki.appending(path: name))
        }
    }

    func tree() throws -> [String: Data] {
        try PatientWikiStore().tree(at: vault.url.appending(path: "wiki"))
    }

    func concepts() throws -> [String: Data] {
        let folder = vault.url.appending(path: "wiki/conceitos")
        guard FileManager.default.fileExists(atPath: folder.path) else { return [:] }
        return try PatientWikiStore().tree(at: folder)
    }

    func log() throws -> String {
        try String(contentsOf: vault.url.appending(path: "wiki/log.md"), encoding: .utf8)
    }
}
