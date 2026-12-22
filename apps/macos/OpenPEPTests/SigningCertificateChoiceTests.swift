// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
@testable import OpenPEPAssinador
import Foundation
import Testing
@testable import OpenPEP
@testable import OpenPEPDocumentos

/// The certificate asked once per session, or kept as preferred, and asked again when it stops answering.
@MainActor struct SigningCertificateChoiceTests {
    private let vidaas = SigningCertificateChoice(id: String(repeating: "a", count: 64), vidaas: true, name: "MEDICO SINTETICO:52998224725")
    private let keychain = SigningCertificateChoice(id: String(repeating: "b", count: 64), vidaas: false, name: "OUTRO MEDICO SINTETICO")

    private func defaults() throws -> UserDefaults {
        let name = "openpep-signing-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func theSessionChoiceComesBeforeThePreferredOneAndIsForgottenWhenItDoesNotAnswer() throws {
        let memory = SigningCertificateMemory(defaults: try defaults())
        #expect(memory.current == nil)
        memory.use(keychain, asPreferred: true)
        memory.use(vidaas)
        #expect(memory.current == vidaas && memory.preferred == keychain)
        // An ended VIDaaS session: the next signature falls back to the preferred certificate.
        memory.didNotAnswer(vidaas)
        #expect(memory.session == nil && memory.current == keychain)
        // The preferred one stays in Ajustes even when it does not answer, to be tried again later.
        memory.didNotAnswer(keychain)
        #expect(memory.current == keychain)
    }

    @Test func lockingTheScreenEndsTheSessionChoiceButNotThePreferredOne() throws {
        let memory = SigningCertificateMemory(defaults: try defaults())
        memory.use(keychain, asPreferred: true)
        memory.use(vidaas)
        memory.endSession()
        #expect(memory.session == nil && memory.current == keychain)
    }

    @Test func onlyThePreferredCertificateOutlivesTheSessionAndOnlyItsIdentificationIsKept() throws {
        let store = try defaults()
        let first = SigningCertificateMemory(defaults: store)
        first.use(vidaas, asPreferred: true)
        first.use(keychain)
        let next = SigningCertificateMemory(defaults: store)
        #expect(next.session == nil && next.current == vidaas)
        let kept = try #require(store.data(forKey: SigningCertificateMemory.preferredKey))
        let fields = try #require(JSONSerialization.jsonObject(with: kept) as? [String: Any])
        #expect(Set(fields.keys) == ["id", "vidaas", "name"])
        // ICP-Brasil names end with the CPF, which is not kept.
        let synthetic = try DocumentCertificatesTests.syntheticIdentity()
        let identity = LocalPDFSigner.Identity(reference: synthetic.reference, certificate: synthetic.certificate, name: "MEDICO SINTETICO:52998224725")
        let chosen = SigningCertificateChoice(DocumentCertificate(identity: identity, source: .vidaas, icp: false))
        #expect(chosen.name == "MEDICO SINTETICO")
        #expect(!String(decoding: try JSONEncoder().encode(chosen), as: UTF8.self).contains("52998224725"))
        next.preferred = nil
        #expect(store.data(forKey: SigningCertificateMemory.preferredKey) == nil && SigningCertificateMemory(defaults: store).current == nil)
    }

    @Test func aRememberedCertificateThatIsNoLongerInTheKeychainIsNotUsed() async throws {
        let anchors = try DocumentCertificate.anchors()
        await #expect(throws: LocalSignerError.self) { try await DocumentCertificate.resolve(keychain, anchors: anchors) }
    }
}
