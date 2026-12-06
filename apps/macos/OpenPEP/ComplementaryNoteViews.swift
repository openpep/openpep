// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

typealias DeviceOwnerAuthentication = @MainActor @Sendable (_ reason: String) async throws -> Void

private struct DeviceOwnerAuthenticationKey: EnvironmentKey {
    /// Without the app's session, every write asks the system again.
    static let defaultValue: DeviceOwnerAuthentication = { reason in
        _ = try await SystemLocalAuthenticator().authenticate(reason: reason)
    }
}

extension EnvironmentValues {
    /// The same device-owner authentication and session used to finalize a note.
    var authenticateDeviceOwner: DeviceOwnerAuthentication {
        get { self[DeviceOwnerAuthenticationKey.self] }
        set { self[DeviceOwnerAuthenticationKey.self] = newValue }
    }
}

/// Writes complementary notes against a freshly verified patient. The caller authenticates first.
enum ComplementaryNoteRecorder {
    struct Request: Equatable, Sendable {
        let kind: ComplementaryNoteKind
        let refersTo: String?
        let supersedes: String?
        let body: String
    }

    static func write(_ requests: [Request], context: PatientHistoryContext,
                      at date: Date = Date()) throws -> [ComplementaryNoteSummary] {
        let granted = context.authorizationURL.startAccessingSecurityScopedResource()
        defer { if granted { context.authorizationURL.stopAccessingSecurityScopedResource() } }
        var written: [ComplementaryNoteSummary] = []
        for (index, request) in requests.enumerated() {
            let vault = try VaultReader().open(context.vaultURL)
            guard vault.writingAllowed,
                  let patient = vault.patients.first(where: { $0.patientID == context.patientID }),
                  !patient.isArchived else { throw PatientAIIssue.changed }
            let createdAt = date.addingTimeInterval(Double(index) * 0.001)
            written.append(try ClinicalComplementaryNoteWriter().add(
                patient: patient, identity: try ComplementaryNoteIdentity.generate(at: createdAt),
                kind: request.kind, refersTo: request.refersTo, supersedes: request.supersedes,
                body: request.body, createdAt: createdAt
            ))
        }
        return written
    }
}

struct ComplementaryNoteDraft: Identifiable {
    let id = UUID()
    var title: String
    var kind: ComplementaryNoteKind
    var body: String
    var supersedes: String? = nil
    /// The exact text is shown and recorded as is: the kind and body cannot change.
    var isFixed = false
}

struct ComplementaryNoteEditor: View {
    @State var draft: ComplementaryNoteDraft
    let saving: Bool
    let issue: String?
    let onCancel: () -> Void
    let onSave: (ComplementaryNoteDraft) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.title).font(.title2.bold())
            Text("A nota é registrada no prontuário com autenticação deste Mac e não é editada nem apagada pelo OpenPEP. Para mudar, registre outra que a substitua. A IA segue as notas vigentes ao reconstruir o resumo e o IPS.")
                .font(.callout).foregroundStyle(.secondary)
            if let supersedes = draft.supersedes {
                Text("Substitui a nota \(supersedes)").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Tipo", selection: $draft.kind) {
                ForEach(ComplementaryNoteKind.allCases) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented).disabled(draft.isFixed)
            if draft.isFixed {
                ScrollView {
                    Text(draft.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 140)
            } else {
                TextEditor(text: $draft.body).frame(minHeight: 160)
                    .accessibilityLabel("Texto da nota complementar")
                Text("Escreva a correção completa: a nota deve ser compreensível sozinha, sem depender do texto do resumo.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancelar", action: onCancel).keyboardShortcut(.cancelAction).disabled(saving)
                Button("Autenticar e registrar") { onSave(draft) }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving || draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(minWidth: 560, idealWidth: 640, minHeight: 420)
    }
}

/// The patient's notes, newest first; superseded and altered notes stay visible.
struct ComplementaryNoteList: View {
    let notes: [ComplementaryNoteStatus]
    let canWrite: Bool
    let onReplace: (ComplementaryNoteSummary) -> Void

    var body: some View {
        let supersededBy = ComplementaryNotes.supersededBy(notes)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(notes.reversed(), id: \.id) { status in
                if let note = status.verified {
                    let replacement = supersededBy[note.metadata.complementaryID]
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(note.metadata.kind.label).font(.callout.weight(.semibold))
                                .strikethrough(replacement != nil)
                            Text(PatientWikiView.displayDate(note.metadata.createdAt))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if replacement == nil {
                                Button("Substituir…") { onReplace(note) }.disabled(!canWrite)
                            }
                        }
                        Text(replacement.map { "Substituída por \($0)" } ?? "Vigente")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(note.body).font(.callout).textSelection(.enabled)
                            .foregroundStyle(replacement == nil ? .primary : .secondary)
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Label("Nota complementar \(status.id) com alteração detectada; fora da IA.",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}
