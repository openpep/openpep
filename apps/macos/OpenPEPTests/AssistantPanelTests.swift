// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI
import Testing
@testable import OpenPEP

@Suite("ASSISTANT-001 native focus and prompt keyboard", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["OPENPEP_ASSISTANT_UI_TESTS"] == "1"))
@MainActor struct AssistantPanelTests {
    /// The panel now shares the clinical window, so the prompt must keep its own undo history
    /// and hand focus back to the draft when hidden.
    @Test func promptKeepsItsOwnUndoAndReturnsFocusToDraft() async throws {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1000, height: 600),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 600))
        editor.isRichText = false; editor.allowsUndo = true
        let controller = AssistantPanelController(); controller.owner = window
        var submitted = 0
        let host = NSHostingView(rootView: PanelHost(controller: controller, submit: { submitted += 1 }))
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 600)
        let stack = NSStackView(views: [editor, host])
        stack.orientation = .horizontal; stack.distribution = .fill
        window.contentView = stack
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { controller.close(restoreFocus: false); window.orderOut(nil) }
        try await until { window.firstResponder is AssistantPromptEditor.PromptTextView }

        window.makeFirstResponder(editor)
        editor.insertText("Rascunho sintético sem quebra", replacementRange: NSRange(location: 0, length: 0))
        editor.setSelectedRange(NSRange(location: 3, length: 5))
        let text = editor.string, selection = editor.selectedRange()

        controller.show(submit: { submitted += 1 })
        try await until { window.firstResponder is AssistantPromptEditor.PromptTextView }
        let input = try #require(window.firstResponder as? NSTextView)
        #expect(input.undoManager !== editor.undoManager)
        input.insertText("Busque Ana Fictícia", replacementRange: NSRange(location: 0, length: 0))
        try sendReturn(to: window, modifiers: .shift)
        #expect(submitted == 0)
        #expect(input.string.contains("\n"))
        try sendReturn(to: window)
        #expect(submitted == 1)
        #expect(editor.string == text && editor.selectedRange() == selection)

        controller.close()
        #expect(!controller.isPresented)
        #expect(window.firstResponder === editor)
        editor.undoManager?.undo()
        #expect(editor.string.isEmpty)
        #expect(input.string.contains("Busque Ana Fictícia"))
    }

    @Test func sheetOverWindowKeepsTheRequestButRefusesNavigation() async throws {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                             styleMask: [.titled], backing: .buffered, defer: false)
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        let controller = AssistantPanelController(); controller.owner = window
        defer { controller.session.cancel(); controller.close(restoreFocus: false); window.orderOut(nil) }
        controller.show(submit: {})
        #expect(controller.canNavigate)
        controller.session.prompt = "Busque Ana Fictícia"
        controller.session.submit(interpret: { _ in
            try await Task.sleep(for: .seconds(30)); return .unsupported
        }, resolve: { _ in .init(patients: [], approximate: false) }, navigate: { _, _ in })
        #expect(controller.session.isBusy)

        window.beginSheet(sheet, completionHandler: { _ in })
        try await until { window.attachedSheet === sheet }
        #expect(controller.isPresented && !controller.canNavigate)
        #expect(controller.session.isBusy && controller.session.currentTurn?.request == "Busque Ana Fictícia")
        window.endSheet(sheet); sheet.orderOut(nil)
        try await until { window.attachedSheet == nil }
        #expect(controller.canNavigate)
    }

    @Test func homeRequestsApplyEvenWhenThePanelIsOpen() throws {
        let controller = AssistantPanelController()
        var submitted: [String] = []
        controller.show(initialPrompt: "Busque Ana Fictícia", autoSubmit: true,
                        submit: { submitted.append(controller.session.prompt) })
        #expect(submitted == ["Busque Ana Fictícia"])
        controller.show(submit: { submitted.append("unexpected") })
        #expect(submitted.count == 1)
        #expect(controller.session.prompt == "Busque Ana Fictícia")
        controller.show(initialPrompt: "Busque Bia Fictícia", autoSubmit: true,
                        submit: { submitted.append(controller.session.prompt) })
        #expect(submitted == ["Busque Ana Fictícia", "Busque Bia Fictícia"])
        controller.close(restoreFocus: false)
    }

    private struct PanelHost: View {
        let controller: AssistantPanelController
        let submit: () -> Void
        var body: some View {
            AssistantView(session: controller.session, voice: controller.voice, contextLabel: nil,
                          focusRequest: controller.focusRequest, startVoice: {}, submit: submit,
                          close: { controller.close() }, settings: {})
        }
    }

    private func sendReturn(to window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        NSApp.sendEvent(event)
    }
    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }
}

@Suite("ASSISTANT-003 persistent side panel state")
@MainActor struct AssistantPanelStateTests {
    @Test func hidingAndShowingKeepsTheSession() {
        let controller = AssistantPanelController()
        controller.show(submit: {})
        controller.session.prompt = "Busque Ana Fictícia"
        controller.session.showMessage("Resposta sintética")
        controller.close(restoreFocus: false)
        #expect(!controller.isPresented)
        controller.show(submit: {})
        #expect(controller.session.prompt == "Busque Ana Fictícia")
        #expect(controller.session.message == "Resposta sintética")
    }

    @Test func oneSessionLastsAcrossPatientsAndHome() {
        let controller = AssistantPanelController()
        controller.session.prompt = "Pedido no Início"
        controller.setContext(patientID: "pat_sintetico_a")
        #expect(controller.session.prompt == "Pedido no Início")
        controller.setContext(patientID: "pat_sintetico_b")
        controller.setContext(patientID: nil)
        #expect(controller.session.prompt == "Pedido no Início")
    }

    @Test func anAnswerKeepsThePatientItWasSentWith() async throws {
        let controller = AssistantPanelController()
        let ana = syntheticPanelPatient("pat_sintetico_a", "Ana Fictícia")
        controller.setContext(patientID: ana.patientID)
        controller.session.prompt = "Resuma este paciente"
        controller.session.submit(interpret: { _ in .askPatient("") },
            resolve: { _ in .init(patients: [ana], approximate: false) }, navigate: { _, _ in },
            answer: { _, _, _ in syntheticAssistantAnswer() },
            context: .init(patientID: ana.patientID, patientName: ana.displayName))
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while controller.session.isBusy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        controller.setContext(patientID: "pat_sintetico_b")
        #expect(controller.session.answer != nil)
        #expect(controller.session.answerPatientID == ana.patientID)
        #expect(controller.session.answerPatientName == "Ana Fictícia")
        #expect(controller.session.requestContext == .init(patientID: ana.patientID, patientName: "Ana Fictícia"))
        #expect(controller.session.answerIsAboutAnotherPatient(screenPatientID: "pat_sintetico_b"))
        #expect(!controller.session.answerIsAboutAnotherPatient(screenPatientID: ana.patientID))
        // Home has no screen patient: an answer about a named patient is not a mismatch.
        #expect(!controller.session.answerIsAboutAnotherPatient(screenPatientID: nil))
        // Typing the next request keeps the answer on screen until it is sent.
        controller.session.prompt = "Outra pergunta"
        #expect(controller.session.answer != nil && controller.session.requestContext != nil)
    }

    @Test func changingPatientCancelsARequestStillRunning() async throws {
        let controller = AssistantPanelController()
        controller.setContext(patientID: "pat_sintetico_a")
        var answered = false
        controller.session.prompt = "Como está a pressão?"
        controller.session.submit(interpret: { _ in
            try await Task.sleep(for: .seconds(30)); return .askPatient("")
        }, resolve: { _ in .init(patients: [], approximate: false) }, navigate: { _, _ in },
            answer: { _, _, _ in answered = true; return syntheticAssistantAnswer() })
        #expect(controller.session.isBusy)
        controller.setContext(patientID: "pat_sintetico_b")
        #expect(!controller.session.isBusy && !answered)
        #expect(controller.session.prompt == "Como está a pressão?")
        #expect(controller.session.message?.contains("paciente da tela mudou") == true)
    }

    @Test func theAssistantsOwnNavigationIsNotCancelledByTheNewScreenPatient() async throws {
        let controller = AssistantPanelController()
        let ana = syntheticPanelPatient("pat_sintetico_a", "Ana Fictícia")
        var navigated = false
        controller.session.prompt = "Abra Ana Fictícia"
        controller.session.submit(interpret: { _ in .openPatient("Ana Fictícia") },
            resolve: { _ in .init(patients: [ana], approximate: false) },
            navigate: { _, _ in
                controller.setContext(patientID: ana.patientID)
                try await Task.sleep(for: .milliseconds(20))
                navigated = true
            })
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while controller.session.isBusy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(navigated)
        #expect(controller.session.message == nil)
    }

    @Test func settingChangesCancelWorkAndReturnTheRequestToTheField() {
        let controller = AssistantPanelController()
        controller.session.prompt = "Busque Ana Fictícia"
        controller.session.submit(interpret: { _ in
            try await Task.sleep(for: .seconds(30)); return .unsupported
        }, resolve: { _ in .init(patients: [], approximate: false) }, navigate: { _, _ in })
        controller.cancelRequests()
        #expect(!controller.session.isBusy)
        #expect(controller.session.prompt == "Busque Ana Fictícia")
    }

    @Test func earlierTurnsStayInOrderAndOnlyTheNewRequestIsSent() async throws {
        let controller = AssistantPanelController()
        let ana = syntheticPanelPatient("pat_sintetico_a", "Ana Fictícia")
        var interpreted: [String] = [], asked: [String] = []
        func send(_ text: String) async throws {
            controller.session.prompt = text
            controller.session.submit(interpret: { interpreted.append($0); return .askPatient("") },
                resolve: { _ in .init(patients: [ana], approximate: false) }, navigate: { _, _ in },
                answer: { question, _, _ in asked.append(question); return syntheticAssistantAnswer() },
                context: .init(patientID: ana.patientID, patientName: ana.displayName))
            #expect(controller.session.prompt.isEmpty)
            try await until { !controller.session.isBusy }
        }
        try await send("Resuma este paciente")
        try await send("Qual a última creatinina?")
        #expect(interpreted == ["Resuma este paciente", "Qual a última creatinina?"])
        #expect(asked == ["Resuma este paciente", "Qual a última creatinina?"])
        let earlier = try #require(controller.session.turns.first)
        #expect(controller.session.turns.count == 1 && earlier.request == "Resuma este paciente")
        #expect(earlier.answer != nil && earlier.answerPatientName == "Ana Fictícia" && earlier.duration != nil)
        #expect(controller.session.currentTurn?.request == "Qual a última creatinina?")
        #expect(controller.session.currentTurn?.duration != nil && controller.session.answer != nil)
        controller.resetAll()
        #expect(controller.session.turns.isEmpty && controller.session.currentTurn == nil && controller.session.answer == nil)
    }

    @Test func aStaleReadingLeavesEarlierTurnsToo() async throws {
        let controller = AssistantPanelController()
        let snapshot = try syntheticLocalWikiReading()
        controller.session.readWiki { snapshot }
        try await until { controller.session.localReading != nil }
        controller.session.prompt = "Busque Ana Fictícia"
        controller.session.submit(interpret: { _ in .unsupported },
            resolve: { _ in .init(patients: [], approximate: false) }, navigate: { _, _ in })
        try await until { !controller.session.isBusy }
        #expect(controller.session.turns.first?.reading != nil && controller.session.localReading == nil)
        controller.clinicalChange(patientURL: snapshot.patient.url)
        #expect(controller.session.turns.first?.reading == nil)
        #expect(controller.session.turns.first?.message == AssistantSession.staleReadingMessage)
        #expect(!controller.session.hasLocalReading)
    }

    @Test func cancellingAPreparationKeepsTheConversation() async throws {
        let controller = AssistantPanelController()
        let ana = syntheticPanelPatient("pat_sintetico_a", "Ana Fictícia")
        controller.session.prompt = "Busque José"
        controller.session.submit(interpret: { _ in .unsupported },
            resolve: { _ in .init(patients: [], approximate: false) }, navigate: { _, _ in })
        try await until { !controller.session.isBusy }
        controller.session.prompt = "Prepare um documento para Ana Fictícia"
        controller.session.submit(interpret: { _ in .prepareDocument("Ana Fictícia") },
            resolve: { _ in .init(patients: [ana], approximate: false) }, navigate: { _, _ in },
            prepare: { _, _ in Issue.record("must not prepare") })
        try await until { controller.session.documentPatient != nil }
        controller.session.documentText = "Texto"
        controller.session.cancelPreparation()
        #expect(controller.session.documentPatient == nil && controller.session.documentText.isEmpty)
        #expect(controller.session.turns.count == 1 && controller.session.currentTurn?.note == "Preparação cancelada.")
    }

    @Test func aRequestFromHomeReplacesOneStillRunning() async throws {
        let controller = AssistantPanelController()
        var sent: [String] = []
        let submit = {
            sent.append(controller.session.prompt)
            controller.session.submit(interpret: { _ in try await Task.sleep(for: .seconds(30)); return .unsupported },
                resolve: { _ in .init(patients: [], approximate: false) }, navigate: { _, _ in })
        }
        controller.session.prompt = "Pedido em andamento"
        submit()
        #expect(controller.session.isBusy)
        controller.show(initialPrompt: "Pedido no Início", autoSubmit: true, submit: submit)
        #expect(sent == ["Pedido em andamento", "Pedido no Início"])
        #expect(controller.session.currentTurn?.request == "Pedido no Início" && controller.session.isBusy)
        #expect(controller.session.turns.last?.note == "Pedido cancelado." && controller.session.prompt.isEmpty)
        // Dictation from Home starts empty: the cancelled request does not return under it.
        controller.show(startVoice: true, submit: submit, voicePermitted: { false })
        #expect(!controller.session.isBusy && controller.session.prompt.isEmpty)
        controller.session.cancel()
    }

    @Test func anotherVaultDiscardsEverySession() {
        let controller = AssistantPanelController()
        controller.setContext(patientID: "pat_sintetico_a")
        controller.session.prompt = "Pergunta sobre A"
        controller.setContext(patientID: nil)
        controller.session.prompt = "Pedido no Início"
        controller.resetAll()
        #expect(controller.session.prompt.isEmpty)
        controller.setContext(patientID: "pat_sintetico_a")
        #expect(controller.session.prompt.isEmpty)
    }

    @Test func theAnswerIsShownWhileWrittenAndRemovedWhenItFails() async throws {
        let controller = AssistantPanelController()
        let ana = syntheticPanelPatient("pat_sintetico_a", "Ana Fictícia")
        var seen: String?
        controller.session.prompt = "Resuma Ana Fictícia"
        controller.session.submit(interpret: { _ in .askPatient("Ana Fictícia") },
            resolve: { _ in .init(patients: [ana], approximate: false) }, navigate: { _, _ in },
            answer: { _, _, progress in
                await progress("Creatinina 1,0")
                seen = controller.session.streamingText
                #expect(controller.session.answerPatientName == "Ana Fictícia")
                throw AssistantIssue.changed
            })
        try await finish(controller)
        #expect(seen == "Creatinina 1,0")
        #expect(controller.session.streamingText == nil && controller.session.answer == nil)
        #expect(controller.session.message == AssistantIssue.changed.localizedDescription)

        controller.session.prompt = "Resuma Ana Fictícia de novo"
        controller.session.submit(interpret: { _ in .askPatient("Ana Fictícia") },
            resolve: { _ in .init(patients: [ana], approximate: false) }, navigate: { _, _ in },
            answer: { _, _, progress in await progress("Creatinina"); return syntheticAssistantAnswer() })
        try await finish(controller)
        #expect(controller.session.streamingText == nil && controller.session.answer != nil)
    }

    @Test func textArrivingAfterCancellationIsIgnored() async throws {
        let controller = AssistantPanelController()
        let ana = syntheticPanelPatient("pat_sintetico_a", "Ana Fictícia")
        var late: OpenAITextService.Progress?
        controller.setContext(patientID: ana.patientID)
        controller.session.prompt = "Resuma este paciente"
        controller.session.submit(interpret: { _ in .askPatient("") },
            resolve: { _ in .init(patients: [ana], approximate: false) }, navigate: { _, _ in },
            answer: { _, _, progress in
                late = progress; await progress("Texto parcial")
                try await Task.sleep(for: .seconds(30)); return syntheticAssistantAnswer()
            })
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while controller.session.streamingText == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.session.streamingText == "Texto parcial")
        controller.setContext(patientID: "pat_sintetico_b")
        #expect(controller.session.streamingText == nil)
        await late?("Texto que chegou depois")
        #expect(controller.session.streamingText == nil)
    }

    private func finish(_ controller: AssistantPanelController) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while controller.session.isBusy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!controller.session.isBusy)
    }

    private func syntheticPanelPatient(_ id: String, _ name: String) -> PatientSummary {
        let record = PatientRecord(schema: "openpep/patient@1", patientID: id, status: .active,
            fullName: name, preferredName: nil, birthDate: "2000-01-01", contacts: [], identifiers: [], alerts: [],
            createdAt: "2026-09-09T00:00:00Z", updatedAt: "2026-09-09T00:00:00Z", archivedAt: nil, extensions: [:])
        return PatientSummary(patientID: id, url: URL(fileURLWithPath: "/synthetic/" + id),
                              record: record, rawAssets: [], encounters: [])
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }
}
