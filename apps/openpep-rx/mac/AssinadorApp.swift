// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPAssinador
import SwiftUI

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
    @State private var incoming: URL?
    var body: some Scene {
        Window("OpenPEP Assinador", id: "main") {
            AssinadorView(note: "Ou abra pelo Finder com “Abrir com › OpenPEP Assinador”.", incoming: $incoming)
                .frame(minWidth: 760, minHeight: 560)
                .onReceive(NotificationCenter.default.publisher(for: AppDelegate.openFile)) { incoming = $0.object as? URL }
                .onAppear { DispatchQueue.main.async { delegate.windowReady() } }
        }
            .defaultSize(width: 1100, height: 760)
            .commands { CommandGroup(replacing: .newItem) {} }
        Settings { PreferredCertificateSettings().padding(20).frame(width: 520).fixedSize(horizontal: false, vertical: true) }
    }
}
