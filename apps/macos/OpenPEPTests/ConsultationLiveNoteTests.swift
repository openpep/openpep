// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI
import Testing
@testable import OpenPEP

@MainActor
struct ConsultationLiveNoteTests {
    @Test("the live note and the recording card fit wide, compact and the side panel in both themes")
    func rendersLiveNoteAndRecordingCard() async throws {
        let session = try recordingSession()
        #expect(session.acceptsDoctorNotes)

        for (name, width, height, scheme) in [
            ("note-wide-dark", 900.0, 520.0, ColorScheme.dark),
            ("note-compact-light", 520.0, 560.0, ColorScheme.light),
        ] {
            try await render(ConsultationLiveNote(session: session, minimumHeight: 420),
                             name: name, width: width, height: height, scheme: scheme)
        }
        for (name, scheme) in [("card-dark", ColorScheme.dark), ("card-light", ColorScheme.light)] {
            try await render(ConsultationRecordingCard(session: session, onResume: {}),
                             name: name, width: 360, height: 170, scheme: scheme)
        }
        session.shutdown()
    }

    private func recordingSession() throws -> EncounterTranscriptionSession {
        let fixtureURL = repositoryRoot.appending(
            path: "fixtures/progressive-summary-work-v2/valid/incremental/work.json"
        )
        var work = try ProgressiveConsultationWorkStore().decode(data: Data(contentsOf: fixtureURL))
        work.status = .recording
        work.capture.status = .recording
        work.capture.endedAt = nil
        work.doctorNotes = "Paciente sintético parece ansioso.\nCreatinina 1,1 mg/dL em outubro."
        work.noteBlocks = ConsultationNoteBlocks.standard
        if var summary = work.summary, !summary.items.isEmpty {
            summary.items[0].block = 1
            work.summary = summary
        }
        let data = try ProgressiveConsultationWorkStore().encode(work)
        let binding = EncounterTranscriptionBinding(
            vaultURL: repositoryRoot, vaultID: work.vaultID, patientID: work.patientID,
            encounterID: work.encounterID, patientName: "Ana Sintética"
        )
        let session = EncounterTranscriptionSession()
        #expect(session.prepare(
            binding: binding,
            onPersist: { _, _, _ in },
            onLoadWork: { (work, data) },
            onPersistWork: { _, _ in data }
        ))
        return session
    }

    private func render(_ view: some View, name: String, width: Double, height: Double,
                        scheme: ColorScheme) async throws {
        let root = view
            .frame(width: width, height: height, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme)
        let hostingView = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = hostingView
        window.orderFront(nil)
        hostingView.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        #expect(hostingView.fittingSize.width <= width)
        #expect(hostingView.fittingSize.height <= height)
        try writeSnapshotIfRequested(hostingView, name: name)
        window.orderOut(nil)
    }

    private var repositoryRoot: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func writeSnapshotIfRequested(_ view: NSView, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] else { return }
        let outputURL = URL(filePath: directory).appending(path: "consultation-live-\(name).png")
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            Issue.record("Não foi possível criar a imagem da interface")
            return
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            Issue.record("Não foi possível codificar a imagem da interface")
            return
        }
        try png.write(to: outputURL, options: .atomic)
    }
}
