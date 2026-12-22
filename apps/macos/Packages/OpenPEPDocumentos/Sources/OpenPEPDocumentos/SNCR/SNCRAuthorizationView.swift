// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import WebKit

/// gov.br login inside the app. The return address is intercepted before it loads, so the session id never
/// reaches the server of that address.
public struct SNCRAuthorizationView: NSViewRepresentable {
    public let intent: SNCRClient.Intent
    public let onReturn: (URL) -> Void
    public let onError: (String) -> Void
    public init(intent: SNCRClient.Intent, onReturn: @escaping (URL) -> Void, onError: @escaping (String) -> Void) {
        self.intent = intent; self.onReturn = onReturn; self.onError = onError
    }
    public func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    public func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: intent.loginURL))
        return view
    }
    public func updateNSView(_ view: WKWebView, context: Context) {}
    public final class Coordinator: NSObject, WKNavigationDelegate {
        public let parent: SNCRAuthorizationView
        public var finished = false
        public init(parent: SNCRAuthorizationView) { self.parent = parent }
        public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url, url.scheme == "https" else { decisionHandler(.cancel); return }
            if url.host == parent.intent.callback.host {
                // Intercept before navigating to the callback server: session never leaves for the platform site.
                decisionHandler(.cancel)
                guard !finished else { return }; finished = true
                do { _ = try parent.intent.session(from: url); parent.onReturn(url) }
                catch { parent.onError("O retorno do SNCR não corresponde ao pedido iniciado.") }
            } else if !finished, SNCRClient.allowsAuthorization(url) { decisionHandler(.allow) }
            else {
                decisionHandler(.cancel)
                guard !finished else { return }; finished = true
                parent.onError("O login tentou abrir um endereço fora da Anvisa ou do acesso gov.br. A navegação foi interrompida.")
            }
        }
        public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard !finished else { return }; finished = true
            parent.onError("Não foi possível concluir o login. Nenhum pedido de números foi enviado.")
        }
    }
}
