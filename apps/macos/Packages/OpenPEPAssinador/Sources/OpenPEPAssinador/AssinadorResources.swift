// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// The ICP-Brasil chains, fonts, marks and PDF preparation shipped with this module.
public enum AssinadorResources {
    public static let bundle = Bundle.module
    /// The app the person is using, for texts shown by views that more than one app has.
    public static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "OpenPEP"
}
