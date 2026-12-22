// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import OpenPEPAssinador
import PDFKit
import SwiftUI

/// One document of a review, as the screen shows it. The app that owns the documents decides everything here.
public struct ReviewDocument: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case open
        /// Signed, but the archive has not taken it yet.
        case unsaved
        case signed(number: String?)
        /// In the archive without a signature.
        case kept
    }
    public let id: String
    public var title: String
    public var summary: String
    public var state: State
    public var isNumbered: Bool
    /// Beside the buttons: how many numbers there are, or that one is already set apart.
    public var note: String?
    public var noteIsProblem = false
    public var warning: String?
    public var canKeep = false
    public var canEdit = false
    public var showsNumbers = false
    /// False when the archived file cannot be read from here, so it is neither printed nor sent.
    public var hasFile = true
    /// Changes when the page has to be drawn again, as in another SNCR environment.
    public var version = ""
    public init(id: String, title: String, summary: String, state: State = .open, isNumbered: Bool = false) {
        self.id = id; self.title = title; self.summary = summary; self.state = state; self.isNumbered = isNumbered
    }
    public var isDone: Bool { switch state { case .signed, .kept: true; case .open, .unsaved: false } }
    public var isSigned: Bool { if case .signed = state { true } else { false } }
}

extension [ReviewDocument] {
    public var isComplete: Bool { !isEmpty && allSatisfy(\.isDone) }
    /// What can be printed and sent: only what is in the archive.
    public var deliverable: [ReviewDocument] { filter { $0.isDone && $0.hasFile } }
    /// The next one still to be dealt with, after this one and then from the start.
    public func pending(after id: String) -> ReviewDocument? {
        guard let index = firstIndex(where: { $0.id == id }) else { return first { !$0.isDone } }
        return (self[(index + 1)...] + self[..<index]).first { !$0.isDone }
    }
}

public struct ReviewPage: Sendable {
    public let pdf: Data
    /// A term printed and kept with the document.
    public let term: Data?
    public init(pdf: Data, term: Data? = nil) { self.pdf = pdf; self.term = term }
}

/// What the screen asks from the app.
public struct ReviewActions {
    public var page: @MainActor (String) async throws -> ReviewPage
    /// Opens the Assinador's window; the document only becomes signed once the app says so.
    public var sign: @MainActor (String) async throws -> Void
    public var keep: @MainActor (String) async throws -> Void
    /// Tries again to archive what is already signed.
    public var save: @MainActor (String) async throws -> Void
    public var edit: @MainActor (String) -> Void
    public var numbers: @MainActor () -> Void
    public var print: @MainActor ([String]) async throws -> Void
    public var send: @MainActor ([String]) async throws -> Void
    public var back: @MainActor () -> Void
    public var conclude: @MainActor () -> Void
    public init(page: @escaping @MainActor (String) async throws -> ReviewPage, sign: @escaping @MainActor (String) async throws -> Void,
                keep: @escaping @MainActor (String) async throws -> Void = { _ in }, save: @escaping @MainActor (String) async throws -> Void = { _ in },
                edit: @escaping @MainActor (String) -> Void = { _ in }, numbers: @escaping @MainActor () -> Void = {},
                print: @escaping @MainActor ([String]) async throws -> Void, send: @escaping @MainActor ([String]) async throws -> Void,
                back: @escaping @MainActor () -> Void, conclude: @escaping @MainActor () -> Void) {
        self.page = page; self.sign = sign; self.keep = keep; self.save = save; self.edit = edit; self.numbers = numbers
        self.print = print; self.send = send; self.back = back; self.conclude = conclude
    }
}

/// Every document of an emission in one list: read it, sign it, deliver it.
public struct DocumentReviewView: View {
    let documents: [ReviewDocument]
    /// Where the documents are kept, as in "Assinado e guardado no prontuário".
    let archive: String
    let actions: ReviewActions
    @State private var selected: String?
    @State private var page: ReviewPage?
    @State private var showsTerm = false
    /// The page each approval was given to; another page asks for it again.
    @State private var approved: [String: Data] = [:]
    @State private var busy = false
    @State private var error: String?

    public init(documents: [ReviewDocument], archive: String, actions: ReviewActions) {
        self.documents = documents; self.archive = archive; self.actions = actions
    }
    private var current: ReviewDocument? {
        documents.first { $0.id == selected } ?? documents.first { !$0.isDone } ?? documents.first
    }
    private struct Shown: Equatable { let id: String?, state: ReviewDocument.State?, version: String? }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button("Voltar", systemImage: "chevron.left", action: actions.back).keyboardShortcut(.cancelAction).disabled(busy)
                Text("\(documents.filter(\.isSigned).count) de \(documents.count) assinados").foregroundStyle(.secondary).padding(.leading, 6)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Imprimir", systemImage: "printer") { deliver(actions.print) }.disabled(busy || documents.deliverable.isEmpty)
                Button("Enviar…", systemImage: "paperplane") { deliver(actions.send) }.disabled(busy || documents.deliverable.isEmpty)
                Button("Concluir", action: actions.conclude).buttonStyle(.borderedProminent).disabled(busy || !documents.isComplete)
            }.padding(16)
            Divider()
            HSplitView {
                List(documents, selection: Binding(get: { current?.id }, set: { selected = $0 })) { row($0).tag($0.id) }
                    .disabled(busy).frame(minWidth: 200, idealWidth: 250, maxWidth: 280)
                if let current { detail(current).frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity) }
            }
        }
        .frame(minWidth: 660, minHeight: 480)
        .task(id: Shown(id: current?.id, state: current?.state, version: current?.version)) { await load() }
        .onAppear { if selected == nil { selected = current?.id } }
        .onChange(of: documents) { old, new in
            // What was just signed or kept gives way to the next one.
            guard let id = selected, old.first(where: { $0.id == id })?.isDone == false, new.first(where: { $0.id == id })?.isDone == true else { return }
            if let next = new.pending(after: id) { selected = next.id }
        }
    }
    private func row(_ document: ReviewDocument) -> some View {
        let (icon, color, label): (String, Color, String) = switch document.state {
        case .signed: ("checkmark.seal.fill", .green, "Assinado")
        case .kept: ("tray.and.arrow.down.fill", .secondary, "Guardado sem assinatura")
        case .unsaved: ("exclamationmark.circle.fill", .orange, "Assinado, falta guardar")
        case .open: approved[document.id] == nil ? ("circle", .secondary, document.summary) : ("circle.inset.filled", .green, "Conferido")
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title)
                Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }.padding(.vertical, 3).accessibilityElement(children: .combine)
    }
    private func detail(_ document: ReviewDocument) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(document.title).font(.headline).lineLimit(1)
                Spacer()
                if page?.term != nil {
                    Picker("Página mostrada", selection: $showsTerm) { Text("Documento").tag(false); Text("Termo").tag(true) }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if document.canEdit, !document.isDone { Button("Editar", systemImage: "pencil") { actions.edit(document.id) }.disabled(busy) }
            }
            if let page {
                let shown = showsTerm ? page.term ?? page.pdf : page.pdf
                ClinicalPDFPreview(data: shown).id(shown).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if error == nil { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } else { Spacer() }
            if let warning = document.warning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if page?.term != nil { Text("Acompanha um termo de consentimento, guardado junto do documento.").font(.callout).foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            footer(document)
        }.padding(16)
    }
    @ViewBuilder private func footer(_ document: ReviewDocument) -> some View {
        switch document.state {
        case let .signed(number):
            Label("Assinado e guardado" + archive + (number.map { " · número " + $0 } ?? ""), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .kept:
            Label("Guardado" + archive + ", sem assinatura", systemImage: "tray.and.arrow.down.fill").foregroundStyle(.secondary)
        case .unsaved:
            HStack {
                Text("Este documento já está assinado. Falta guardar.").font(.callout)
                Spacer()
                Button("Guardar PDF assinado") { run { try await actions.save(document.id) } }.buttonStyle(.borderedProminent).disabled(busy)
            }
        case .open:
            let ready = page != nil && approved[document.id] == page?.pdf
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle("Conferi este documento", isOn: Binding(get: { ready }, set: { approved[document.id] = $0 ? page?.pdf : nil }))
                        .disabled(busy || page == nil)
                    Spacer()
                    if let note = document.note { Text(note).font(.callout).foregroundStyle(document.noteIsProblem ? .red : .secondary) }
                    if document.showsNumbers { Button("Meus números…", action: actions.numbers).disabled(busy) }
                }
                HStack {
                    Spacer()
                    if document.canKeep { Button("Guardar sem assinar") { run { try await actions.keep(document.id) } }.disabled(busy || !ready) }
                    Button(document.isNumbered ? "Reservar número e assinar…" : "Assinar…") { run { try await actions.sign(document.id) } }
                        .buttonStyle(.borderedProminent).disabled(busy || !ready)
                }
            }
        }
    }
    private func load() async {
        guard let id = current?.id else { return }
        page = nil; showsTerm = false; error = nil
        do {
            let loaded = try await actions.page(id)
            guard id == current?.id, !Task.isCancelled else { return }
            page = loaded
            if approved[id] != loaded.pdf { approved[id] = nil }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func deliver(_ action: @escaping @MainActor ([String]) async throws -> Void) {
        let ids = documents.deliverable.map(\.id)
        run { try await action(ids) }
    }
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true; error = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }
}

/// Copies and paper of documents already in the archive.
@MainActor public enum ReviewDelivery {
    /// Private temporary copies with readable names, in a folder of their own.
    public static func copies(_ files: [(name: String, data: Data)], prefix: String) throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appending(path: prefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var result: [URL] = [], used: Set<String> = []
        for file in files {
            let base = String(file.name.map { "/:\\\n\r".contains($0) ? "-" : $0 }.prefix(100))
            var name = base, count = 2
            while !used.insert(name.lowercased()).inserted { name = "\(base) \(count)"; count += 1 }
            let url = folder.appending(path: name + ".pdf")
            try file.data.write(to: url, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            result.append(url)
        }
        return result
    }
    /// Every page, in order, for one print job.
    public static func combined(_ files: [Data]) -> Data? {
        let combined = PDFDocument()
        for file in files {
            guard let pdf = PDFDocument(data: file) else { return nil }
            for index in 0..<pdf.pageCount {
                guard let page = pdf.page(at: index) else { return nil }
                combined.insert(page, at: combined.pageCount)
            }
        }
        return combined.pageCount == 0 ? nil : combined.dataRepresentation()
    }
    public static func print(_ files: [Data]) throws {
        guard let data = combined(files), let pdf = PDFDocument(data: data),
              let operation = pdf.printOperation(for: .shared, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
            throw CockpitError.message("Não foi possível preparar a impressão.")
        }
        operation.showsPrintPanel = true; operation.run()
    }
}
