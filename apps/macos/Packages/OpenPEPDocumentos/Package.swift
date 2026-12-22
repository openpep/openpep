// swift-tools-version: 6.2
// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import PackageDescription

let features: [SwiftSetting] = [.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                                .enableUpcomingFeature("InferIsolatedConformances"),
                                .enableUpcomingFeature("MemberImportVisibility")]

// Prescriptions and documents shared by the macOS apps. It never reads the clinical record (vault).
// The signature is the module below, OpenPEPAssinador, which knows nothing of this one.
let package = Package(
    name: "OpenPEPDocumentos",
    platforms: [.macOS("26.0")],
    products: [.library(name: "OpenPEPDocumentos", targets: ["OpenPEPDocumentos"]),
               .library(name: "OpenPEPRx", targets: ["OpenPEPRx"])],
    dependencies: [.package(path: "../OpenPEPAssinador")],
    targets: [
        .target(
            name: "OpenPEPDocumentos",
            dependencies: ["OpenPEPAssinador"],
            resources: [.copy("Resources/CockpitPDF"), .copy("Resources/CID10")],
            swiftSettings: features
        ),
        // The OpenPEP Rx app, except its entry point (apps/macos/OpenPEPRx).
        .target(name: "OpenPEPRx", dependencies: ["OpenPEPDocumentos", "OpenPEPAssinador"], swiftSettings: features),
        .testTarget(name: "OpenPEPRxTests", dependencies: ["OpenPEPRx", "OpenPEPAssinador"]),
        .testTarget(name: "OpenPEPDocumentosTests", dependencies: ["OpenPEPDocumentos"]),
    ]
)
