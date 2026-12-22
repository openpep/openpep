// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import OpenPEPDocumentos

/// "Por condição": the vault's concept pages by kind. Only reads; the lists are computed by the app.
struct VaultConceptListView: View {
    let catalog: VaultConceptCatalog
    let onOpen: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Problemas, alergias, medicamentos e procedimentos que aparecem no resumo completo de cada paciente. "
                 + "As listas são feitas pelo aplicativo, não pela IA, e acompanham os resumos.")
                .font(.callout).foregroundStyle(.secondary)
            if catalog.entries.isEmpty {
                Text("Nenhuma condição nos resumos atuais.").foregroundStyle(.secondary)
            }
            ForEach(VaultConceptKind.allCases, id: \.self) { kind in
                let entries = catalog.entries.filter { $0.kind == kind }
                if !entries.isEmpty {
                    Text(kind.title).font(.headline).padding(.top, 4)
                    ForEach(entries, id: \.path) { entry in
                        Button { onOpen(entry.path) } label: {
                            HStack {
                                Text(entry.title).multilineTextAlignment(.leading)
                                Spacer()
                                Text("\(entry.patients) \(entry.patients == 1 ? "paciente" : "pacientes")")
                                    .font(.caption).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.padding(.vertical, 4).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Abrir \(entry.title), \(entry.patients) \(entry.patients == 1 ? "paciente" : "pacientes")")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One condition: the patients whose full summaries mention it, each one opening the matching
/// subject, and the AI synthesis kept apart when there is one. Codes stay on disk, off the screen.
struct VaultConceptPageView: View {
    let page: VaultConceptPage
    /// Display names by patient id, from the open vault.
    let names: [String: String]
    /// Why the synthesis no longer matches the patient pages; empty when it does.
    var outdated: [String] = []
    var canWriteSynthesis = false
    var writingSynthesis = false
    var synthesisIssue: String? = nil
    var onWriteSynthesis: () -> Void = {}
    let onOpenPatient: (_ patientID: String, _ page: String) -> Void

    private var backlinks: [VaultConceptBacklink] {
        page.header.backlinks.sorted {
            let left = name($0), right = name($1)
            return (PatientSearch.normalize(left), left, $0.patientID) < (PatientSearch.normalize(right), right, $1.patientID)
        }
    }

    private func name(_ link: VaultConceptBacklink) -> String { names[link.patientID] ?? link.patientID }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(page.header.title).font(.title3.weight(.semibold)).textSelection(.enabled)
            Text(page.header.kind.title).font(.caption).foregroundStyle(.secondary)
            Text("Pacientes").font(.headline).padding(.top, 4)
            Text("Lista feita pelo aplicativo a partir do resumo completo de cada paciente; a IA não escreve esta parte.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(backlinks, id: \.patientID) { link in
                VStack(alignment: .leading, spacing: 2) {
                    Button(name(link)) { onOpenPatient(link.patientID, link.page) }
                        .buttonStyle(.link)
                        .accessibilityHint("Abre o assunto no resumo completo deste paciente.")
                    Text("Registrado como: " + link.labels.joined(separator: "; ") + " · última data: "
                         + (link.latestDate.map(VaultConceptBuilder.displayDate) ?? "não informada"))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            synthesisView
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var synthesisView: some View {
        Divider().padding(.vertical, 4)
        Text("Síntese da IA").font(.headline)
        if let synthesis = page.header.synthesis {
            Text("Escrita pela IA a pedido do profissional · \(PatientWikiView.displayDate(synthesis.generatedAt)) · "
                 + "\(synthesis.model). O aplicativo não a revisa.")
                .font(.caption).foregroundStyle(.secondary)
            if !outdated.isEmpty {
                Label("Desatualizada: " + outdated.joined(separator: "; ") + ".", systemImage: "exclamationmark.triangle")
                    .font(.caption)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(PatientWikiPagesView.blocks(synthesis.text).enumerated()), id: \.offset) { _, block in
                    switch block {
                    case let .heading(_, text), let .paragraph(text):
                        Text(PatientWikiInlineText.parsed(text))
                    case let .item(text):
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•").foregroundStyle(.secondary)
                            Text(PatientWikiInlineText.parsed(text))
                        }
                    }
                }
            }
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            Text("Lido: " + synthesis.sources.map { "\($0.label) \(names[$0.patientID] ?? $0.patientID)" }
                .joined(separator: "; "))
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Opcional: a IA escreve o que é comum entre esses pacientes e o que fica em aberto, citando o que leu.")
                .font(.caption).foregroundStyle(.secondary)
        }
        HStack {
            Button(page.header.synthesis == nil ? "Escrever síntese" : "Reescrever síntese", systemImage: "sparkles",
                   action: onWriteSynthesis)
                .disabled(!canWriteSynthesis || writingSynthesis)
            if writingSynthesis { ProgressView("Escrevendo síntese…").controlSize(.small) }
        }
        if let synthesisIssue { Text(synthesisIssue).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
    }
}
