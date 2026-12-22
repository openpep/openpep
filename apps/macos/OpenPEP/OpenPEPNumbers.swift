// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPDocumentos
import OpenPEPRx
import SwiftUI

/// OpenPEP's own number vault, in the app's container. It is never in the record's folder, which may exist on two Macs.
@MainActor enum OpenPEPNumbers {
    static let directory = URL.applicationSupportDirectory.appending(path: "Numeros SNCR")
    static let desk: NumberDesk = {
        let desk = NumberDesk(directory: directory, secrets: KeychainSecrets(service: "br.com.openpep.numeros"), owner: .openpep)
        desk.open()
        return desk
    }()
    /// Without a vault yet there is nothing to look up, and looking does not create one.
    static var existing: NumberDesk? { FileManager.default.fileExists(atPath: directory.path) ? desk : nil }
}

extension NumberVault.Number {
    var prescription: CockpitPrescription? { if case let .prescription(draft) = draft?.content { draft } else { nil } }
}

extension RxDraft {
    /// Only what the prescription itself says, so the same document has the same hash whenever it is reopened.
    init(_ draft: CockpitPrescription, patientID: String, encounterID: String?) throws {
        guard OpenPEPIdentifier.isPatient(patientID), let patient = Self.patient(patientID) else { throw CockpitError.invalidRegistry }
        self.init(id: draft.id, patientID: patient, patient: DocumentPatient(name: draft.paciente.nome), content: .prescription(draft), date: draft.date, encounterID: encounterID)
    }
    static func patient(_ id: String) -> UUID? { UUID(uuidString: String(id.dropFirst(3))) }
}

@MainActor extension UnifiedPrescription {
    /// A number given up stays with its document, so its item becomes another document. The list opens to changes only when
    /// nothing else in it could already be signed, archived or numbered.
    mutating func leaveAbandoned(_ desk: NumberDesk) -> Bool {
        func state(_ id: UUID) -> NumberVault.NumberState? { desk.number(of: id)?.state }
        let ids = [draft.id] + draft.medications.map(\.id)
        guard ids.contains(where: { state($0) == .voided }) else { return false }
        let alone = draft.medications.allSatisfy { state($0.id) == .voided }
        if state(draft.id) == .voided { draft.id = UUID(); resumedDocumentID = nil }
        for index in draft.medications.indices where state(draft.medications[index].id) == .voided { draft.medications[index].id = UUID() }
        if alone { locked = false }
        return true
    }
    /// The list of a number given up, coming back as other documents with the same items.
    func succeeds(_ other: Self, _ desk: NumberDesk?) -> Bool {
        guard let desk, ([other.draft.id] + other.draft.medications.map(\.id)).contains(where: { desk.number(of: $0)?.state == .voided }) else { return false }
        return hasSameItems(as: other)
    }
    private func hasSameItems(as other: Self) -> Bool {
        func items(_ list: Self) -> [CockpitPrescription.Medication] { list.draft.medications.map { var item = $0; item.id = draft.id; return item } }
        return legacyText == other.legacyText && items(self) == items(other)
    }
}

struct OpenPEPNumbersView: View {
    let desk: NumberDesk
    let prescriber: CockpitPrescription.Prescriber
    /// False while a document of the review has a number.
    let allowsEnvironmentChange: Bool
    /// Free numbers of the record's old file, which this vault does not take.
    let earlierNumbers: Int
    let onClose: () -> Void
    @AppStorage(NumbersView.cnpjKey) private var cnpj = ""
    @State private var next: SNCREnvironment?

    /// A document with a number stays in the environment of that number.
    private var canChange: Bool { allowsEnvironmentChange && desk.pending.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Meus números").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Fechar", action: onClose).keyboardShortcut(.cancelAction)
                }
                HStack {
                    Picker("Ambiente do SNCR", selection: Binding(get: { desk.environment }, set: { if $0 != desk.environment { next = $0 } })) {
                        ForEach(SNCREnvironment.allCases, id: \.self) { Text($0.label.capitalized).tag($0) }
                    }.pickerStyle(.segmented).fixedSize().disabled(!canChange)
                    Spacer()
                    Text("CNPJ do mantenedor").foregroundStyle(.secondary)
                    TextField("CNPJ do mantenedor", text: $cnpj, prompt: Text("Só para pedir pelo app")).textFieldStyle(.roundedBorder).frame(width: 190)
                }
                if !canChange { Text("Para trocar de ambiente, conclua ou inutilize antes as receitas com número reservado.").font(.callout).foregroundStyle(.secondary) }
                if earlierNumbers > 0 {
                    Text("O arquivo antigo deste prontuário ainda tem \(earlierNumbers) número(s) livre(s). Eles não são usados, porque a mesma pasta pode estar em outro Mac.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(20)
            Divider()
            NumbersView(desk: desk, prescriber: prescriber, cnpjPlace: "CNPJ do mantenedor, acima",
                pendingHelp: "O número já está separado para cada receita. Continue pela consulta do paciente ou inutilize.", onResume: nil,
                onGiveUp: { number in
                    guard let id = number.documentID else { return }
                    try desk.onVault { try $0.void(id, reason: "Emissão abandonada pelo médico.") }
                })
        }
        .frame(width: 760, height: 680)
        .confirmationDialog(next == .production ? "Ativar o SNCR de produção neste Mac?" : "Voltar ao SNCR de homologação?",
            isPresented: Binding(get: { next != nil }, set: { if !$0 { next = nil } }), titleVisibility: .visible) {
            Button(next == .production ? "Ativar produção" : "Usar homologação") { if let next { desk.use(next) }; next = nil }
        } message: { Text(next == .production
            ? "As receitas passam a usar números reais do SNCR e saem sem a marca de ensaio. Os estoques de homologação e produção são separados. O app confere a integridade da assinatura, não a política ICP-Brasil; a responsabilidade pela emissão é do profissional."
            : "As receitas voltam a sair marcadas como ensaio, com os números de homologação. Os números de produção permanecem guardados.") }
    }
}
