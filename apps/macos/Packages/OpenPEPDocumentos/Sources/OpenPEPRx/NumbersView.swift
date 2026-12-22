// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPDocumentos
import SwiftUI
import UniformTypeIdentifiers

/// Balance, requests, transfer and backup of the vault, the same in both apps.
public struct NumbersView: View {
    public static let cnpjKey = "openpep.sncr.platform.cnpj"
    static let callback = URL(string: "https://rx.openpep.com.br/sncr/retorno")!
    static let page = URL(string: "https://rx.openpep.com.br/sncr/")!
    let desk: NumberDesk
    let prescriber: CockpitPrescription.Prescriber
    /// Where the CNPJ is filled in, for the message that asks for it.
    let cnpjPlace: String
    /// Nil when an interrupted emission goes on somewhere else, said in `pendingHelp`.
    let onResume: ((NumberVault.Number) -> Void)?
    let pendingHelp: String
    let onGiveUp: (NumberVault.Number) throws -> Void
    @State private var type = "NRB"
    @State private var quantity = 10
    @State private var intent: SNCRClient.Intent?
    @State private var confirms = false
    @State private var sending = false
    @State private var error: String?
    @State private var notice: String?
    @State private var givingUp: NumberVault.Number?
    @State private var transferring: String?
    @State private var recoveryKey: String?
    @State private var restoring: RestoreFile?
    struct RestoreFile: Identifiable { let id = UUID(); let data: Data }

    public init(desk: NumberDesk, prescriber: CockpitPrescription.Prescriber, cnpjPlace: String, pendingHelp: String,
                onResume: ((NumberVault.Number) -> Void)?, onGiveUp: @escaping (NumberVault.Number) throws -> Void) {
        self.desk = desk; self.prescriber = prescriber; self.cnpjPlace = cnpjPlace; self.pendingHelp = pendingHelp
        self.onResume = onResume; self.onGiveUp = onGiveUp
    }
    private var range: Bool { ["RCE", "RET"].contains(type) }
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let issue = desk.issue {
                    Label(issue, systemImage: "lock.trianglebadge.exclamationmark").foregroundStyle(.red)
                    Button("Tentar de novo") { desk.open() }
                    Text("Enquanto isso, receitas simples e outros documentos continuam funcionando.").font(.callout).foregroundStyle(.secondary)
                }
                if let error { Text(error).foregroundStyle(.red) }
                if let notice { Text(notice).foregroundStyle(.secondary) }
                balance
                if !desk.pending.isEmpty { pending }
                request
                history
                backup
            }.padding(24).frame(maxWidth: 820, alignment: .leading).frame(maxWidth: .infinity)
        }
        .navigationTitle("Meus números · " + (desk.environment == .production ? "produção" : "ensaio"))
        .confirmationDialog("Pedir números ao SNCR de \(desk.environment.label)?", isPresented: $confirms, titleVisibility: .visible) {
            Button("Continuar para o gov.br") { begin() }
        } message: { Text((desk.environment == .production ? "São números reais, vinculados ao seu registro e contados na sua cota. " : "") + "O pedido é registrado antes do envio e nunca é repetido em caso de dúvida.") }
        .confirmationDialog("Abandonar este documento e inutilizar o número?", isPresented: Binding(get: { givingUp != nil }, set: { if !$0 { givingUp = nil } }), titleVisibility: .visible) {
            Button("Inutilizar número", role: .destructive) { if let number = givingUp { attempt { try onGiveUp(number) } }; givingUp = nil }
        } message: { Text("O número não volta a ser oferecido.") }
        .confirmationDialog("Transferir os números disponíveis para outro aplicativo ou Mac?", isPresented: Binding(get: { transferring != nil }, set: { if !$0 { transferring = nil } }), titleVisibility: .visible) {
            Button("Transferir e salvar arquivo…") { if let type = transferring { transfer(type) }; transferring = nil }
        } message: { Text("Eles saem deste cofre e só valem onde o arquivo for importado. O arquivo contém os números: guarde-o com cuidado.") }
        .sheet(item: Binding(get: { intent.map(Login.init) }, set: { if $0 == nil { intent = nil } })) { login in
            VStack(spacing: 0) {
                HStack { Text("gov.br · SNCR de \(desk.environment.label)").font(.headline); Spacer(); Button("Cancelar") { cancel() } }.padding()
                SNCRAuthorizationView(intent: login.intent, onReturn: finish, onError: { message in error = message; cancel() })
            }.frame(width: 820, height: 720).interactiveDismissDisabled()
        }
        .sheet(item: $restoring) { file in RestoreNumbersView(desk: desk, file: file.data) { restoring = nil } }
        .alert("Chave de recuperação", isPresented: Binding(get: { recoveryKey != nil }, set: { if !$0 { recoveryKey = nil } })) {
            Button("Copiar") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(recoveryKey ?? "", forType: .string) }
            Button("Já anotei", role: .cancel) {}
        } message: { Text("\(recoveryKey ?? "")\n\nSem esta chave o backup não abre. Ela não será mostrada de novo nem fica guardada no app.") }
    }
    private struct Login: Identifiable { let intent: SNCRClient.Intent; var id: UUID { intent.id } }

    private var balance: some View {
        GroupBox("Disponíveis") {
            VStack(spacing: 8) {
                ForEach(SNCRNumbering.types, id: \.self) { type in
                    HStack {
                        Text(CockpitPrescription.names[type] ?? type); Spacer()
                        Text("\(desk.available(type, prescriber: prescriber.key))").monospacedDigit()
                        Button("Transferir…") { transferring = type }.controlSize(.small).disabled(desk.available(type, prescriber: prescriber.key) == 0)
                    }
                }
            }.padding(8)
        }
    }
    private var pending: some View {
        GroupBox("Emissões interrompidas") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(desk.pending) { number in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(number.id) · \(CockpitPrescription.names[number.type] ?? number.type)")
                            Text(number.draft.map { $0.patient.name + " · " + $0.summary } ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let onResume { Button("Continuar") { onResume(number) } }
                        Button("Inutilizar…", role: .destructive) { givingUp = number }
                    }
                }
                Text(pendingHelp).font(.callout).foregroundStyle(.secondary)
            }.padding(8)
        }
    }
    private var request: some View {
        GroupBox("Pedir ou importar") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Picker("Tipo", selection: $type) { ForEach(SNCRNumbering.types, id: \.self) { Text(CockpitPrescription.names[$0] ?? $0).tag($0) } }.fixedSize()
                    if range { Text("Faixa de 1.000 números, até 3 por mês").foregroundStyle(.secondary) }
                    else { Stepper("Quantidade: \(quantity)", value: $quantity, in: 10...50, step: 5) }
                    Spacer()
                    Button("Pedir pelo gov.br…") { confirms = true }.buttonStyle(.borderedProminent)
                        .disabled(sending || desk.vault == nil || !prescriber.isComplete)
                }
                if sending { ProgressView("Registrando a resposta do SNCR…").controlSize(.small) }
                Divider()
                HStack {
                    Text("Se o login não abrir aqui, peça pelo navegador e importe o arquivo.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Link("Abrir a página", destination: Self.page)
                    Button("Importar arquivo…") { importFile() }.disabled(desk.vault == nil || !prescriber.isComplete)
                }
            }.padding(8)
        }
    }
    @ViewBuilder private var history: some View {
        let requests = desk.requests
        if !requests.isEmpty {
            GroupBox("Pedidos e importações") {
                VStack(spacing: 8) {
                    ForEach(requests.reversed()) { item in
                        HStack {
                            Text(item.createdAt.formatted(date: .numeric, time: .shortened))
                            Text("\(CockpitPrescription.names[item.type] ?? item.type) · \(item.quantity)"); Spacer()
                            Text(Self.label(item.state)).foregroundStyle([.uncertain, .quarantine].contains(item.state) ? .orange : .secondary)
                        }.font(.callout)
                    }
                    if requests.contains(where: { [.uncertain, .quarantine].contains($0.state) }) {
                        Text("Um pedido incerto ou em quarentena pode ter gerado números no SNCR. O app não o repete e o conta no seu limite; confira no portal da Anvisa.")
                            .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(8)
            }
        }
    }
    private var backup: some View {
        GroupBox("Cópia de segurança") {
            HStack {
                Text("Os números ficam cifrados neste Mac, e a chave não sai dele. Faça um backup depois de cada pedido.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Fazer backup…") { makeBackup() }.disabled(desk.vault == nil)
                Button("Restaurar…") { attempt { if let data = try Self.open([.data]) { restoring = RestoreFile(data: data) } } }
            }.padding(8)
        }
    }
    static func label(_ state: NumberVault.RequestState) -> String {
        switch state {
        case .prepared: "Aguardando login"
        case .sending: "Enviando"
        case .received: "Recebido"
        case .refused: "Recusado pelo SNCR"
        case .notSent: "Login não confirmado; nada foi pedido"
        case .uncertain: "Resultado incerto"
        case .quarantine: "Em quarentena"
        case .cancelled: "Cancelado antes do envio"
        case .imported: "Importado"
        }
    }
    private func attempt(_ work: () throws -> Void) { error = nil; notice = nil; do { try work() } catch { self.error = error.localizedDescription } }
    private func begin() {
        attempt {
            let who = prescriber, cnpj = (desk.defaults.string(forKey: Self.cnpjKey) ?? "").filter(\.isNumber)
            guard !range || cnpj.count == 14 else { throw CockpitError.message("Este tipo exige o CNPJ do mantenedor da ferramenta. Informe em \(cnpjPlace).") }
            let value = SNCRClient.Intent(environment: desk.environment, id: UUID(), state: UUID().uuidString + UUID().uuidString, createdAt: Date(), callback: Self.callback,
                type: type, quantity: range ? 1000 : quantity, registration: who.crm, uf: who.uf, cnpj: cnpj)
            try desk.onVault { try $0.prepare(value, prescriber: who.key) }
            intent = value
        }
    }
    private func cancel() {
        guard let value = intent else { return }
        intent = nil
        do { try desk.onVault { try $0.cancel(value.id) } } catch { self.error = error.localizedDescription }
    }
    private func finish(_ url: URL) {
        guard !sending, let value = intent else { return }
        intent = nil; sending = true; error = nil
        Task { @MainActor in
            defer { sending = false }
            do {
                try await desk.request(value, returned: url)
                notice = desk.vault?.requests.first { $0.id == value.id }.map { Self.label($0.state) + "." }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func importFile() {
        attempt {
            guard let data = try Self.open([.json]) else { return }
            let batch = try NumberBatch(file: data)
            try desk.onVault { try $0.importBatch(batch, prescriber: prescriber) }
            notice = "\(batch.quantity) números de \(CockpitPrescription.names[batch.type] ?? batch.type) importados. Apague o arquivo que você baixou."
        }
    }
    private func transfer(_ type: String) {
        attempt {
            // The place to save is chosen first: once the numbers leave the vault, the file is the only copy.
            guard let url = Self.destination("Números \(CockpitPrescription.names[type] ?? type).json") else { return }
            try Data().write(to: url)
            let data = try desk.onVault { try $0.transfer(type, prescriber: prescriber).file() }
            do { try data.write(to: url) } catch {
                // The file system refused after accepting: the numbers go to the clipboard rather than being lost.
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
                throw CockpitError.message("O arquivo não pôde ser salvo. O conteúdo foi copiado: cole em um arquivo de texto agora.")
            }
            notice = "Arquivo salvo. Importe-o no outro aplicativo."
        }
    }
    private func makeBackup() {
        attempt {
            guard let url = Self.destination("Backup dos números \(Date().formatted(.iso8601.year().month().day())).openpeprx") else { return }
            let result = try desk.onVault { try $0.backup() }
            try result.file.write(to: url, options: .atomic)
            recoveryKey = result.recoveryKey
        }
    }
    private static func destination(_ name: String) -> URL? {
        let panel = NSSavePanel(); panel.nameFieldStringValue = name
        return panel.runModal() == .OK ? panel.url : nil
    }
    private static func open(_ types: [UTType]) throws -> Data? {
        let panel = NSOpenPanel(); panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max <= 50_000_000 else { throw CockpitError.message("O arquivo é grande demais.") }
        return try Data(contentsOf: url)
    }
}

struct RestoreNumbersView: View {
    let desk: NumberDesk
    let file: Data
    let onClose: () -> Void
    @State private var key = ""
    @State private var sure = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Restaurar os números").font(.title2)
            if let date = NumberVault.backupDate(file) { Text("Backup de " + date.formatted(date: .long, time: .shortened)).foregroundStyle(.secondary) }
            TextField("Chave de recuperação", text: $key).textFieldStyle(.roundedBorder).font(.body.monospaced())
            Toggle("Garanto que nenhuma receita numerada foi emitida depois deste backup, em nenhum computador", isOn: $sure)
            Text(sure ? "Os números que este Mac se lembra de ter usado continuam indisponíveis." : "Sem essa garantia, os números ainda livres no backup serão inutilizados, para que nenhum saia em duas receitas.")
                .font(.callout).foregroundStyle(.secondary)
            Text("O cofre atual é guardado ao lado, sem ser apagado.").font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancelar", action: onClose).keyboardShortcut(.cancelAction)
                Button("Restaurar") {
                    do { try desk.restore(file, recoveryKey: key, nothingIssuedSince: sure); onClose() } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(key.isEmpty)
            }
        }.padding(24).frame(width: 540)
    }
}
