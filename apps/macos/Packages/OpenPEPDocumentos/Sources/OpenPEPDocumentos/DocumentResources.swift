// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// The models, fonts, ICP-Brasil chains and scripts shipped with this package.
public enum DocumentResources {
    public static let bundle = Bundle.module
    /// The app the person is using, for texts shown by views that more than one app has.
    public static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "OpenPEP"
}

public enum CockpitError: LocalizedError {
    case message(String), invalidPDF, invalidRegistry
    public var errorDescription: String? {
        switch self {
        case .message(let value): value
        case .invalidPDF: "Não foi possível preparar ou verificar o PDF. O documento não foi emitido."
        case .invalidRegistry: "O registro de números não pôde ser conferido. Nenhum número foi reutilizado."
        }
    }
}
