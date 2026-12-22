// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import PDFKit
import Testing

@testable import OpenPEP
@testable import OpenPEPDocumentos

@Suite("RELEASE-SOLO-001 synthetic integrated rehearsal")
struct SyntheticReleaseSeederTests {
  @MainActor @Test("demo registration renders a controlled prescription without manual patient corrections")
  func demoPatientCanPreviewPrescription() async throws {
    let parent = FileManager.default.temporaryDirectory.appending(path: "openpep-demo-prescription-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    let vault = try SyntheticReleaseSeeder().seed(in: parent, at: Date(timeIntervalSince1970: 1_788_195_600))
    let patient = try #require(vault.patients.first)
    var draft = CockpitPrescription(patient: patient)
    draft.tipo = "NRB"
    draft.prescriber = .init(nome: "Médico Sintético", crm: "000001", uf: "SP", cpf: "52998224725")
    draft.emitente = .init(endereco: "Rua Sintética, 200", cidade: "São Paulo", uf: "SP")
    draft.medications = [.init(nome: "Medicamento de ensaio", concentracao: "10 mg", forma: "comprimido",
      quantidade: "30", unidade: "comprimidos", posologia: "Ensaio de interface, sem orientação clínica.")]
    let rendered = try await CockpitPDFRenderer().render(draft.input())
    let pdf = try #require(PDFDocument(data: rendered.pdf))
    #expect(pdf.pageCount == 1)
    #expect(pdf.string?.contains(patient.displayName) == true)
    #expect(pdf.string?.contains("ENSAIO SINTÉTICO") == true)
  }

  @Test("seeds, backs up and restores the searchable synthetic cohort")
  func roundTripsSyntheticReleaseVault() throws {
    try withTemporaryDirectory { parent in
      let referenceDate = Date(timeIntervalSince1970: 1_788_195_600)
      let seeded = try SyntheticReleaseSeeder().seed(in: parent, at: referenceDate)
      let audioFolder = try ConsultationCaptureSettings.recordingFolder(in: seeded.url)
      let audio = Data("synthetic recording fixture".utf8)
      try audio.write(to: audioFolder.appendingPathComponent("demo.wav"))
      #expect(try VaultReader().open(seeded.url).writingAllowed)

      #expect(
        seeded.url.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL)
      #expect(seeded.patients.count == 13)
      let cpfs = seeded.patients.compactMap { $0.record?.identifiers.first(where: { $0.type == .cpf })?.value }
      #expect(cpfs.count == 13 && Set(cpfs).count == 13)
      #expect(cpfs.allSatisfy(PatientCPF.isStructurallyValid))
      for patient in seeded.patients {
        let prescription = CockpitPrescription(patient: patient)
        #expect(!prescription.paciente.documento.isEmpty)
        #expect(prescription.paciente.endereco.contains("Endereço fictício"))
        #expect(prescription.paciente.cidade == "São Paulo" && prescription.paciente.uf == "SP")
      }

      #expect(seeded.appointments.count == 39)
      #expect(seeded.unavailablePatients.isEmpty)
      #expect(seeded.unavailableAppointments.isEmpty)
      #expect(seeded.writingAllowed)
      #expect(Set(seeded.patients.map(\.displayName)) == Set(SyntheticPatientScenarios.patients.map(\.name)))
      #expect(seeded.patients.allSatisfy { !$0.displayName.localizedCaseInsensitiveContains("sintética") })
      let contacts = seeded.patients.flatMap { $0.record?.contacts ?? [] }
      let emailContacts = contacts.filter { $0.type == .email }
      #expect(emailContacts.count == 13)
      #expect(emailContacts.allSatisfy { $0.value.hasSuffix("@example.invalid") })
      let phoneContacts = contacts.filter { $0.type == .phone }
      #expect(phoneContacts.count == 13)
      #expect(phoneContacts.allSatisfy { $0.value.hasPrefix("+1 202-555-") })
      #expect(phoneContacts.filter(\.authorizedForCare).count == 10)
      #expect(seeded.patients.flatMap(\.encounters).count == 48)
      #expect(seeded.patients.flatMap(\.rawAssets).count == 13)

      let finalizations = seeded.patients.flatMap(\.encounters).map(\.finalizationStatus)
      #expect(finalizations.filter { if case .draft = $0 { true } else { false } }.isEmpty)
      #expect(finalizations.filter { if case .verified = $0 { true } else { false } }.count == 48)
      #expect(
        finalizations.compactMap { status -> Int? in
          guard case .verified(let summary) = status else { return nil }
          return summary.addenda.count
        }.reduce(0, +) == 4)
      // One demo patient carries a correction and a rejection, written like real notes.
      let notes = seeded.patients.flatMap(\.complementaryNotes)
      #expect(notes.count == 2)
      #expect(notes.compactMap(\.verified).map(\.metadata.kind) == [.correcao, .rejeicao])
      #expect(Set(seeded.patients.filter { !$0.complementaryNotes.isEmpty }.map(\.displayName)) == ["Helena Duarte"])

      for (index, scenario) in SyntheticPatientScenarios.patients.enumerated() {
        let patient = try #require(seeded.patients.first { $0.displayName == scenario.name })
        let wiki = try PatientWikiStore().load(for: patient)
        let summary = try #require(wiki.summary)
        #expect(wiki.summaryIssue == nil)
        #expect(summary.model == SyntheticPatientWikiResponses.model)
        #expect(summary.promptVersion == PatientWikiGeneration.prompt.id)
        #expect(summary.evidenceFingerprint != nil)
        #expect(summary.overview?.isEmpty == false)
        let finalLabels = summary.sources.enumerated()
          .filter { $0.element.path.hasPrefix("content/notes/final/") }.map { "[F\($0.offset + 1)]" }
        // Every finalized consultation is cited somewhere in the wiki pages.
        let wikiText = (wiki.pages ?? []).map(\.markdown).joined(separator: "\n")
        #expect(finalLabels.count == scenario.encounters.count && finalLabels.allSatisfy(wikiText.contains), "\(scenario.name)")
        let encounterIDs = Set(patient.encounters.map(\.metadata.encounterID))
        #expect(encounterIDs.isSubset(of: Set(summary.sources.map(\.id))))
        let response = SyntheticPatientWikiResponses.responses[index]
        let expectedFacts = try PatientWikiGeneration.decode(response, sourceCount: summary.sources.count).facts
        #expect(summary.proposals.count == expectedFacts.count)
        #expect(summary.proposals.contains { $0.draft.kind == .problem })
        #expect(summary.proposals.filter { [.problem, .measurement].contains($0.draft.kind) }
          .allSatisfy { !$0.draft.date.isEmpty && !$0.draft.date.hasPrefix("@") })

        // The app's own reading: the wiki is current and every proposal is an accepted IPS item.
        let reading = try PatientWikiReadingSnapshot.load(context: PatientHistoryContext(
          patientID: patient.patientID, patientName: patient.displayName,
          vaultURL: seeded.url, authorizationURL: seeded.url, insertionEncounter: nil))
        #expect(reading.freshness == .current)
        #expect(reading.reviewsIssue == nil)
        #expect(reading.acceptedIPS.count == expectedFacts.count)
        #expect(reading.conflictingAcceptedIDs.isEmpty && reading.outdatedAcceptedIDs.isEmpty)
        let reviews = try PatientWikiStore().loadReviews(for: patient).0
        #expect(reviews.records.count == expectedFacts.count)
        #expect(reviews.records.allSatisfy {
          $0.decision == .accepted && $0.reviewer == SyntheticPatientWikiResponses.reviewer
        })
        // The demo reviewer published the accepted facts as IPS v0001 through the real publisher.
        let ips = try #require(patient.ips.publication)
        #expect(ips.version == 1 && ips.publishedBy == SyntheticPatientWikiResponses.reviewer)
        #expect(ips.items.count == expectedFacts.count)
        #expect(!PatientIPSArtifact.hasUnpublishedChanges(ips, context: try PatientWikiContext.load(
          context: PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
            vaultURL: seeded.url, authorizationURL: seeded.url), corrections: ""), reviews: reviews))
      }
      #expect(SyntheticPatientWikiResponses.responses.count == SyntheticPatientScenarios.patients.count)

      #expect(Set(seeded.appointments.map(\.record.modality)) == Set(AppointmentModality.allCases))
      #expect(Set(seeded.appointments.map(\.record.status)) == Set(AppointmentStatus.allCases))
      #expect(
        Set(
          seeded.appointments.map { appointment in
            Int(appointment.record.endDate.timeIntervalSince(appointment.record.startDate) / 60)
          }) == Set([15, 30, 45, 60, 90]))
      #expect(hasOverlap(seeded.appointments))
      let overlapCount = seeded.appointments.enumerated().reduce(0) { count, item in
        count + seeded.appointments.dropFirst(item.offset + 1).filter {
          item.element.record.status != .cancelled && $0.record.status != .cancelled
            && item.element.record.startDate < $0.record.endDate
            && item.element.record.endDate > $0.record.startDate
        }.count
      }
      #expect(overlapCount == 1)
      var localCalendar = Calendar(identifier: .gregorian)
      localCalendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
      #expect(
        seeded.appointments.filter {
          localCalendar.isDate($0.record.startDate, inSameDayAs: referenceDate)
        }.count >= 10)
      #expect(
        seeded.appointments.allSatisfy {
          abs(localCalendar.dateComponents([.day], from: localCalendar.startOfDay(for: referenceDate),
              to: localCalendar.startOfDay(for: $0.record.startDate)).day ?? 99) <= 4
        })

      let sourceIndex = ClinicalSearchIndex(patients: seeded.patients)
      let queries = [
        SyntheticPatientScenarios.patients[0].name,
        SyntheticPatientScenarios.patients[9].name,
        "Ficha de atendimento",
      ]
      #expect(queries.allSatisfy { !sourceIndex.search($0).isEmpty })

      let backupURL = parent.appending(path: "release-solo-backup")
      let backup = try VaultBackupService().create(from: seeded.url, to: backupURL)
      _ = try VaultBackupService().verify(at: backupURL)
      let restoredURL = parent.appending(path: "release-solo-restored")
      _ = try VaultBackupService().restore(
        from: backupURL,
        to: restoredURL,
        expectedManifestSHA256: backup.manifestSHA256
      )
      let restored = try VaultReader().open(restoredURL)
      #expect(try Data(contentsOf: restoredURL.appending(path: "recordings/demo.wav")) == audio)
      let restoredIndex = ClinicalSearchIndex(patients: restored.patients)

      #expect(restored.patients.count == seeded.patients.count)
      #expect(restored.appointments.count == seeded.appointments.count)
      #expect(
        restored.patients.flatMap(\.encounters).count == seeded.patients.flatMap(\.encounters).count
      )
      #expect(
        restored.patients.flatMap(\.rawAssets).count == seeded.patients.flatMap(\.rawAssets).count)
      for patient in restored.patients {
        let wiki = try PatientWikiStore().load(for: patient)
        #expect(wiki.summaryIssue == nil)
        #expect(wiki.summary?.sources.count ?? 0 >= 3)
        #expect(patient.ips.publication?.data
          == seeded.patients.first { $0.patientID == patient.patientID }?.ips.publication?.data)
      }
      for query in queries {
        #expect(restoredIndex.search(query) == sourceIndex.search(query))
      }

      let exportPatient = try #require(restored.patients.first)
      let exportEncounter = try #require(exportPatient.encounters.first)
      let patientExport = try ClinicalExportService().export(
        scope: .patient(patientID: exportPatient.patientID),
        from: restored.url,
        to: parent.appending(path: "release-solo-patient-export")
      )
      let encounterExport = try ClinicalExportService().export(
        scope: .encounter(
          patientID: exportPatient.patientID,
          encounterID: exportEncounter.metadata.encounterID
        ),
        from: restored.url,
        to: parent.appending(path: "release-solo-encounter-export")
      )
      #expect(patientExport.encounterCount == 3)
      #expect(patientExport.documentCount == 1)
      #expect(encounterExport.encounterCount == 1)
      #expect(encounterExport.documentCount == 1)
    }
  }

  @Test("the frozen multi-page wiki seeds with resolved dates and clean checks on any day", arguments: [0, 41])
  func frozenWikiSeedsCleanly(daysLater: Int) throws {
    try withTemporaryDirectory { parent in
      let seededAt = Date(timeIntervalSince1970: 1_788_195_600 + Double(daysLater) * 86_400)
      let seeded = try SyntheticReleaseSeeder().seed(in: parent, at: seededAt)
      for scenario in SyntheticPatientScenarios.patients {
        let patient = try #require(seeded.patients.first { $0.displayName == scenario.name })
        let wiki = try PatientWikiStore().load(for: patient)
        let summary = try #require(wiki.summary)
        let pages = try #require(wiki.pages, "\(scenario.name)")
        #expect(wiki.pagesIssue == nil)
        #expect(pages.count >= 3, "\(scenario.name): índice, resumo e ao menos uma página de assunto")
        #expect(pages.contains { $0.path == "index.md" } && pages.contains { $0.path.contains("/") })
        // Links, citations and source files pass the same checks the screen runs.
        let state = PatientWikiSourceState.current(for: patient, pages: pages,
                                                   generationSourceIDs: Set(summary.sources.map(\.id)))
        #expect(PatientWikiLint.run(pages, state: state).isEmpty, "\(scenario.name)")
        #expect(pages.flatMap(\.citations).allSatisfy {
          PatientWikiStore().sourceFileDigest(for: patient, path: $0.path) == $0.sha256
        })
        // Dates were resolved for this seeding day.
        let text = pages.map(\.markdown).joined() + (summary.overview ?? "")
          + summary.proposals.map { $0.draft.text + $0.draft.date + $0.draft.quote }.joined()
        #expect(!text.contains("{{") && !text.contains("@F"), "\(scenario.name)")
        let log = try String(contentsOf: patient.url.appending(path: "wiki/log.md"), encoding: .utf8)
        #expect(log.contains("- Conferência: sem avisos") && log.contains("- Modelo: \(SyntheticPatientWikiResponses.model)"))
        // The frozen generation is a rebuild with the corrections it used and no invented token counts,
        // so the next saved record can be ingested.
        #expect(log.contains("- Tipo: rebuild\n") && log.contains("- Digest das correções: ") && !log.contains("Tokens"))
        let history = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                            vaultURL: seeded.url, authorizationURL: seeded.url)
        let wikiState = try PatientWikiUpdater.read(history)
        if case .upToDate = PatientWikiIngest.decide(snapshot: wikiState.snapshot, context: wikiState.context,
                                                      log: wikiState.log, mode: .automatic, fileState: nil) {
        } else {
          Issue.record("\(scenario.name): a wiki semeada não está em dia")
        }
        let reading = try PatientWikiReadingSnapshot.load(context: PatientHistoryContext(
          patientID: patient.patientID, patientName: patient.displayName,
          vaultURL: seeded.url, authorizationURL: seeded.url))
        #expect(reading.freshness == .current && !reading.wikiParagraphs.isEmpty)
      }
      // Concept pages were built by code from these wikis; a rebuild gives the same bytes.
      let catalog = try #require(try VaultConceptStore().load(vaultURL: seeded.url))
      #expect(Set(catalog.entries.map(\.kind)) == Set(VaultConceptKind.allCases))
      #expect(catalog.entries.allSatisfy { $0.path.hasPrefix($0.kind.rawValue + "/") })
      for entry in catalog.entries {
        let page = try #require(catalog.pages[entry.path])
        #expect(page.header.backlinks.count == entry.patients && entry.patients > 0)
        for link in page.header.backlinks {
          let patient = try #require(seeded.patients.first { $0.patientID == link.patientID })
          #expect(try PatientWikiStore().load(for: patient).pages?.contains { $0.path == link.page } == true)
        }
      }
      let log = try String(contentsOf: seeded.url.appending(path: "wiki/log.md"), encoding: .utf8)
      #expect(try VaultConceptStore().rebuild(vaultURL: seeded.url) == .unchanged)
      #expect(try String(contentsOf: seeded.url.appending(path: "wiki/log.md"), encoding: .utf8) == log)
      #expect(log.components(separatedBy: "\n## ").count - 1 == 1)
      #expect(try VaultReader().open(seeded.url).writingAllowed)
    }
  }

  @Test("frozen dates round-trip through offsets from the seeding day")
  func frozenDateOffsets() throws {
    let seededAt = Date(timeIntervalSince1970: 1_788_195_600)  // 2026-08-31 UTC
    let text = "Consulta em 24/08/2026 [F2]; data 2026-06-02; nascida em 05/12/1992 (1992-12-05); dose 1/2 comprimido."
    let offset = try SyntheticPatientWikiResponses.offsettingDates(text, seededAt: seededAt, birthDate: "1992-12-05")
    #expect(offset == "Consulta em {{dia:-7}} [F2]; data {{iso:-90}}; nascida em {{nascimento}} ({{nascimento-iso}}); dose 1/2 comprimido.")
    #expect(try SyntheticPatientWikiResponses.resolvingDates(offset, seededAt: seededAt, birthDate: "1992-12-05") == text)
    let later = try SyntheticPatientWikiResponses.resolvingDates(offset, seededAt: seededAt.addingTimeInterval(41 * 86_400),
                                                                 birthDate: "1992-10-12")
    #expect(later == "Consulta em 04/10/2026 [F2]; data 2026-07-13; nascida em 12/10/1992 (1992-10-12); dose 1/2 comprimido.")
  }

  private func hasOverlap(_ appointments: [AppointmentSummary]) -> Bool {
    for (index, appointment) in appointments.enumerated() {
      if appointments.dropFirst(index + 1).contains(where: {
        appointment.record.status != .cancelled
          && $0.record.status != .cancelled
          && appointment.record.startDate < $0.record.endDate
          && appointment.record.endDate > $0.record.startDate
      }) {
        return true
      }
    }
    return false
  }

  private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "openpep-release-synthetic-tests-\(UUID().uuidString.lowercased())",
      directoryHint: .isDirectory
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(root)
  }
}
