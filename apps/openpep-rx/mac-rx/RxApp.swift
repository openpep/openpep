// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import WebKit

@main
@MainActor final class RxApp: NSObject, NSApplicationDelegate {
    static func main() {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--self-check" { RxSelfCheck.run(dataDirectory: CommandLine.arguments[2]) }
        let app = NSApplication.shared, delegate = RxApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.mainMenu = menu()
        app.run()
    }

    private let service = RxService()
    private var browser: RxBrowser?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let browser = RxBrowser()
        self.browser = browser
        browser.showMain()
        service.onStop = { message in Task { @MainActor in RxBrowser.fail(message) } }
        Task {
            do { browser.load(try await service.start()) } catch { RxBrowser.fail(error.localizedDescription) }
        }
        NSApp.activate()
    }

    func applicationWillTerminate(_ notification: Notification) { service.stop() }

    /// Prints the page or PDF of the window in front.
    @objc func printPage(_ sender: Any?) {
        guard let window = NSApp.keyWindow, let view = window.contentView as? WKWebView else { return }
        let operation = view.printOperation(with: NSPrintInfo.shared)
        operation.view?.frame = view.bounds
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    private static func menu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""), menu = NSMenu(title: title)
            items.forEach(menu.addItem); item.submenu = menu; main.addItem(item)
        }
        func item(_ title: String, _ action: Selector?, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.keyEquivalentModifierMask = modifiers; return item
        }
        add("OpenPEP-Rx", [item("Sobre o OpenPEP-Rx", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""), .separator(),
            item("Ocultar o OpenPEP-Rx", #selector(NSApplication.hide(_:)), "h"), .separator(),
            item("Encerrar o OpenPEP-Rx", #selector(NSApplication.terminate(_:)), "q")])
        add("Editar", [item("Desfazer", Selector(("undo:")), "z"), item("Refazer", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item("Recortar", #selector(NSText.cut(_:)), "x"), item("Copiar", #selector(NSText.copy(_:)), "c"),
            item("Colar", #selector(NSText.paste(_:)), "v"), item("Selecionar tudo", #selector(NSText.selectAll(_:)), "a")])
        add("Arquivo", [item("Imprimir…", #selector(RxApp.printPage(_:)), "p")])
        add("Visualizar", [item("Voltar", #selector(WKWebView.goBack(_:)), "["), item("Avançar", #selector(WKWebView.goForward(_:)), "]"),
            .separator(), item("Recarregar", #selector(WKWebView.reload(_:)), "r")])
        add("Janela", [item("Minimizar", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Fechar", #selector(NSWindow.performClose(_:)), "w")])
        return main
    }
}

/// The app's windows. Pages of the local service open here; other sites open in the default browser,
/// except the SNCR sign-in, which must return to the local service in the main window with its cookie.
@MainActor final class RxBrowser: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, NSWindowDelegate {
    private let configuration: WKWebViewConfiguration = {
        let configuration = WKWebViewConfiguration()
        // Nothing of the clinical pages is kept by WebKit after the app quits.
        configuration.websiteDataStore = .nonPersistent()
        return configuration
    }()
    private var main: WKWebView?
    private var windows: [NSWindow] = []
    private var origin: String?

    func showMain() {
        let view = WKWebView(frame: .zero, configuration: configuration)
        main = view
        let window = open(view, title: "OpenPEP-Rx", size: NSSize(width: 1280, height: 860))
        window.setFrameAutosaveName("OpenPEP-Rx")
        view.loadHTMLString("<html lang='pt-BR'><body style='font:15px -apple-system;color:#555;display:grid;place-items:center;height:90vh'>Iniciando o OpenPEP-Rx…</body></html>", baseURL: nil)
    }

    func load(_ launch: URL) {
        origin = "http://127.0.0.1:\(launch.port ?? RxService.port)"
        main?.load(URLRequest(url: launch))
    }

    static func fail(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "O OpenPEP-Rx não pode continuar"
        alert.informativeText = message
        alert.addButton(withTitle: "Encerrar")
        alert.runModal()
        NSApp.terminate(nil)
    }

    @discardableResult private func open(_ view: WKWebView, title: String, size: NSSize) -> NSWindow {
        view.navigationDelegate = self; view.uiDelegate = self
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title; window.contentView = view; window.delegate = self
        window.isReleasedWhenClosed = false
        window.center(); window.makeKeyAndOrderFront(nil)
        windows.append(window)
        return window
    }

    private func isLocal(_ url: URL?) -> Bool {
        guard let url, let origin else { return false }
        return url.absoluteString.hasPrefix(origin + "/") || url.absoluteString == origin
    }
    private func isInert(_ url: URL?) -> Bool { ["blob", "about", "data"].contains(url?.scheme ?? "about") }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if action.shouldPerformDownload { return (.download, preferences) }
        let url = action.request.url
        if isLocal(url) || isInert(url) { return (.allow, preferences) }
        // SNCR sign-in: the local page sends the main window to the gateway, which returns to /sncr/retorno.
        if webView === main, action.targetFrame?.isMainFrame == true, url?.scheme == "https" { return (.allow, preferences) }
        if let url, ["https", "http", "mailto", "tel"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
        if webView !== main, webView.url == nil || isInert(webView.url) { webView.window?.close() }
        return (.cancel, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        return !response.canShowMIMEType || disposition.lowercased().hasPrefix("attachment") ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        // The panel already asked before replacing; WebKit refuses to write over an existing file.
        try? FileManager.default.removeItem(at: url)
        return url
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let alert = NSAlert(); alert.messageText = "O arquivo não foi salvo."; alert.informativeText = error.localizedDescription; alert.runModal()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let url = action.request.url
        if let url, !isLocal(url), !isInert(url) {
            if ["https", "http", "mailto", "tel"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
            return nil
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        open(view, title: "OpenPEP-Rx", size: NSSize(width: 900, height: 1000))
        return view
    }

    func webViewDidClose(_ webView: WKWebView) { webView.window?.close() }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        let alert = NSAlert(); alert.messageText = message; alert.runModal()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let alert = NSAlert(); alert.messageText = message
        alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Cancelar")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let alert = NSAlert(); alert.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24)); field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Cancelar")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return panel.runModal() == .OK ? panel.urls : nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window.contentView === main { NSApp.terminate(nil); return }
        windows.removeAll { $0 === window }
    }
}
