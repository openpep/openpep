// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import PDFKit

@main enum AssinadorMain {
    static func main() {
        // Headless checks used by tests/mac-app.test.js; they never touch a real certificate.
        if CommandLine.arguments.count > 1, CommandLine.arguments[1].hasPrefix("--check-") { SelfCheck.run(CommandLine.arguments) }
        AssinadorApp.main()
    }
}

/// PDFs opened from the Finder ("Abrir com") or dropped on the Dock icon.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let openFile = Notification.Name("OpenPEPAssinadorOpenFile")
    private var pending: [URL] = []
    private var ready = false
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) else { return }
        if ready { NotificationCenter.default.post(name: Self.openFile, object: url) } else { pending = [url] }
    }
    /// Called once the window's model listens; delivers a file opened during launch.
    func windowReady() {
        ready = true
        pending.forEach { NotificationCenter.default.post(name: Self.openFile, object: $0) }
        pending = []
    }
}

struct AssinadorApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    var body: some Scene {
        Window("OpenPEP Assinador", id: "main") {
            ContentView()
                .onAppear { DispatchQueue.main.async { delegate.windowReady() } }
        }
            .defaultSize(width: 1100, height: 760)
            .commands { CommandGroup(replacing: .newItem) {} }
        Settings { SettingsView() }
    }
}

struct PDFHost: NSViewRepresentable {
    let view: PlacementView
    func makeNSView(context: Context) -> PlacementView { view }
    func updateNSView(_ nsView: PlacementView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var model = SignerModel()
    @ObservedObject private var preferences = Preferences.shared
    @State private var dropping = false

    var body: some View {
        Group {
            if model.fileName == nil { welcome } else { workspace }
        }
        .frame(minWidth: 760, minHeight: 560)
        .onReceive(NotificationCenter.default.publisher(for: AppDelegate.openFile)) { note in
            if let url = note.object as? URL { model.open(url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.pathExtension.lowercased() == "pdf" else { return false }
            model.open(url); return true
        } isTargeted: { dropping = $0 }
        .onChange(of: preferences.certificate) { model.defaultChanged() }
        .sheet(isPresented: $model.picking) { CertificatePicker(model: model) }
        .alert("Assinar \(model.fileName ?? "o PDF")?", isPresented: $model.confirming) {
            Button("Assinar") { model.confirmAndSign() }.keyboardShortcut(.defaultAction)
            Button("Mudar posição") { model.changePosition() }
            Button("Cancelar", role: .cancel) { model.cancelConfirmation() }
        } message: { Text(model.confirmMessage) }
    }

    /// First screen: the whole window is the drop area; the steps appear once a PDF is open.
    private var welcome: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.badge.arrow.up").font(.system(size: 52, weight: .light)).foregroundStyle(.secondary)
            Text("Arraste um PDF para cá").font(.title2.weight(.semibold))
            Text("Ou abra pelo Finder com “Abrir com › OpenPEP Assinador”.").foregroundStyle(.secondary)
            Button("Escolher arquivo…") { model.chooseFile() }.controlSize(.large).padding(.top, 4)
            Text("Até 20 MB e 50 páginas. PDFs com formulários ou assinaturas anteriores não são aceitos nesta versão.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380).padding(.top, 6)
            if !model.status.isEmpty {
                Text(model.status).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(dropping ? Color.accentColor : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .background(RoundedRectangle(cornerRadius: 18).fill(dropping ? Color.accentColor.opacity(0.08) : .clear))
                .padding(24)
        }
    }

    /// The document fills the window; one bar below with the certificate (discreet) and Assinar.
    private var workspace: some View {
        VStack(spacing: 0) {
            // Above the document, not over it: while placing, every click inside the PDF view places the stamp.
            if model.placing { placingBanner; Divider() }
            PDFHost(view: model.pdfView)
            Divider()
            bottomBar
        }
        .navigationTitle(model.fileName ?? "OpenPEP Assinador")
        .toolbar {
            ToolbarItem {
                Button("Abrir outro PDF…") { model.chooseFile() }.disabled(model.busy || model.placing)
            }
        }
    }

    private var placingBanner: some View {
        HStack(spacing: 14) {
            Label("Clique onde a assinatura deve ficar", systemImage: "cursorarrow.click")
            Button("Assinar sem marca visual") { model.withoutMark() }.buttonStyle(.link)
            Button("Cancelar") { model.cancelPlacing() }.keyboardShortcut(.cancelAction)
        }
        .font(.callout)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.1))
    }

    private var bottomBar: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Button { model.choose() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.seal")
                        Text(model.selected?.name ?? "Nenhum certificado escolhido")
                        Text("· trocar").foregroundStyle(Color.accentColor)
                    }
                }
                .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                .disabled(model.busy || model.placing || model.signed != nil)
                .help("Escolher outro certificado")
                if let notice = model.selected?.expiryNotice { Text(notice).font(.caption).foregroundStyle(.orange) }
                if !model.status.isEmpty {
                    Text(model.status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            viewingControls
            Spacer(minLength: 12)
            if model.busy { ProgressView().controlSize(.small) }
            if model.signed != nil, model.savedName == nil {
                Button("Salvar PDF assinado…") { model.save() }.buttonStyle(.borderedProminent).controlSize(.large)
            } else if model.signed != nil {
                Button("Salvar de novo…") { model.save() }
                Button("Assinar outro PDF…") { model.chooseFile() }.buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                Button { model.assinar() } label: { Text("Assinar").frame(minWidth: 110) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSign)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }
}

extension ContentView {
    /// Pages and zoom, in the middle of the bottom bar. Dragging the document pans it; pinch and scroll also work.
    var viewingControls: some View {
        HStack(spacing: 4) {
            Button { model.previousPage() } label: { Image(systemName: "chevron.up").accessibilityLabel("Página anterior") }
                .help("Página anterior (⌥↑)").keyboardShortcut(.upArrow, modifiers: .option)
                .disabled(model.currentPage <= 1)
            Text("\(model.currentPage) de \(model.pageCount)").monospacedDigit().frame(minWidth: 52)
            Button { model.nextPage() } label: { Image(systemName: "chevron.down").accessibilityLabel("Próxima página") }
                .help("Próxima página (⌥↓)").keyboardShortcut(.downArrow, modifiers: .option)
                .disabled(model.currentPage >= model.pageCount)
            Divider().frame(height: 16).padding(.horizontal, 6)
            Button { model.zoomOut() } label: { Image(systemName: "minus.magnifyingglass").accessibilityLabel("Reduzir") }
                .help("Reduzir (⌘−)").keyboardShortcut("-", modifiers: .command)
            Text("\(model.zoomPercent)%").monospacedDigit().frame(minWidth: 44)
            Button { model.zoomIn() } label: { Image(systemName: "plus.magnifyingglass").accessibilityLabel("Ampliar") }
                .help("Ampliar (⌘+)").keyboardShortcut("+", modifiers: .command)
            Button { model.fitPage() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").accessibilityLabel("Página inteira") }
                .help("Página inteira (⌘0)").keyboardShortcut("0", modifiers: .command)
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// The certificate sheet: one list, whatever holds the key (VIDaaS or the keychain).
struct CertificatePicker: View {
    @ObservedObject var model: SignerModel
    /// Open on first use (no default yet); afterwards it stays one line, until the list comes back empty.
    @State private var showHelp = Preferences.shared.certificate == nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Escolha o certificado").font(.title3.weight(.semibold))
            Text("Certificados ICP-Brasil disponíveis neste Mac.").foregroundStyle(.secondary)
            List(selection: $model.pickerID) {
                ForEach(model.choices) { choice in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(choice.name)
                        Text(choice.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .tag(Optional(choice.id))
                }
                if model.loadingChoices {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Procurando certificados…").foregroundStyle(.secondary) }
                }
            }
            .frame(height: 160)
            Toggle("Usar como padrão (não perguntar de novo)", isOn: $model.rememberAsDefault)
            if let note = model.pickerNote {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("Não encontrou o seu certificado?", isExpanded: $showHelp) { CertificateHelp(model: model).padding(.top, 6) }
                .font(.callout)
            HStack {
                Button("Atualizar lista") { model.reloadChoices() }.disabled(model.loadingChoices)
                Spacer()
                Button("Cancelar", role: .cancel) { model.cancelChoice() }.keyboardShortcut(.cancelAction)
                Button("Continuar") { model.confirmChoice() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.pickerID == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
        // The sheet follows its content, so opening the help makes it taller instead of cutting the text.
        .fixedSize(horizontal: false, vertical: true)
        // Back from Acesso às Chaves or the VIDaaS Connect: the list shows what was imported or unlocked meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.reloadChoices() }
        .onChange(of: model.loadingChoices) { if !model.loadingChoices, model.choices.isEmpty { showHelp = true } }
    }
}

/// How to get a certificate onto the list: an A1 file goes into Acesso às Chaves; VIDaaS needs the Connect running.
struct CertificateHelp: View {
    @ObservedObject var model: SignerModel
    static let vidaasConnect = URL(string: "https://validcertificadora.com.br/pages/o-que-e-o-vidaas-connect")!

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Certificado A1 (arquivo .pfx ou .p12)").fontWeight(.semibold)
                Text("Importe o arquivo uma vez. O Acesso às Chaves pede a senha do arquivo e guarda o certificado neste Mac.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Importar certificado…") { model.importCertificate() }
                    .help("Abre o arquivo no Acesso às Chaves, que pede a senha e o importa para este Mac")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Certificado em nuvem VIDaaS").fontWeight(.semibold)
                Text("""
                1. Instale o VIDaaS Connect para Mac, da Valid, e entre nele com o app VIDaaS do celular.
                2. Deixe o Connect aberto enquanto assina: é por ele que o Assinador encontra o certificado.
                3. Se o certificado não aparecer: no Connect, abra Meus certificados, clique em ⋯ no canto superior direito e escolha Recarregar certificados. Depois clique em Atualizar lista; se ainda faltar, feche e abra o OpenPEP Assinador.
                """).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Link("Baixar o VIDaaS Connect (site da Valid)", destination: Self.vidaasConnect)
            }
        }
        .font(.callout)
    }
}
