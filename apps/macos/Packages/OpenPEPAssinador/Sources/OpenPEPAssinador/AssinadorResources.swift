// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// The ICP-Brasil chains, fonts, marks and PDF preparation shipped with this module.
public enum AssinadorResources {
    #if SWIFT_PACKAGE
    public static let bundle = Bundle.module
    #else
    // The OpenPEP Assinador is compiled by apps/openpep-rx/scripts/build-mac.mjs, which copies the resources into the app.
    public static let bundle = Bundle.main
    #endif
    /// The app the person is using, for texts shown by views that more than one app has.
    public static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "OpenPEP"
    /// Whether this is the OpenPEP Assinador itself, not an app that has it as a section.
    public static let standalone = Bundle.main.bundleIdentifier == "br.com.openpep.assinador"
}
