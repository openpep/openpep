// swift-tools-version: 6.2
// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import PackageDescription

let features: [SwiftSetting] = [.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                                .enableUpcomingFeature("InferIsolatedConformances"),
                                .enableUpcomingFeature("MemberImportVisibility")]

// The Assinador module: certificates, visible stamp, signature and the signing screen. It is the innermost module and
// depends on no other: OpenPEP Rx uses it, and OpenPEP uses both. macOS 15.2 is the OpenPEP Assinador's minimum.
// The signer sources are symbolic links to apps/openpep-rx, whose own builds compile the same files.
let package = Package(
    name: "OpenPEPAssinador",
    platforms: [.macOS("15.2")],
    products: [.library(name: "OpenPEPAssinador", targets: ["OpenPEPAssinador"])],
    targets: [
        .target(
            name: "OpenPEPAssinador",
            resources: [.copy("Resources/icp-brasil"), .copy("Resources/openpep-mark.png"),
                        .copy("Resources/AssinaturaPDF"), .copy("Resources/inter-400-latin.ttf"), .copy("Resources/inter-500-latin.ttf")],
            swiftSettings: features
        ),
    ]
)
