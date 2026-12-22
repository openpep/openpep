// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI
import Testing
import Vision
@testable import OpenPEP

@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENPEP_ASSISTANT_UI_TESTS"] == "1"))
@MainActor struct AssistantResultsLayoutTests {
    @Test func filteredListActuallyDisplaysCandidates() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "assistant-results-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = try VaultCreator().create(in: directory, identity: .init(
            vaultID: "vlt_0198f5c0-7f36-7b65-9f31-11a0d536a21f",
            deviceID: "dev_0198f5c1-0d8f-7f8f-82a2-0e4390d41a22"), createdAt: Date())
        for (index, name) in ["Ana Fictícia", "José Sintético", "José Sintético", "Outro Exemplo"].enumerated() {
            _ = try PatientCreator().createRegistered(in: vault.url,
                identity: .init(patientID: "pt_0198f5c2-0000-7000-8000-00000000000\(index + 1)"),
                input: .init(fullName: name, preferredName: nil, birthDate: "199\(index)-01-01", contacts: [], identifiers: [], alerts: []))
        }
        let loaded = try VaultReader().open(vault.url)
        let suite = "assistant-results-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: AITextSettings.enabledKey)
        defaults.set(false, forKey: AITextSettings.autoWikiKey)
        for (query, expectedName, count, history) in [
            ("Ana Fictícia", "Ana Fictícia", 1, false),
            ("José Sintético", "José Sintético", 2, false),
            ("José Sintetco", "José Sintético", 2, false),
            ("José Sintético", "José Sintético", 2, true)
        ] {
            let matches = AssistantPatientMatches.resolve(query, in: loaded.patients)
            let filter = AssistantPatientFilter(query: query, matches: matches, opensHistory: history)
            #expect(filter.patientIDs.count == count)
            let root = ContentView(previewVault: loaded, previewPatientID: nil, previewAssistantFilter: filter)
                .frame(width: 1000, height: 820)
                .background(Color(nsColor: .windowBackgroundColor))
                .preferredColorScheme(.light).defaultAppStorage(defaults)
            let host = NSHostingView(rootView: root)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 820), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host; window.appearance = NSAppearance(named: .aqua); window.orderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = try #require(bitmap.cgImage)
            // Check rendered rows: the reported regression passed model tests
            // but drew no candidates. This request is local and sees synthetic pixels only.
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["pt-BR"]
            try VNImageRequestHandler(cgImage: image).perform([request])
            let labels = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                .map { $0.precomposedStringWithCanonicalMapping }
            #expect(labels.contains { $0.contains(expectedName) })
            #expect(!labels.contains { $0.contains("Outro Exemplo") })
            if expectedName == "José Sintético" {
                #expect(!labels.contains { $0.contains("Ana Fictícia") })
                // Exclude the search field; name and age may be separate OCR observations.
                let visibleNames = (request.results ?? []).filter {
                    $0.boundingBox.midY < 0.84 &&
                    $0.topCandidates(1).first?.string.precomposedStringWithCanonicalMapping.contains("José Sintético") == true
                }
                #expect(visibleNames.count == 2)
            }
            if history { #expect(labels.filter { $0.contains("Ver histórico") }.count == 2) }
            if let output = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] {
                let path = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
                try #require(bitmap.representation(using: NSBitmapImageRep.FileType.png, properties: [:])).write(to: path.appending(path: "assistant-results-\(query)-\(history ? "history" : "patient").png"))
            }
        }
    }
    @Test func answerShowsWithoutSourcesOrReviewLabel() async throws {
        let session = AssistantSession(), voice = AssistantVoiceSession()
        let patient = PatientSummary(patientID: "synthetic", url: URL(fileURLWithPath: "/synthetic"),
                                     record: nil, rawAssets: [], encounters: [])
        session.prompt = "Como está a função renal deste paciente?"
        session.submit(interpret: { _ in .askPatient("") },
            resolve: { _ in .init(patients: [patient], approximate: false) }, navigate: { _, _ in Issue.record("Unexpected navigation") },
            answer: { _, _, _ in syntheticAssistantAnswer() })
        while session.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        _ = try #require(session.answer)
        let suite = "assistant-answer-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: AITextSettings.enabledKey)
        defaults.set(true, forKey: AITextSettings.assistantEnabledKey)
        let host = NSHostingView(rootView: AssistantView(session: session, voice: voice,
            contextLabel: "Ana Fictícia", startVoice: {}, submit: {}, close: {}, settings: {})
            .defaultAppStorage(defaults).preferredColorScheme(.light)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 650),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host; window.appearance = NSAppearance(named: .aqua); window.orderFront(nil)
        defer { window.orderOut(nil) }
        for mode in ["answer"] {
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate; request.recognitionLanguages = ["pt-BR"]
            try VNImageRequestHandler(cgImage: #require(bitmap.cgImage)).perform([request])
            let labels = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ").precomposedStringWithCanonicalMapping
            #expect(labels.contains("Enviar") && !labels.contains("Busca comum") && !labels.contains("OpenAI"))
            #expect(!labels.contains("Ver fontes") && !labels.contains("Proposta para revisão"))
            #expect(labels.contains("1,0 mg/dL"))
            if let output = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] {
                let path = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: path.appending(path: "assistant-\(mode).png"))
            }
        }
    }

}

extension AssistantResultsLayoutTests {
    /// The panel reads as a conversation in the real window: requests in order, the answer
    /// growing downward in place, and the request field fixed at the bottom throughout.
    @Test(arguments: [ColorScheme.light, .dark])
    func conversationGrowsDownwardInTheRealWindow(scheme: ColorScheme) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "assistant-conversation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = try VaultCreator().create(in: directory, identity: .init(
            vaultID: "vlt_0198f5c0-7f36-7b65-9f31-11a0d536a21f",
            deviceID: "dev_0198f5c1-0d8f-7f8f-82a2-0e4390d41a22"), createdAt: Date())
        _ = try PatientCreator().createRegistered(in: vault.url,
            identity: .init(patientID: "pt_0198f5c2-0000-7000-8000-000000000001"),
            input: .init(fullName: "Ana Fictícia", preferredName: nil, birthDate: "1990-01-01", contacts: [], identifiers: [], alerts: []))
        let loaded = try VaultReader().open(vault.url)
        let ana = try #require(loaded.patients.first)
        let suite = "assistant-conversation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for key in [AITextSettings.enabledKey, AITextSettings.assistantEnabledKey] { defaults.set(true, forKey: key) }
        defaults.set(false, forKey: AITextSettings.autoWikiKey)

        let controller = AssistantPanelController()
        controller.show(submit: {})
        let root = ContentView(previewVault: loaded, previewPatientID: ana.patientID, previewAssistant: controller)
            .frame(width: 1100, height: 760).background(Color(nsColor: .windowBackgroundColor))
            .preferredColorScheme(scheme).defaultAppStorage(defaults)
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.orderFront(nil)
        controller.owner = window
        defer { controller.session.cancel(); window.orderOut(nil) }
        let context = AssistantRequestContext(patientID: ana.patientID, patientName: ana.displayName)

        func answer(_ text: String) -> PatientAIAnswer {
            let base = syntheticAssistantAnswer()
            return PatientAIAnswer(result: .init(text: text, model: "synthetic", responseID: "synthetic"),
                generationID: base.generationID, promptVersion: base.promptVersion, sourceText: base.sourceText,
                sourceFingerprint: base.sourceFingerprint, entries: base.entries, corrections: "")
        }
        func send(_ request: String, _ reply: @escaping AssistantSession.Answer) {
            controller.session.prompt = request
            controller.session.submit(interpret: { _ in .askPatient("") },
                resolve: { _ in .init(patients: [ana], approximate: false) }, navigate: { _, _ in },
                answer: reply, context: context)
        }
        func composerFrame() throws -> NSRect {
            func find(_ view: NSView) -> NSView? {
                view is AssistantPromptEditor.PromptTextView ? view : view.subviews.lazy.compactMap(find).first
            }
            let editor = try #require(find(host))
            return try #require(editor.enclosingScrollView).convert(editor.enclosingScrollView!.bounds, to: nil)
        }
        func screen() async throws -> [(text: String, midY: CGFloat)] {
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate; request.recognitionLanguages = ["pt-BR"]
            try VNImageRequestHandler(cgImage: #require(bitmap.cgImage)).perform([request])
            return (request.results ?? []).compactMap { observation in
                observation.topCandidates(1).first.map {
                    ($0.string.precomposedStringWithCanonicalMapping, observation.boundingBox.midY * host.bounds.height)
                }
            }
        }
        func y(of text: String, in lines: [(text: String, midY: CGFloat)]) -> CGFloat? {
            lines.first { $0.text.contains(text) }?.midY
        }
        func conversationScroll() throws -> NSScrollView {
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            return try #require(all(host).compactMap { $0 as? NSScrollView }.first {
                !($0.documentView is AssistantPromptEditor.PromptTextView) &&
                    $0.convert($0.bounds, to: nil).minX >= host.bounds.width - 361 && $0.bounds.height > 200
            })
        }
        func scrollConversation(toTop: Bool) throws {
            let scroll = try conversationScroll(), clip = scroll.contentView
            let document = try #require(scroll.documentView)
            let top = document.isFlipped ? 0 : document.bounds.height - clip.bounds.height
            let bottom = document.isFlipped ? document.bounds.height - clip.bounds.height : 0
            clip.scroll(to: NSPoint(x: 0, y: toTop ? top : bottom)); scroll.reflectScrolledClipView(clip)
        }

        send("Resuma este paciente") { _, _, _ in answer("Consulta sintética sem queixas novas [F1].") }
        try await until { !controller.session.isBusy }
        let composer = try composerFrame()

        let first = "**Pressão arterial:** 130/85 mmHg [F1].", second = "Sem uso de `AINE` registrado [F1]."
        let gate = AssistantResultsGate()
        send("Como está a pressão?") { _, _, progress in
            await progress(first + "\n\n")
            await gate.wait()
            await progress(first + "\n\n" + second)
            await gate.wait()
            return answer(first + "\n\n" + second)
        }
        try await until { controller.session.streamingText != nil && gate.continuation != nil }
        let writing = try await screen()
        let firstLine = try #require(y(of: "Pressão arterial: 130/85", in: writing))
        let older = try #require(y(of: "Resuma este paciente", in: writing))
        let newer = try #require(y(of: "Como está a pressão?", in: writing))
        // Vision measures from the bottom: earlier turns sit higher on screen.
        #expect(older > newer && newer > firstLine)
        #expect(y(of: "Pensando", in: writing) != nil && y(of: "Sem uso de", in: writing) == nil)

        gate.resume()
        try await until { controller.session.streamingText?.contains("AINE") == true && gate.continuation != nil }
        let grown = try await screen()
        let grownFirst = try #require(y(of: "Pressão arterial: 130/85", in: grown))
        let grownSecond = try #require(y(of: "Sem uso de AINE registrado", in: grown))
        #expect(abs(grownFirst - firstLine) <= 2 && grownSecond < grownFirst)

        gate.resume()
        try await until { controller.session.answer != nil && !controller.session.isBusy }
        let done = try await screen()
        #expect(abs(try #require(y(of: "Pressão arterial: 130/85", in: done)) - firstLine) <= 2)
        #expect(abs(try #require(y(of: "Sem uso de AINE registrado", in: done)) - grownSecond) <= 2)
        #expect(done.contains { $0.text.contains("Trabalhou por") } && !done.contains { $0.text.contains("Pensando") })
        // Only the answer's lines: OCR may read the panel's sparkles icon as "**".
        #expect(!done.contains { $0.text.contains("F1") })
        #expect(!done.contains { ($0.text.contains("Pressão") || $0.text.contains("AINE")) && ($0.text.contains("*") || $0.text.contains("`")) })
        #expect(try composerFrame() == composer)
        // The send button is drawn whole, not under the alpha bar at the window's bottom.
        #expect(done.contains { $0.text == "Enviar" })
        #expect(composer.maxY < done.compactMap { $0.text.contains("Sem uso de AINE") ? $0.midY : nil }.min() ?? 0)

        // An answer longer than the panel: the view follows its end, a reader who scrolls up
        // stays where they are, and the text does not move when the answer is complete.
        let lines = (1...36).map { "Evolução sintética número \($0) sem intercorrências." }
        let long = AssistantResultsGate()
        send("Resuma o histórico") { _, _, progress in
            for count in [24, 30, 36] {
                await progress(lines.prefix(count).joined(separator: "\n\n"))
                await long.wait()
            }
            return answer(lines.joined(separator: "\n\n"))
        }
        try await until { controller.session.streamingText != nil && long.continuation != nil }
        let following = try await screen()
        #expect(y(of: "número 24 sem", in: following) != nil && y(of: "Resuma este paciente", in: following) == nil)
        long.resume()
        try await until { controller.session.streamingText?.contains("número 30") == true && long.continuation != nil }
        #expect(y(of: "número 30 sem", in: try await screen()) != nil)
        try scrollConversation(toTop: true)
        let top = try #require(y(of: "Resuma este paciente", in: try await screen()))
        long.resume()
        try await until { controller.session.streamingText?.contains("número 36") == true && long.continuation != nil }
        #expect(abs((y(of: "Resuma este paciente", in: try await screen()) ?? 0) - top) <= 2)
        try scrollConversation(toTop: false)
        let last = try #require(y(of: "número 36 sem", in: try await screen()))
        long.resume()
        try await until { controller.session.answer != nil && !controller.session.isBusy }
        let ended = try await screen()
        #expect(abs((y(of: "número 36 sem", in: ended) ?? 0) - last) <= 2)
        if let output = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: output), withIntermediateDirectories: true)
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: output).appending(path: "assistant-conversation-\(scheme == .dark ? "dark" : "light").png"))
        }
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func wikiReadingShowsNoSourceMarkersAndKeepsSourcesCollapsed(scheme: ColorScheme) async throws {
        let snapshot = try syntheticLocalWikiReading()
        let host = NSHostingView(rootView: AssistantWikiReadingView(snapshot: snapshot, source: .constant(nil))
            .padding(16).frame(width: 360).preferredColorScheme(scheme)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate; request.recognitionLanguages = ["pt-BR"]
        try VNImageRequestHandler(cgImage: #require(bitmap.cgImage)).perform([request])
        let labels = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ").precomposedStringWithCanonicalMapping
        #expect(labels.contains("Leitura inteiramente sintética") && labels.contains("Ver fontes"))
        #expect(!labels.contains("F1") && !labels.contains("Consulta inteiramente sintética"))
    }

    /// Draws the view and reads its text until every one of `texts` shows up: each part of the page
    /// loads on its own in the background and can take over a second, so a fixed wait raced them.
    /// After the deadline, returns the last reading for the expectations to fail on.
    private func rendered(_ host: NSView, showing texts: [String]) async throws -> (bitmap: NSBitmapImageRep, labels: String) {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while true {
            try await Task.sleep(for: .milliseconds(250))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate; request.recognitionLanguages = ["pt-BR"]
            try VNImageRequestHandler(cgImage: #require(bitmap.cgImage)).perform([request])
            let labels = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ").precomposedStringWithCanonicalMapping
            if texts.allSatisfy({ labels.contains($0) }) || ContinuousClock.now >= deadline { return (bitmap, labels) }
        }
    }

    /// The patient page names the patient and opens records and IPS in place, offline.
    @Test func patientPageShowsIdentityAndBothSections() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "patient-page-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try SyntheticReleaseSeeder().seed(in: root, at: Date())
        let patient = try #require(vault.patients.first)
        let suite = "patient-page-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: AITextSettings.enabledKey)
        defaults.set(false, forKey: AITextSettings.autoWikiKey)
        let context = PatientHistoryContext(patientID: patient.patientID, patientName: patient.displayName,
                                            vaultURL: vault.url, authorizationURL: root)
        // A saved opening is shown as is, even with AI off: nothing is sent to show it.
        try PatientWikiStore().saveOverview(PatientOverview(schema: PatientOverview.currentSchema,
            patientID: patient.patientID, sourceFingerprint: String(repeating: "d", count: 64),
            promptVersion: AIPromptCatalog.patientOverview.id, model: "synthetic-model",
            generatedAt: "2026-12-01T12:00:00Z",
            sources: [PatientWikiSource(id: "a", path: "a", sha256: String(repeating: "0", count: 64))],
            summary: .init(text: "Arquiteta de 34 anos com cefaleia recorrente ligada a prazos e sono curto. Avaliação oftalmológica indicada e ainda não realizada.", sources: ["F1"]),
            pending: [.init(text: "Resultado da avaliação oftalmológica", sources: ["F1"])]),
            for: patient, expectedData: nil, validateSources: {})
        for section in PatientPageSection.allCases {
            let host = NSHostingView(rootView: PatientPageView(patient: patient, context: context, canWrite: true,
                section: .constant(section), onEdit: {}, onBack: {}, onOpenEntry: { _ in },
                onAsk: { _ in }) { Button("Atender") {} }
                .defaultAppStorage(defaults).preferredColorScheme(.light)
                .background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 820),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host; window.appearance = NSAppearance(named: .aqua); window.orderFront(nil)
            defer { window.orderOut(nil) }
            // What each section shows only after its records are read from disk.
            let loaded = switch section {
            case .summary: ["Assuntos", "Visão geral", "1 assunto"]
            case .records: ["Opções de leitura", "Transcrições"]
            case .ips: ["Medicamentos", "Alergias não informadas"]
            }
            let (bitmap, labels) = try await rendered(host, showing: loaded + ["Pendências", "Resumo por IA"])
            #expect(labels.contains(patient.displayName))
            #expect(labels.contains("CPF") && labels.contains("Atender") && labels.contains("Pacientes"))
            if section == .records {
                // One field: typing filters the records, Enter or "Perguntar" asks the assistant.
                #expect(labels.contains("perguntar ao assistente") && labels.contains("Perguntar"))
            }
            #expect(labels.contains("Resumo completo") && labels.contains("Consultas e documentos") && labels.contains("IPS"))
            #expect(labels.contains("Pendências") && labels.contains("Resumo por IA"))
            switch section {
            case .summary:
                // The seeded demo has subject pages: the reader opens on the overview, with the subjects aside.
                #expect(labels.contains("Assuntos") && labels.contains("Visão geral") && labels.contains("1 assunto"))
                #expect(!labels.contains("Aprovar e exportar") && !labels.localizedCaseInsensitiveContains("wiki"))
            case .records: #expect(labels.contains("Opções de leitura"))
            case .ips:
                #expect(labels.contains("Medicamentos") && labels.contains("Alergias não informadas") && !labels.contains("Assuntos"))
                // Export, versions and approval sit behind one icon; no status block above the boxes.
                #expect(!labels.contains("não aprovado") && !labels.contains("Aprovar e exportar") && !labels.contains("Dados não incluídos"))
            }
            if section == .ips {
                // The section button already names the IPS: no second frame title on the page.
                #expect(!labels.contains("Resumo Internacional do Paciente"))
                #expect(labels.contains("alergias e exames"))
            }
            if section == .records {
                // Questions about the records go to the assistant, not to a second AI box.
                #expect(labels.contains("Transcrições") && !labels.contains("Consultar registros com IA"))
            }
            if let output = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] {
                let directory = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try #require(bitmap.representation(using: .png, properties: [:]))
                    .write(to: directory.appending(path: "patient-page-\(section.rawValue).png"))
            }
        }
        // An exported version, picked from the export icon, reads alone with a way back to the current IPS.
        let latest = try #require(PatientIPSInspector().publications(patientURL: patient.url).last)
        let versionHost = NSHostingView(rootView: PatientIPSVersionView(patient: patient, context: context,
            selectedVersion: .constant(latest.version))
            .frame(width: 1000).preferredColorScheme(.light).background(Color(nsColor: .windowBackgroundColor)))
        let versionWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled], backing: .buffered, defer: false)
        versionWindow.contentView = versionHost; versionWindow.appearance = NSAppearance(named: .aqua); versionWindow.orderFront(nil)
        defer { versionWindow.orderOut(nil) }
        let (versionBitmap, versionLabels) = try await rendered(versionHost, showing: ["IPS versão \(latest.version)", "Medicamentos"])
        #expect(versionLabels.contains("IPS versão \(latest.version)") && versionLabels.contains("Voltar ao IPS atual")
                && versionLabels.contains("Exportar cópia") && versionLabels.contains("Medicamentos"))
        if let output = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] {
            try #require(versionBitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: output).appending(path: "patient-page-ips-version.png"))
        }
    }

    @Test func wikiIsReadableOfflineAndHasPatientPicker() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "wiki-browser-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try SyntheticReleaseSeeder().seed(in: root, at: Date())
        let patient = try #require(vault.patients.first)
        let before = try #require(PatientWikiStore().load(for: patient).summary).persistedData
        let suite = "wiki-browser-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: AITextSettings.enabledKey)
        defaults.set(true, forKey: AITextSettings.autoWikiKey)
        for patientID in [nil, patient.patientID] as [String?] {
            let host = NSHostingView(rootView: PatientWikiBrowser(vault: vault, authorizationURL: root,
                initialPatientID: patientID, onClose: {}).defaultAppStorage(defaults)
                .preferredColorScheme(.light).background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 800),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host; window.appearance = NSAppearance(named: .aqua); window.orderFront(nil)
            defer { window.orderOut(nil) }
            let (bitmap, labels) = try await rendered(host, showing: [patient.displayName]
                + (patientID == nil ? ["Escolha um paciente"] : ["Assuntos", "Visão geral"]))
            // Text recognition may return the window title in lower case.
            #expect(labels.contains("Resumo completo") && labels.contains("Fechar"))
            #expect(!labels.localizedCaseInsensitiveContains("wiki"))
            #expect(labels.contains(patient.displayName))
            #expect(labels.contains(patientID == nil ? "Escolha um paciente" : "Visão geral"))
            if patientID != nil {
                // A patient opened here shows the full summary to read, not the IPS review.
                #expect(labels.contains("Assuntos") && !labels.contains("Aprovar e exportar"))
            }
            #expect(try PatientWikiStore().load(for: patient).summary?.persistedData == before)
            if let output = ProcessInfo.processInfo.environment["OPENPEP_UI_SNAPSHOT_DIR"] {
                let directory = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to:
                    directory.appending(path: patientID == nil ? "wiki-picker.png" : "wiki-reader.png"))
            }
        }
    }
}

@MainActor private final class AssistantResultsGate {
    var continuation: CheckedContinuation<Void, Never>?
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func resume() { let pending = continuation; continuation = nil; pending?.resume() }
}
