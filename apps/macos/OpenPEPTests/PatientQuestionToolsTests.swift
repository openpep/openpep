// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import CryptoKit
import Foundation
import Testing
@testable import OpenPEP

@MainActor
struct PatientQuestionToolsTests {
    /// A record that fits keeps the single request: one call, same input and instructions as before
    /// the reading tools existed. The digest was taken from the code before this change.
    @Test func smallContextKeepsTheSingleRequestByteForByte() async throws {
        try await withSyntheticPatient(documents: [("Exame-sintetico.txt", "Coleta 01/09/2026. Creatinina 1,0 mg/dL; ureia 35 mg/dL.")]) { context, _ in
            var calls = 0
            var sent = ""
            let answer = try await PatientQuestionService().answer(question: "Qual a última creatinina?", context: context) { input, instructions in
                calls += 1
                sent = input + "\n---\n" + instructions
                return .init(text: "Creatinina 1,0 mg/dL em 01/09/2026 [F1].", model: "synthetic", responseID: "synthetic")
            }
            #expect(calls == 1)
            #expect(Self.digest(sent) == "0f9db522e71c76f41a429a4368faf74087446f208cb7dd49401340b457035a11")
            #expect(answer.promptVersion == AIPromptCatalog.patientHistoryOpenAI.id)
        }
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A registered patient with the given text documents, imported at fixed times and ids.
    func withSyntheticPatient(documents: [(name: String, text: String)],
                              _ body: (PatientHistoryContext, PatientSummary) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "patient-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let created = Date(timeIntervalSince1970: 1_788_000_000)
        let vault = try VaultCreator().create(in: directory, identity: .init(
            vaultID: "vlt_0198f5c0-0000-7000-8000-000000000881",
            deviceID: "dev_0198f5c1-0000-7000-8000-000000000881"), createdAt: created)
        let patient = try PatientCreator().createRegistered(in: vault.url,
            identity: .init(patientID: "pt_0198f5c2-0000-7000-8000-000000000881"),
            input: .init(fullName: "Ana Fictícia", preferredName: nil, birthDate: nil, contacts: [], identifiers: [], alerts: []))
        for (index, document) in documents.enumerated() {
            let sourceURL = directory.appending(path: document.name)
            try document.text.write(to: sourceURL, atomically: true, encoding: .utf8)
            _ = try GeneralDocumentImporter().importDocument(from: sourceURL, into: patient, encounterID: nil,
                deviceID: vault.manifest.deviceID,
                identity: .init(assetID: String(format: "asset_0198f5d2-0000-7000-8000-%012d", 881_000 + index)),
                importedAt: created.addingTimeInterval(Double(index + 1) * 86_400))
        }
        let context = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
            vaultURL: vault.url, authorizationURL: vault.url, insertionEncounter: nil)
        try await body(context, try #require(try VaultReader().open(vault.url).patients.first))
    }
}
