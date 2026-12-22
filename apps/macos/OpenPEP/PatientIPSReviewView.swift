// SPDX-License-Identifier: AGPL-3.0-or-later

import Combine
import SwiftUI
import OpenPEPDocumentos

/// What the IPS shows and what still awaits the professional's decision. Shared by the IPS
/// itself and by the count on the patient page, so the two never disagree.
enum PatientIPSReviewState {
    static func facts(summary: PatientWikiSummary, reviews: PatientWikiReviews?,
                      context: PatientWikiContext) -> [PatientWikiFact] {
        guard let reviews else { return summary.proposals }
        // What the IPS shows now, plus proposals of this wiki the professional retired, so the
        // retirement can be reconsidered. Earlier acceptances the wiki dropped are not listed.
        let superseded = reviews.supersededIDs
        let retired = reviews.candidates(for: summary, in: context).filter { fact in
            reviews.decision(for: fact) == .rejected && !superseded.contains(fact.id)
                && summary.proposals.contains { $0.id == fact.id }
        }
        var seen = Set<String>()
        return (reviews.current(for: summary, in: context) + retired).filter { seen.insert($0.id).inserted }
    }

    static func isPending(_ fact: PatientWikiFact, reviews: PatientWikiReviews?, context: PatientWikiContext) -> Bool {
        !fact.matches(context.entries) || reviews?.decision(for: fact) == nil || reviews?.decision(for: fact) == .pending
    }
}

struct PatientWikiReviewView: View {
    let summary: PatientWikiSummary
    let sourceContext: PatientWikiContext
    let historyContext: PatientHistoryContext
    let canWrite: Bool
    var onEditingChange: (Bool) -> Void = { _ in }
    /// Opened from the export icon beside "Reconstruir".
    var showingExport: Binding<Bool> = .constant(false)
    @State private var reviews: PatientWikiReviews?
    @State private var expectedData: Data?
    /// Item keys of the last export; nil before the first one.
    @State private var exported: Set<String>?
    @State private var issue: String?
    @State private var saving = false
    @State private var revision = 0
    @State private var editing: PatientIPSEditTarget?
    /// The line opened to show its details and actions.
    @State private var openLine: String?
    /// The folded group opened under "Também".
    @State private var openOther: String?
    @State private var wrongLine: PatientIPSBoard.Line?
    @State private var showingUnrecordedRetirements = false
    @Environment(\.authenticateDeviceOwner) private var authenticate

    private var reviewer: String { PatientWikiProfessionalIdentity.displayName }
    private var canReview: Bool {
        canWrite && !saving && reviews != nil && !reviewer.isEmpty && sourceContext.writingAllowed
        && !sourceContext.patient.isArchived && summary.allowsReview(in: sourceContext)
    }
    private var facts: [PatientWikiFact] {
        PatientIPSReviewState.facts(summary: summary, reviews: reviews, context: sourceContext)
    }
    /// Retirements kept only in review.json: they do not reach a rebuild until recorded as notes.
    private var unrecordedRetirements: [PatientWikiReview] {
        reviews.map { ComplementaryNotes.unrecordedRetirements(reviews: $0, statuses: sourceContext.patient.complementaryNotes) } ?? []
    }
    private var canWriteNotes: Bool {
        canWrite && !saving && sourceContext.writingAllowed && !sourceContext.patient.isArchived
    }
    private var reloadID: String { sourceContext.patient.patientID + sourceContext.fingerprint + PatientAIContext.digest(summary.persistedData) + String(revision) }

    var body: some View {
        let board = PatientIPSBoard.make(facts: facts.filter { reviews?.decision(for: $0) != .rejected },
                                         reviews: reviews, context: sourceContext, exported: exported)
        let retired = facts.filter { reviews?.decision(for: $0) == .rejected }
        VStack(alignment: .leading, spacing: 12) {
            if reviewer.isEmpty {
                Text("Configure seu nome profissional nos ajustes do Solo para ajustar o IPS.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !unrecordedRetirements.isEmpty {
                Button("Registrar \(unrecordedRetirements.count) \(unrecordedRetirements.count == 1 ? "retirada antiga" : "retiradas antigas") como notas complementares…") {
                    issue = nil; showingUnrecordedRetirements = true
                }.disabled(!canWriteNotes)
                Text("Retiradas guardadas só na revisão não orientam a reconstrução do IPS.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            allergyBox(board.box("allergies"))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), alignment: .top)], alignment: .leading, spacing: 12) {
                box(board.box("problems"))
                box(board.box("medications"))
            }
            others(board)
            HStack(alignment: .top) {
                if !retired.isEmpty {
                    DisclosureGroup("Marcados como errados (\(retired.count))") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(retired) { fact in
                                Button { issue = nil; editing = .init(section: fact.ipsSection, fact: fact) } label: {
                                    Text(fact.draft.label).strikethrough().frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain).help("Reconsiderar")
                            }
                        }.padding(.top, 4)
                    }.font(.callout).foregroundStyle(.secondary)
                }
            }
            if saving { ProgressView("Salvando…").controlSize(.small) }
            if let issue { Text(issue).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .task(id: reloadID) { await load() }
        // Writing several notes must not start a regeneration midway: both sheets defer it.
        .onChange(of: editing != nil || showingUnrecordedRetirements) { _, value in onEditingChange(value) }
        .onReceive(NotificationCenter.default.publisher(for: PatientClinicalChange.notification).receive(on: RunLoop.main)) { change in
            if PatientClinicalChange.matches(change, patientURL: sourceContext.patient.url), PatientClinicalChange.isReview(change) {
                revision += 1
            }
        }
        .sheet(item: $editing) { target in
            PatientIPSFactEditor(target: target, context: sourceContext,
                initialNote: target.fact.flatMap { reviews?.latestReview(for: $0)?.note } ?? "",
                canSave: canReview, saving: saving, issue: issue,
                onCancel: { editing = nil },
                onSave: { draft, note, decision, cid in persist(target: target, draft: draft, note: note, decision: decision, cid: cid) })
        }
        .sheet(isPresented: $showingUnrecordedRetirements) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Registrar retiradas antigas").font(.title2.bold())
                Text("Cada item abaixo vira uma nota complementar de rejeição, imutável, com uma única autenticação. A IA passa a segui-las ao reconstruir o IPS.")
                    .font(.callout).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(unrecordedRetirements, id: \.fact.id) { review in
                            Text(ComplementaryNotes.retirementRequest(for: review.fact, context: sourceContext, note: review.note).body)
                                .font(.callout).textSelection(.enabled)
                                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                if let issue { Text(issue).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                HStack {
                    if saving { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancelar") { showingUnrecordedRetirements = false }.keyboardShortcut(.cancelAction).disabled(saving)
                    Button("Autenticar e registrar", action: recordUnrecordedRetirements).buttonStyle(.borderedProminent)
                        .disabled(!canWriteNotes || unrecordedRetirements.isEmpty)
                }
            }.padding(24).frame(minWidth: 560, idealWidth: 640, minHeight: 420)
        }
        .sheet(isPresented: showingExport, onDismiss: { revision += 1 }) {
            PatientWikiExportView(summary: summary, context: sourceContext, historyContext: historyContext,
                expectedReviews: expectedData)
        }
        .confirmationDialog("Marcar \(wrongLine?.label ?? "") como errado?", isPresented: Binding(
            get: { wrongLine != nil }, set: { if !$0 { wrongLine = nil } }), titleVisibility: .visible) {
            Button("Marcar como errado", role: .destructive) {
                if let line = wrongLine { markWrong(line) }
                wrongLine = nil
            }
            Button("Cancelar", role: .cancel) { wrongLine = nil }
        } message: {
            Text("Sai do IPS e vira nota complementar, para a IA não repetir o erro ao refazer o resumo. Pede a autenticação deste Mac.")
        }
    }

    // MARK: Boxes

    private func header(_ box: PatientIPSBoard.Box, tint: Color? = nil) -> some View {
        HStack(spacing: 6) {
            Label(box.title, systemImage: box.symbol).font(.headline).foregroundStyle(tint ?? .primary)
            Spacer(minLength: 8)
            addButton(box)
        }
    }

    /// Red only for a real allergy. "Nega alergias" reads as a plain line; nothing recorded is a small
    /// alert, because not informed is not the same as denied.
    @ViewBuilder private func allergyBox(_ box: PatientIPSBoard.Box) -> some View {
        if box.lines.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Alergias não informadas").foregroundStyle(.secondary)
                    .help("Sem registro não significa ausência de alergias.")
                addButton(box)
                Spacer()
            }.font(.callout)
        } else if !box.lines.contains(where: \.isAllergy) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: box.symbol).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) { ForEach(box.lines) { line in lineView(line) } }
                addButton(box)
                Spacer()
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                header(box, tint: .red)
                ForEach(box.lines) { line in lineView(line) }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func addButton(_ box: PatientIPSBoard.Box) -> some View {
        Button { issue = nil; editing = .init(section: PatientIPSBoard.editorSection(box.id), fact: nil) } label: {
            Image(systemName: "plus").frame(width: 22, height: 22)
        }.buttonStyle(.borderless).disabled(!canReview)
            .accessibilityLabel("Incluir em \(box.title)").help("Incluir um item")
    }

    private func box(_ box: PatientIPSBoard.Box) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header(box)
            if box.lines.isEmpty { Text("Nenhum registrado").foregroundStyle(.secondary) }
            ForEach(box.lines) { line in
                if line.id != box.lines.first?.id { Divider() }
                lineView(line)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
    }

    /// The folded groups: one chip each, opened one at a time.
    @ViewBuilder private func others(_ board: PatientIPSBoard) -> some View {
        let present = PatientIPSBoard.others.map(board.box).filter { !$0.lines.isEmpty }
        if !present.isEmpty {
            HStack(spacing: 14) {
                Text("Também:").foregroundStyle(.secondary)
                ForEach(present) { other in
                    Button { openOther = openOther == other.id ? nil : other.id } label: {
                        Label("\(other.title.lowercased()) \(other.lines.count)", systemImage: other.symbol)
                    }.buttonStyle(.link)
                        .accessibilityValue(openOther == other.id ? "Expandido" : "Recolhido")
                }
            }.font(.callout)
        }
        if let key = openOther, let other = present.first(where: { $0.id == key }) {
            VStack(alignment: .leading, spacing: 6) {
                self.box(other)
                if key == "results" { PatientWikiCharts(facts: other.lines.flatMap(\.members)) }
                if key == "immunizations" {
                    let reminders = PatientIPSPrevention.reminders(birthDate: sourceContext.patient.record?.birthDate,
                        accepted: other.lines.filter(\.included).flatMap(\.members))
                    if !reminders.isEmpty {
                        DisclosureGroup("Conferir prevenção por idade") {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(reminders) { reminder in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(reminder.title).font(.callout.weight(.medium))
                                        Text(reminder.detail).font(.caption)
                                        if let next = reminder.referenceDate {
                                            Text("Referência para avaliação: " + PatientWikiFact.ipsDate(next)).font(.caption)
                                        }
                                    }
                                }
                                Text("Confira carteira, contraindicações e condições especiais. Estes lembretes não confirmam indicação ou atraso e não entram no IPS exportado.")
                                    .font(.caption).foregroundStyle(.secondary)
                                Link(PatientIPSPrevention.version, destination: PatientIPSPrevention.source).font(.caption)
                            }.padding(.top, 6)
                        }.font(.callout)
                    }
                }
            }
        }
    }

    /// One line; clicking it opens the details and the actions below it.
    private func lineView(_ line: PatientIPSBoard.Line) -> some View {
        let open = openLine == line.id
        return VStack(alignment: .leading, spacing: 6) {
            Button { openLine = open ? nil : line.id } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(line.label).fontWeight(.medium)
                        .overlay(alignment: .topLeading) {
                            // A small dot, outside the text: new or changed since the last export, to check.
                            if line.isNew {
                                Circle().fill(.tint).frame(width: 6, height: 6).offset(x: -10, y: 6)
                                    .help("Novo ou alterado desde a última exportação")
                            }
                        }
                    if let qualifier = line.qualifier { Text("(\(qualifier))").foregroundStyle(.secondary) }
                    if !line.detail.isEmpty { Text("· " + line.detail).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer(minLength: 4)
                    if !line.included {
                        Text("fora da exportação").font(.caption).foregroundStyle(.secondary)
                    } else if line.sourceChanged || line.hasConflict {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                            .help(line.hasConflict ? "Versões divergentes" : "Fonte alterada")
                    }
                }
                .opacity(line.included ? 1 : 0.55)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(line.label + (line.detail.isEmpty ? "" : ", " + line.detail)
                                    + (line.isNew ? ", novo desde a última exportação" : ""))
                .accessibilityValue(open ? "Expandido" : "Recolhido")
            if open { lineDetail(line) }
        }.padding(.vertical, 2)
    }

    private func lineDetail(_ line: PatientIPSBoard.Line) -> some View {
        let members = line.members.sorted { $0.draft.date > $1.draft.date }
        return VStack(alignment: .leading, spacing: 8) {
            if let cid = line.primary.classification, cid.system == PatientCID10.system {
                Text("CID-10 \(cid.code) · \(cid.display)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ForEach(members) { fact in
                VStack(alignment: .leading, spacing: 2) {
                    Text(fact.ipsDetail).font(.callout)
                    if let entry = sourceContext.entries.first(where: { $0.id == fact.source.id && $0.source == fact.source.path }) {
                        Text("Fonte: " + entry.title + " · " + entry.displayDate).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Fonte alterada · confira antes de exportar").font(.caption).foregroundStyle(.orange)
                    }
                    if let note = reviews?.latestReview(for: fact)?.note, !note.isEmpty {
                        Label(note, systemImage: "text.bubble").font(.caption)
                    }
                    if line.hasConflict {
                        Button("Editar esta versão…") { issue = nil; editing = .init(section: fact.ipsSection, fact: fact) }
                            .buttonStyle(.link).font(.caption).disabled(!canReview)
                    }
                }
            }
            if line.hasConflict {
                Text("Há versões divergentes deste item. Edite ou retire a que não vale antes de exportar.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack(spacing: 8) {
                Button("Editar…") { issue = nil; editing = .init(section: line.primary.ipsSection, fact: line.primary) }
                Button(line.included ? "Deixar fora" : "Incluir na exportação") { setIncluded(line, !line.included) }
                    .help(line.included ? "O item continua aqui, mas não entra na próxima exportação." : "O item volta a entrar na próxima exportação.")
                Button("Está errado…", role: .destructive) { wrongLine = line }
            }.controlSize(.small).disabled(!canReview)
        }
        .padding(.leading, 12).padding(.bottom, 4)
    }

    private func setIncluded(_ line: PatientIPSBoard.Line, _ included: Bool) {
        decide(line.members, decision: included ? .accepted : .pending)
    }

    /// Writes the complementary notes first, with one authentication, then retires every item of the line.
    private func markWrong(_ line: PatientIPSBoard.Line) {
        guard canReview else { return }
        let requests = line.members.filter {
            ComplementaryNotes.retirementNote(for: $0, in: sourceContext.patient.complementaryNotes) == nil
        }.map { ComplementaryNotes.retirementRequest(for: $0, context: sourceContext, note: reviews?.latestReview(for: $0)?.note ?? "") }
        decide(line.members, decision: .rejected, notes: requests)
    }

    private func decide(_ facts: [PatientWikiFact], decision: PatientWikiReview.Decision,
                        notes: [ComplementaryNoteRecorder.Request] = []) {
        guard canReview else { return }
        saving = true; issue = nil
        let expected = expectedData, author = reviewer, history = historyContext
        let summary = summary, context = sourceContext
        Task { @MainActor in
            var notesWritten = false
            do {
                if !notes.isEmpty {
                    try await authenticate("Registrar nota complementar no OpenPEP")
                    try await Task.detached { _ = try ComplementaryNoteRecorder.write(notes, context: history) }.value
                    notesWritten = true
                }
                try await Task.detached {
                    let access = history.authorizationURL.startAccessingSecurityScopedResource()
                    defer { if access { history.authorizationURL.stopAccessingSecurityScopedResource() } }
                    try PatientIPSReviewService.decide(facts, decision: decision, summary: summary, context: context,
                        historyContext: history, expectedReviews: expected, reviewer: author)
                }.value
                openLine = nil; revision += 1
            } catch {
                issue = notesWritten
                    ? "A nota complementar foi registrada, mas o IPS não foi atualizado. Tente de novo; a nota não será repetida. "
                        + error.localizedDescription
                    : (error as? PatientAIIssue) == .changed
                    ? "O IPS ou as fontes mudaram enquanto você ajustava. Confira o item atualizado; o que já estava salvo foi preservado."
                    : error.localizedDescription
                await load()
            }
            saving = false
        }
    }

    private func recordUnrecordedRetirements() {
        guard canWriteNotes else { return }
        let requests = unrecordedRetirements.map {
            ComplementaryNotes.retirementRequest(for: $0.fact, context: sourceContext, note: $0.note)
        }
        saving = true; issue = nil
        let context = historyContext
        Task { @MainActor in
            defer { saving = false }
            do {
                try await authenticate("Registrar notas complementares no OpenPEP")
                try await Task.detached { _ = try ComplementaryNoteRecorder.write(requests, context: context) }.value
                showingUnrecordedRetirements = false
            } catch {
                issue = "As notas não foram todas registradas. " + error.localizedDescription
            }
        }
    }

    private func persist(target: PatientIPSEditTarget, draft: PatientWikiFactDraft, note: String,
                         decision: PatientWikiReview.Decision, cid: PatientIPSCoding? = nil) {
        guard canReview else { return }
        saving = true; issue = nil
        let expected = expectedData, author = reviewer
        // Retiring writes a rejection note; reconsidering a retirement cancels its note.
        var noteRequest: ComplementaryNoteRecorder.Request?
        if let fact = target.fact {
            if decision == .rejected {
                // An item already retired by a note in force gets no second note.
                if ComplementaryNotes.retirementNote(for: fact, in: sourceContext.patient.complementaryNotes) == nil {
                    noteRequest = ComplementaryNotes.retirementRequest(for: fact, context: sourceContext, note: note)
                }
            } else if reviews?.decision(for: fact) == .rejected,
                      let retirement = ComplementaryNotes.retirementNote(for: fact, in: sourceContext.patient.complementaryNotes) {
                noteRequest = ComplementaryNotes.annulmentRequest(for: retirement, fact: fact)
            }
        }
        Task { @MainActor in
            var noteWritten = false
            do {
                if let noteRequest {
                    // The note does not change the evidence the review is checked against.
                    try await authenticate("Registrar nota complementar no OpenPEP")
                    let context = historyContext
                    try await Task.detached { _ = try ComplementaryNoteRecorder.write([noteRequest], context: context) }.value
                    noteWritten = true
                }
                try await Task.detached {
                    let access = historyContext.authorizationURL.startAccessingSecurityScopedResource()
                    defer { if access { historyContext.authorizationURL.stopAccessingSecurityScopedResource() } }
                    if let original = target.fact {
                        var edited = original; edited.draft = draft
                        if let cid { edited.classification = cid }
                        try PatientIPSReviewService.save(original: original, edited: edited, decision: decision, note: note,
                            summary: summary, context: sourceContext, historyContext: historyContext,
                            expectedReviews: expected, reviewer: author)
                    } else {
                        try PatientIPSReviewService.add(draft: draft, classification: cid, decision: decision, note: note,
                            summary: summary, context: sourceContext, historyContext: historyContext,
                            expectedReviews: expected, reviewer: author)
                    }
                }.value
                editing = nil; revision += 1
            } catch {
                issue = noteWritten
                    ? "A nota complementar foi registrada, mas a decisão não foi salva. Tente de novo; a nota não será repetida. "
                        + error.localizedDescription
                    : (error as? PatientAIIssue) == .changed
                    ? "O IPS ou as fontes mudaram enquanto você revisava. Feche esta edição e confira o item atualizado. O que já estava salvo foi preservado."
                    : error.localizedDescription
                // Refresh the compare-and-swap token after an external review write.
                await load()
            }
            saving = false
        }
    }

    @MainActor private func load() async {
        do {
            let patient = sourceContext.patient, authorization = historyContext.authorizationURL
            let result = try await Task.detached {
                let access = authorization.startAccessingSecurityScopedResource()
                defer { if access { authorization.stopAccessingSecurityScopedResource() } }
                let last = PatientIPSInspector().publications(patientURL: patient.url).last
                return (try PatientWikiStore().loadReviews(for: patient), last.map { Set($0.items.compactMap(\.itemKey)) })
            }.value
            try Task.checkCancellation()
            (reviews, expectedData) = result.0
            exported = result.1
        } catch is CancellationError { }
        catch { reviews = nil; issue = "As revisões não puderam ser lidas. " + error.localizedDescription }
    }
}

struct PatientIPSEditTarget: Identifiable, Sendable {
    let id = UUID()
    let section: PatientIPSSection
    let fact: PatientWikiFact?
}

struct PatientIPSFactEditor: View {
    let target: PatientIPSEditTarget
    let context: PatientWikiContext
    let canSave: Bool
    let saving: Bool
    let issue: String?
    let onCancel: () -> Void
    /// The last value is the CID-10 the professional chose, nil to keep the automatic one.
    let onSave: (PatientWikiFactDraft, String, PatientWikiReview.Decision, PatientIPSCoding?) -> Void
    @State private var draft: PatientWikiFactDraft
    @State private var cidQuery: String
    @State private var details: PatientIPSDetails
    @State private var note: String

    init(target: PatientIPSEditTarget, context: PatientWikiContext, initialNote: String,
         canSave: Bool, saving: Bool, issue: String?, onCancel: @escaping () -> Void,
         onSave: @escaping (PatientWikiFactDraft, String, PatientWikiReview.Decision, PatientIPSCoding?) -> Void) {
        self.target = target; self.context = context; self.canSave = canSave; self.saving = saving
        self.issue = issue; self.onCancel = onCancel; self.onSave = onSave
        let kinds: [PatientIPSSection: PatientWikiFactKind] = [.problems: .problem, .medications: .medication,
            .procedures: .procedure, .allergies: .allergy, .results: .result, .immunizations: .immunization, .socialHistory: .socialHistory]
        let value = target.fact?.draft ?? .init(kind: kinds[target.section]!, label: "", text: "", source: "F1", quote: "")
        _draft = State(initialValue: value); _details = State(initialValue: value.ips ?? .init())
        _note = State(initialValue: initialNote)
        // Only a CID-10 fills the field: a CIAP-2 code would read as a different CID-10.
        _cidQuery = State(initialValue: target.fact?.classification.flatMap { $0.system == PatientCID10.system ? $0.code : nil } ?? "")
        if target.section == .socialHistory && value.ips == nil {
            _details = State(initialValue: .init(socialDomain: "tobacco"))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(target.fact == nil ? "Adicionar informação" : "Revisar informação").font(.title2.bold())
            Text(target.section.title).foregroundStyle(.secondary)
            ScrollView {
                Form {
                    if target.fact == nil && target.section == .results {
                        Picker("Tipo", selection: $draft.kind) {
                            Text("Exame / resultado").tag(PatientWikiFactKind.result)
                            Text("Rastreamento").tag(PatientWikiFactKind.screening)
                        }.onChange(of: draft.kind) { _, kind in
                            if kind != .screening { details.nextDate = "" }
                        }
                    }
                    TextField("Informação", text: $draft.label)
                    TextField("Detalhes", text: $draft.text, axis: .vertical).lineLimit(2...4)
                    if draft.kind == .socialHistory {
                        Picker("Domínio", selection: Binding(get: { details.socialDomain ?? "tobacco" }, set: { details.socialDomain = $0 })) {
                            ForEach(PatientIPSSocialDomain.allCases) { domain in Text(domain.title).tag(domain.rawValue) }
                        }
                    }
                    if draft.kind == .problem {
                        Picker("Evolução", selection: $details.course) {
                            Text("Não informada").tag("unknown")
                            Text("Crônico").tag("chronic"); Text("Recorrente").tag("recurrent"); Text("Atual").tag("current")
                        }
                        TextField("CID-10 (código ou nome)", text: $cidQuery)
                        if let chosen = chosenCID {
                            Text("\(chosen.code) · \(chosen.display)").font(.callout).foregroundStyle(.secondary)
                        } else if !cidQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                            ForEach(PatientCID10.search(cidQuery), id: \.code) { entry in
                                Button("\(entry.code) · \(entry.title)") { cidQuery = entry.code }
                                    .buttonStyle(.link).lineLimit(1)
                            }
                        }
                    }
                    if draft.kind == .medication {
                        TextField("Dose", text: $draft.dosage)
                        TextField("Frequência", text: $details.frequency)
                        TextField("Via", text: $details.route)
                        Picker("Uso", selection: $draft.medicationUse) {
                            Text("Não confirmado").tag("unknown"); Text("Uso relatado").tag("reported"); Text("Prescrito").tag("prescribed")
                        }
                    }
                    if [.procedure, .result, .screening, .immunization].contains(draft.kind) {
                        Picker("Situação", selection: $details.eventStatus) {
                            Text("Não informada").tag("unknown"); Text("Realizado").tag("completed"); Text("A avaliar / indicado").tag("planned")
                        }
                    }
                    TextField("Data clínica (aaaa-mm-dd)", text: $draft.date)
                    if draft.kind == .screening || draft.kind == .immunization {
                        TextField("Próxima data (aaaa-mm-dd)", text: $details.nextDate)
                    }
                    if draft.kind == .measurement {
                        TextField("Valor", text: $draft.value)
                        Text("Unidade: \(draft.unit)").foregroundStyle(.secondary)
                    }
                    TextField("Observação do médico", text: $note, axis: .vertical).lineLimit(3...6)
                    if target.fact == nil || editedDraft != target.fact?.draft {
                        Text(target.fact == nil ? "Obrigatória: explique por que está incluindo esta informação."
                             : "Obrigatória após alterar a informação: descreva o ajuste realizado.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if target.fact == nil {
                        Picker("Documento de origem", selection: $draft.source) {
                            ForEach(Array(context.entries.enumerated()), id: \.offset) { index, entry in
                                Text(entry.title + " · " + entry.displayDate).tag("F\(index + 1)")
                            }
                        }
                        if let index = Int(draft.source.dropFirst()), context.entries.indices.contains(index - 1) {
                            DisclosureGroup("Consultar documento selecionado") {
                                Text(context.entries[index - 1].text).textSelection(.enabled)
                                    .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        TextField("Trecho literal do documento", text: $draft.quote, axis: .vertical).lineLimit(3...6)
                        Text("Escolha uma fonte e copie o trecho que sustenta a informação. Para nova informação clínica, registre-a na consulta.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        DisclosureGroup("Conferir origem") {
                            Text(draft.quote).textSelection(.enabled)
                            if let source = target.fact?.source,
                               let entry = context.entries.first(where: { $0.id == source.id && $0.source == source.path }) {
                                Text(entry.title + " · " + entry.displayDate).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.formStyle(.grouped)
            }
            Text("Explique alterações clínicas na observação. A fonte original é preservada.")
                .font(.caption).foregroundStyle(.secondary)
            if let message = validationMessage {
                Label(message, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            } else if let issue { Text(issue).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                if target.fact != nil {
                    Button("Está errado", role: .destructive) { onSave(target.fact!.draft, note, .rejected, nil) }
                        .disabled(!canSave || saving)
                }
                Spacer()
                Button("Cancelar", action: onCancel).keyboardShortcut(.cancelAction).disabled(saving)
                // Saving keeps the item in the next export; leaving it out is done on the line.
                Button("Salvar") { submit(.accepted) }
                    .buttonStyle(.borderedProminent).disabled(!canSave || saving || validationMessage != nil)
            }
        }.padding(24).frame(minWidth: 600, idealWidth: 650, minHeight: 620)
    }

    private var editedDraft: PatientWikiFactDraft {
        var edited = draft
        if target.fact?.draft.ips == nil, details == PatientIPSDetails(), target.fact != nil {
            edited.ips = nil
        } else { edited.ips = details }
        return edited
    }

    /// The typed code, when the catalog has it.
    private var chosenCID: PatientIPSCoding? {
        PatientCID10.coding(code: cidQuery.trimmingCharacters(in: .whitespaces), mapping: PatientCID10.professional)
    }

    /// The professional's CID-10, or nil when the field is empty or keeps the code already attached.
    private var professionalCID: PatientIPSCoding? {
        guard draft.kind == .problem, let chosen = chosenCID else { return nil }
        if let current = target.fact?.classification, current.system == PatientCID10.system,
           chosen.code == current.code, current.mapping != PatientCID10.professional {
            return nil
        }
        return chosen
    }

    private var validationMessage: String? {
        if draft.kind == .problem, !cidQuery.trimmingCharacters(in: .whitespaces).isEmpty, chosenCID == nil {
            return "Escolha um CID-10 da lista ou deixe o campo vazio."
        }
        return PatientIPSFormValidation.message(draft: editedDraft, original: target.fact, note: note, context: context)
    }

    private func submit(_ decision: PatientWikiReview.Decision) {
        guard validationMessage == nil else { return }
        onSave(editedDraft, note, decision, professionalCID)
    }
}
