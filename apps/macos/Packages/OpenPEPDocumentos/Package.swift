// swift-tools-version: 6.2
// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import PackageDescription

// Prescriptions, documents and signature shared by the macOS apps. It never reads the clinical record (vault).
// The signer sources are symbolic links to apps/openpep-rx, whose own builds compile the same files.
let package = Package(
    name: "OpenPEPDocumentos",
    platforms: [.macOS("26.0")],
    products: [.library(name: "OpenPEPDocumentos", targets: ["OpenPEPDocumentos"])],
    targets: [
        .target(
            name: "OpenPEPDocumentos",
            resources: [.copy("Resources/icp-brasil"), .copy("Resources/openpep-mark.png"),
                        .copy("Resources/AssinaturaPDF"), .copy("Resources/CockpitPDF"), .copy("Resources/CID10")],
            swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                            .enableUpcomingFeature("InferIsolatedConformances"),
                            .enableUpcomingFeature("MemberImportVisibility")]
        ),
        .testTarget(name: "OpenPEPDocumentosTests", dependencies: ["OpenPEPDocumentos"]),
    ]
)
