// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import OpenPEPAssinador

extension LocalDocumentSigningView {
    /// The Assinador's screen for a document of this app: without a stamp, the PDF renderer prepares the signature.
    public init(title: String, pdf: Data, subtitle: String? = nil, retryTitle: String? = nil, layout: Layout = .sheet,
                onSigned: @escaping (Data) async throws -> Void, onClose: @escaping () -> Void, onAnother: (() -> Void)? = nil) {
        self.init(title: title, pdf: pdf, subtitle: subtitle, retryTitle: retryTitle, layout: layout,
                  prepareInvisible: { try await CockpitPDFRenderer().prepareSignature($0) },
                  onSigned: onSigned, onClose: onClose, onAnother: onAnother)
    }
}
