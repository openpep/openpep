// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Testing
@testable import OpenPEP

/// The Assinador section offers the signed copy under the name the patient import also uses.
struct PDFSignerTests {
    @Test func theSignedCopyKeepsTheOriginalNameWithASuffix() {
        #expect(SignedPDFStaging.signedName(for: "declaracao.pdf") == "declaracao-assinado.pdf")
        #expect(SignedPDFStaging.signedName(for: "exame.2026.pdf") == "exame.2026-assinado.pdf")    }
}
