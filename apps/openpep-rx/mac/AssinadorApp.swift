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
        .frame(minWidth: 860, minHeight: 600)
        .onChange(of: preferences.certificate) { model.defaultChanged() }
        .onReceive(NotificationCenter.default.publisher(for: AppDelegate.openFile)) { note in
            if let url = note.object as? URL { model.open(url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.pathExtension.lowercased() == "pdf" else { return false }
            model.open(url); return true
        } isTargeted: { dropping = $0 }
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
            if model.status != SignerModel.initialStatus {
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

    private var workspace: some View {
        HSplitView {
            ScrollView { sidebar.padding(20) }
                .frame(minWidth: 290, idealWidth: 310, maxWidth: 360)
            PDFHost(view: model.pdfView)
                .frame(minWidth: 520)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 22) {
            step("01 · DOCUMENTO", "PDF aberto") {
                if let name = model.fileName { Text(name).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                Button("Trocar PDF…") { model.chooseFile() }.disabled(model.busy)
                hint("Também é possível arrastar outro PDF para a janela.")
            }
            if model.selectedIsDefault && !model.choosing, let selected = model.selected {
                step("02 · CERTIFICADO", "Certificado padrão") {
                    Text(certificateName(selected.identity.name)).font(.callout.weight(.medium))
                    hint(DefaultCertificate.label(DefaultCertificate.key(selected.source)) + ". Para deixar de usá-lo como padrão, use Ajustes (⌘,).")
                    if let notice = selected.expiryNotice { Text(notice).font(.caption).foregroundStyle(.orange) }
                    HStack {
                        Button("Consultar de novo") { model.listAgain() }
                        Button("Trocar certificado") { model.choosing = true }
                    }
                    .disabled(model.busy || model.placing)
                }
            } else {
                step("02 · CERTIFICADO", "Escolha o certificado") {
                    Button("Consultar VIDaaS Connect") { model.listVIDaaS() }.disabled(model.busy)
                    Button("Usar certificado do Keychain") { model.listKeychain() }.disabled(model.busy)
                    hint("Do Keychain, aparecem só certificados ICP-Brasil com chave guardada neste Mac. Ao assinar, o macOS pede sua permissão.")
                    Picker("Titular", selection: $model.selectedID) {
                        Text("Nenhum certificado selecionado").tag("")
                        ForEach(model.choices) { Text($0.label).tag($0.id) }
                    }
                    .disabled(model.choices.isEmpty || model.busy)
                    if let selected = model.selected {
                        if let notice = selected.expiryNotice { Text(notice).font(.caption).foregroundStyle(.orange) }
                        if !model.selectedIsDefault {
                            Toggle("Usar como certificado padrão neste Mac", isOn: $model.rememberAsDefault).disabled(model.busy)
                            hint("Fica guardado depois da primeira assinatura: nas próximas, o app já abre com ele.")
                        }
                    }
                }
            }
            step("03 · ASSINATURA", "Posicione e assine") {
                Picker("Tamanho", selection: $model.size) {
                    ForEach(SignerModel.sizes, id: \.1) { Text($0.0).tag($0.1) }
                }
                .pickerStyle(.segmented)
                .disabled(model.busy || model.placing)
                Button(model.placing ? "Cancelar posicionamento" : "Posicionar assinatura") { model.togglePlacing() }
                    .disabled(!model.placing && !model.canPlace)
                Button("Assinar sem marca visual") { model.withoutMark() }
                    .buttonStyle(.link).disabled(!model.canPlace || model.placing)
                    .opacity(model.canPlace && !model.placing ? 1 : 0.4)
                Toggle("Revisei a prévia e autorizo a assinatura deste PDF", isOn: $model.authorized)
                    .disabled(model.prepared == nil || model.busy)
                Button { model.sign() } label: { Text("Assinar").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!model.canSign)
                    .opacity(model.canSign ? 1 : 0.45)
                if model.signed != nil { Button("Salvar PDF assinado…") { model.save() } }
                hint("Com VIDaaS, a autorização é feita no Connect. Com o Keychain, o macOS pede sua permissão. Se a operação falhar, posicione a assinatura de novo.")
            }
            HStack(alignment: .top, spacing: 8) {
                if model.busy { ProgressView().controlSize(.small) }
                Text(model.status).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func step<Content: View>(_ label: String, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary).tracking(1)
            Text(title).font(.title3.weight(.semibold))
            content()
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
