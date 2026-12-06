// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing
@testable import OpenPEP

/// The assistant's tools over the whole synthetic release vault: its frozen patient wikis and concept
/// pages, with one patient archived.
@MainActor
struct VaultReadToolsTests {
    final class Fixture {
        let parent: URL
        let vault: VaultSummary
        let archived: PatientSummary

        init() throws {
            parent = FileManager.default.temporaryDirectory.appending(path: "openpep-vault-tools-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            let seeded = try SyntheticReleaseSeeder().seed(in: parent, at: Date())
            let last = try #require(seeded.patients.first { $0.displayName == SyntheticPatientScenarios.patients.last?.name })
            let record = try #require(last.record)
            _ = try PatientEditor().update(patient: last, input: PatientRecordInput(fullName: record.fullName ?? "",
                preferredName: record.preferredName, birthDate: record.birthDate, contacts: record.contacts,
                identifiers: record.identifiers, alerts: record.alerts), status: .archived)
            vault = try VaultReader().open(seeded.url)
            archived = try #require(vault.patients.first { $0.patientID == last.patientID })
        }

        deinit { try? FileManager.default.removeItem(at: parent) }
    }

    @Test("patients, wiki pages, sources and concepts are read across patients with unique labels and no writes")
    func readsAcrossPatients() async throws {
        let fixture = try Fixture()
        let vault = fixture.vault
        #expect(fixture.archived.isArchived)
        let tools = VaultReadTools(vault: vault, authorizationURL: vault.url)
        #expect(tools.tools.map(\.name) == ["listar_pacientes", "listar_conceitos", "ler_conceito", "listar_paginas_wiki",
                                            "ler_pagina_wiki", "listar_fontes", "ler_fonte", "buscar_no_prontuario"])
        let active = vault.patients.filter { !$0.isArchived }
        #expect(tools.patients.count == active.count && tools.patients.map(\.label) == (1...active.count).map { "P\($0)" })
        let before = try PatientReadToolsTests.tree(vault.url)
        var outputs: [String] = []

        // Listing: active patients with name and birth date, as the question about all patients sends them.
        let listing = tools.listPatients("")
        outputs.append(listing)
        #expect(listing.hasPrefix("Pacientes ativos: \(active.count). Pacientes arquivados não são consultados."))
        for patient in active {
            #expect(listing.contains("· \(patient.displayName) · nascimento \(patient.record?.birthDate ?? "não informado")"))
        }
        let helena = try #require(tools.patients.first { $0.patient.displayName == "Helena Duarte" })
        let filtered = tools.listPatients("  HELÉNA ")
        #expect(filtered.contains("Com o filtro no nome: 1.") && filtered.contains("\(helena.label) · Helena Duarte"))
        // The filter looks at names only, never at ids or documents.
        #expect(tools.listPatients(helena.patient.patientID).contains("Com o filtro no nome: 0."))

        // The first patient read takes F1 on; the next one continues after it.
        let firstSources = try await tools.listSources(helena.label)
        outputs.append(firstSources)
        #expect(firstSources.hasPrefix("Paciente \(helena.label) · Helena Duarte.\n"))
        #expect(firstSources.contains("[F1] "))
        let helenaCount = try await tools.state.loaded(helena.patient).record.entries.count
        let caio = try #require(tools.patients.first { $0.patient.displayName == "Caio Nascimento" })
        let wikiList = try await tools.listWikiPages(caio.label)
        outputs.append(wikiList)
        #expect(wikiList.hasPrefix("Paciente \(caio.label) · Caio Nascimento.\n"))
        #expect(wikiList.contains("correções do profissional") || wikiList.contains("Correções do profissional"))
        #expect(wikiList.contains("Wiki de IA deste paciente"))
        // Corrections come with the first reading of a patient only, and always with its sources.
        let again = try await tools.listWikiPages(caio.label)
        #expect(!again.contains("orreções do profissional"))
        let caioSources = try await tools.listSources(caio.label)
        outputs.append(caioSources)
        #expect(caioSources.contains("orreções do profissional") && caioSources.contains("[F\(helenaCount + 1)] "))
        #expect(!caioSources.contains("[F1] "))
        let read = try await tools.readSource("F\(helenaCount + 1)", start: 0, limit: 200)
        outputs.append(read)
        #expect(read.hasPrefix("Paciente \(caio.label) · Caio Nascimento.\n[F\(helenaCount + 1)] "))
        let summary = try await tools.readWikiPage(caio.label, "summary.md")
        outputs.append(summary)
        #expect(summary.contains("Página summary.md"))
        let cited = summary.matches(of: /\[F(\d+)\]/).compactMap { Int($0.1) }
        #expect(cited.allSatisfy { $0 > helenaCount })

        // Unknown labels, patients and paths are refused; nothing outside a patient's wiki is reachable.
        for label in ["F0", "F99999", "P1", "", "F\(helenaCount + 1000)"] {
            await #expect(throws: OpenAIToolFailure.self) { _ = try await tools.readSource(label, start: nil, limit: nil) }
        }
        for (patient, path) in [(caio.label, "../index.md"), (caio.label, "/etc/hosts"),
                                (caio.label, "../../\(helena.patient.patientID)/wiki/summary.md"),
                                (caio.label, "conceitos/index.md"), ("P999", "summary.md"),
                                (fixture.archived.patientID, "summary.md"), (fixture.archived.displayName, "summary.md")] {
            await #expect(throws: OpenAIToolFailure.self) { _ = try await tools.readWikiPage(patient, path) }
        }

        // Concept pages: patients by computed backlinks, named by the app, archived ones left out.
        let concepts = try await tools.listConcepts("todos")
        outputs.append(concepts)
        #expect(concepts.hasPrefix("Conceitos ("))
        let paths = concepts.split(separator: "\n").dropFirst().compactMap { line -> String? in
            line.hasPrefix("- ") ? String(line.dropFirst(2).split(separator: " ").first ?? "") : nil
        }
        #expect(!paths.isEmpty)
        let problems = try await tools.listConcepts("problemas")
        #expect(problems.split(separator: "\n").dropFirst().allSatisfy { $0.hasPrefix("- problemas/") })
        let concept = try await tools.readConcept(try #require(paths.first))
        outputs.append(concept)
        #expect(concept.contains("Pacientes ativos cujas wikis de IA mencionam o conceito"))
        #expect(concept.contains(/- P\d+ · .+ · página da wiki:/))
        for path in ["../../patients/\(helena.patient.patientID)/wiki/summary.md", "problemas/inexistente.md", "index.md",
                     "/etc/hosts", ""] {
            await #expect(throws: OpenAIToolFailure.self) { _ = try await tools.readConcept(path) }
        }

        // A search over every patient says how many matched and labels passages with this run's numbers.
        let everywhere = try await tools.search("consulta", patient: "")
        outputs.append(everywhere)
        #expect(everywhere.hasPrefix("Termo em "))
        #expect(everywhere.contains("pacientes ativos; trechos de"))
        let one = try await tools.search("consulta", patient: helena.label)
        #expect(one.hasPrefix("Paciente \(helena.label) · Helena Duarte.\n"))
        await #expect(throws: OpenAIToolFailure.self) { _ = try await tools.search("a", patient: "") }

        // No vault ids, archived patients or registration outside the listing.
        for output in outputs {
            #expect(!output.contains("pt_0") && !output.contains(fixture.archived.displayName))
        }
        for output in outputs where output != listing {
            for patient in active {
                if let birth = patient.record?.birthDate { #expect(!output.contains(birth)) }
            }
        }

        // The run's record keeps ids and paths only, in reading order.
        let log = await tools.state.log()
        #expect(log.patients.first?.patientID == helena.patient.patientID)
        #expect(log.patients.contains { $0.patientID == caio.patient.patientID && $0.wikiPages == ["summary.md"] })
        #expect(log.patients.first { $0.patientID == caio.patient.patientID }?.readSourceIDs.count == 1)
        #expect(log.conceptPages == [try #require(paths.first)])

        // Read-only: the vault is the same, byte for byte, and still matches what was read.
        #expect(try PatientReadToolsTests.tree(vault.url) == before)
        try await tools.revalidate()

        // A new document for a patient already read makes the run stale.
        let url = fixture.parent.appending(path: "Exame-novo-sintetico.txt")
        try "Exame sintético novo.".write(to: url, atomically: true, encoding: .utf8)
        _ = try GeneralDocumentImporter().importDocument(from: url, into: caio.patient, encounterID: nil,
            deviceID: vault.manifest.deviceID, identity: try .generate(at: Date()), importedAt: Date())
        await #expect(throws: PatientAIIssue.self) { try await tools.revalidate() }
    }

    @Test("past the cap of patients read, a patient is refused and a search names the others without text")
    func patientCap() async throws {
        let fixture = try Fixture()
        let tools = VaultReadTools(vault: fixture.vault, authorizationURL: fixture.vault.url, maximumOpenedPatients: 2)
        _ = try await tools.listSources("P1")
        _ = try await tools.listWikiPages("P2")
        // Already read patients stay available.
        _ = try await tools.listSources("P1")
        await #expect(throws: OpenAIToolFailure.self) { _ = try await tools.listSources("P3") }
        let found = try await tools.search("consulta", patient: "")
        let lines = found.split(separator: "\n")
        let matchedLine = try #require(lines.first)
        #expect(matchedLine.contains("Sem trechos, por limite de pacientes lidos nesta pergunta"))
        // Passages only from the two patients already read.
        let shown = lines.dropFirst().filter { $0.hasPrefix("P") }.compactMap { $0.split(separator: " ").first.map(String.init) }
        #expect(!shown.isEmpty && Set(shown).isSubset(of: ["P1", "P2"]))
        #expect(matchedLine.contains("trechos de \(shown.count)."))
        #expect(await tools.state.log().patients.count == 2)
    }
}
