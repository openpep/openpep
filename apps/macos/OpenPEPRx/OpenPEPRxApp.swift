// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import OpenPEPRx
import SwiftUI

/// Only the entry point: the app itself is the OpenPEPRx library of Packages/OpenPEPDocumentos.
@main struct OpenPEPRxApp: App {
    private let model: Result<RxModel, any Error>
    init() {
        if CommandLine.arguments.contains(RxSelfCheck.argument) {
            model = .failure(CancellationError())
            Task { @MainActor in
                do { try await RxSelfCheck.run { print("ok " + $0) }; exit(0) }
                catch { print("falhou: " + error.localizedDescription); exit(1) }
            }
            return
        }
        RxModel.removeDeliveryCopies()
        model = Result { try RxModel(root: RxStore.defaultRoot()) }
    }
    var body: some Scene {
        Window("OpenPEP Rx", id: "principal") {
            switch model {
            case let .success(model): RxRootView(model: model).disclosureGroupStyle(WholeRowDisclosureStyle())
            case let .failure(error):
                ContentUnavailableView("Não foi possível abrir os dados", systemImage: "externaldrive.badge.exclamationmark", description: Text(error.localizedDescription))
                    .frame(minWidth: 600, minHeight: 400)
            }
        }
        .defaultSize(width: 1180, height: 820)
        Settings { if case let .success(model) = model { RxSettingsView(model: model).disclosureGroupStyle(WholeRowDisclosureStyle()) } }
    }
}
