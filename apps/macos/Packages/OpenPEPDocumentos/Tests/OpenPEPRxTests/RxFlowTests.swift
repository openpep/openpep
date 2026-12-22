// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
@testable import OpenPEPAssinador
import AppKit
import Foundation
import OpenPEPDocumentos
import PDFKit
import Security
import SwiftUI
import Synchronization
import Testing
@testable import OpenPEPRx

@MainActor @Suite(.serialized) struct RxFlowTests {
    let folder: URL, defaults: UserDefaults, secrets = MemorySecrets()
    init() throws {
        _ = NSApplication.shared
        folder = try temporaryFolder()
        defaults = try #require(UserDefaults(suiteName: "openpep-rx-test-" + UUID().uuidString))
        try DoctorProfileStore.save(syntheticDoctor(), defaults: defaults)
    }
    func model() throws -> RxModel { try RxModel(root: folder, secrets: secrets, defaults: defaults) }
    static func patient() -> RxPatient {
        RxPatient(document: DocumentPatient(name: "Paciente Sintético", cpf: "529.982.247-25", birthDate: "1980-05-10", sex: "F", phone: "(11) 98888-0000",
            address: "Rua Fictícia, 20", city: "São Paulo", state: "SP"), email: "paciente@example.org")
    }
    /// One free-text item, one antibiotic and one controlled, as they come from the search.
    func compose(_ model: RxModel, types: [String] = ["RET", "NRB"]) throws {
        let patient = Self.patient()
        try model.save(patient); try model.choose(patient)
        var list = try #require(model.composition.prescription)
        list.draft.medications = [.init()]
        list.draft.medications[0].nome = "Soro fisiológico"; list.draft.medications[0].posologia = "Usar conforme orientado."
        for type in types {
            let entry = try #require(model.catalog.entries.first { $0.recipeType == type && $0.quantity != nil })
            let item = CockpitPrescription.Medication(); list.draft.medications.append(item)
            try list.choose(entry, for: item.id)
            let i = list.draft.medications.count - 1
            list.draft.medications[i].posologia = "Tomar 1 unidade ao dia por 7 dias."
            if list.draft.medications[i].quantidade.isEmpty { list.draft.medications[i].quantidade = "1" }
        }
        model.composition.prescription = list
    }
    func stock(_ model: RxModel, _ type: String, _ numbers: [String]) throws {
        let who = model.prescriber
        try model.onVault { try $0.importBatch(NumberBatch(environment: .homologation, type: type, crm: who.crm, uf: who.uf, issuedAt: Date(), list: numbers), prescriber: who) }
    }
    func signed(_ item: RxIssuing, _ model: RxModel, format: SignatureProfile.Format = .cms, identity: LocalPDFSigner.Identity) async throws -> Data {
        var profile = item.profile; profile.format = format
        let page = try #require(PDFDocument(data: item.pdf)?.page(at: 0)).bounds(for: .mediaBox), width = 140 / page.width
        let prepared = try await DocumentStamp.prepare(item.pdf, appearance: .init(page: 1, x: 0.3, y: 0.8, width: width, height: 140 * 0.26 / page.height, name: "Synthetic", icp: false, brand: "Certificado A1 · OpenPEP"),
            dated: true, with: DocumentStamp.preparer(), profile: profile)
        try model.willSign(item, with: DocumentCertificate(identity: identity, source: .keychain, icp: false))
        let data = format == .pades ? try PAdESSigner.sign(prepared, with: identity) : try LocalPDFSigner.sign(prepared, with: identity, signingTime: true)
        try LocalPDFSigner.verifyPDF(data, certificate: identity.certificate)
        return data
    }

    @Test func oneListBecomesSignedDocumentsWithTheirOwnNumbers() async throws {
        let model = try model(), identity = try syntheticIdentity()
        try compose(model)
        model.composition.texts[.certificate] = "Atesto, para fins sintéticos, o comparecimento."
        try stock(model, "RET", ["9911.6-35.000000001"]); try stock(model, "NRB", ["9911.6-35.000000002"])
        try await model.review()
        #expect(model.reviewing.map(\.numberedType) == [nil, "RET", "NRB", nil])
        for draft in model.reviewing {
            let item = try await model.prepare(draft)
            #expect((item.number == nil) == (draft.numberedType == nil))
            if let number = item.number { #expect(PDFDocument(data: item.pdf)?.string?.contains(number) == true) }
            try await model.finish(item, signed: signed(item, model, identity: identity))
        }
        #expect(model.pending.isEmpty && model.vault?.numbers.map(\.state) == [.issued, .issued])
        // Everything is read back from disk by another launch.
        model.conclude()
        let records = try RxStore(root: folder).records
        #expect(records.count == 4 && records.filter { $0.number != nil }.count == 2)
        for record in records { #expect(try model.store.pdf(record).starts(with: Data("%PDF-".utf8))) }
        let files = try model.deliveryFiles(records)
        #expect(Set(files.map(\.lastPathComponent)).count == files.count && files.count >= 4)
    }

    @Test(arguments: SignatureProfile.Format.allCases) func theSignedPDFCarriesTheHealthMarksAndAllowsNoChange(_ format: SignatureProfile.Format) async throws {
        let model = try model(), identity = try syntheticIdentity()
        try compose(model, types: [])
        try await model.review()
        let item = try await model.prepare(model.reviewing[0]), data = try await signed(item, model, format: format, identity: identity)
        let raw = String(decoding: data, as: UTF8.self)
        for mark in ["/2.16.76.1.12.1.1 ", "/2.16.76.1.4.2.2.1 ", "/2.16.76.1.4.2.2.2 ", "/DocMDP", "/P 1", "/Perms", "/M (D:"] { #expect(raw.contains(mark), "\(mark)") }
        #expect(raw.contains(format == .pades ? "/ETSI.CAdES.detached" : "/adbe.pkcs7.detached"))
        // An independent implementation reads the CMS and checks it against the signed ranges.
        let range = try #require(raw.range(of: #"/ByteRange \[ [0-9 ]+\]"#, options: .regularExpression))
        let n = raw[range].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        let hex = data[(n[1] + 1)..<(n[2] - 1)]
        var cms = Data(); var at = hex.startIndex
        while at < hex.endIndex { cms.append(UInt8(String(decoding: hex[at..<(at + 2)], as: UTF8.self), radix: 16)!); at += 2 }
        // The zeros after the CMS fill the reserved space; openssl reads one object and stops.
        try cms.write(to: folder.appending(path: "cms.der")); try (data[..<n[1]] + data[n[2]...]).write(to: folder.appending(path: "content"))
        #expect(try openssl(["cms", "-verify", "-binary", "-inform", "DER", "-in", "cms.der", "-content", "content", "-noverify", "-out", "out"], in: folder) == 0)
        #expect(try openssl(["cms", "-cmsout", "-print", "-inform", "DER", "-in", "cms.der", "-out", "print.txt"], in: folder) == 0)
        let print = try String(contentsOf: folder.appending(path: "print.txt"), encoding: .utf8)
        #expect((print.contains("signingCertificateV2") || print.contains("1.2.840.113549.1.9.16.2.47")) == (format == .pades))
        #expect(print.contains("2.16.76.1.7.1.11.1.3") == (format == .pades))
        if ProcessInfo.processInfo.environment["OPENPEP_RX_SAMPLES"] != nil { try data.write(to: URL(fileURLWithPath: ProcessInfo.processInfo.environment["OPENPEP_RX_SAMPLES"]!).appending(path: "assinado-\(format.rawValue).pdf")) }
    }

    @Test func aFailureAfterSigningIsFinishedLaterWithTheSameNumber() async throws {
        let identity = try syntheticIdentity(), draft: RxDraft
        do {
            let model = try model(); try compose(model, types: ["NRB"]); try stock(model, "NRB", syntheticNumbers(2))
            try await model.review(); draft = model.reviewing[1]
            let item = try await model.prepare(draft), data = try await signed(item, model, identity: identity)
            // The app stopped after keeping the PDF and before marking the number.
            _ = try model.store.archive(item.draft, pdf: data, term: nil, number: item.number, environment: item.environment)
            #expect(model.pending.count == 1)
        }
        let again = try model()
        #expect(again.pending.isEmpty && again.vault?.numbers.map(\.state) == [.issued, .available])
        await #expect(throws: (any Error).self) { _ = try await again.prepare(draft) }
    }

    @Test func aReservedNumberIsResumedOrVoidedAndNeverMoved() async throws {
        let model = try model(); try compose(model, types: ["NRB"]); try stock(model, "NRB", syntheticNumbers(2))
        try await model.review()
        let first = try await model.prepare(model.reviewing[1])
        // The list changed after the number was set apart: the reserved document stays as it was, and the review says so.
        model.leaveReview(); model.composition.prescription!.draft.medications[1].posologia = "Outra posologia."
        try await model.review()
        #expect(model.reviewing[1] == first.draft && model.kept == [first.draft.id])
        model.clear(); model.resume(try #require(model.pending.first))
        #expect(try await model.prepare(model.reviewing[0]).number == first.number)
        try model.giveUp(try #require(model.pending.first))
        #expect(model.pending.isEmpty && model.available("NRB") == 1)
    }

    @Test func aRefusedCertificateLeavesTheNumberOnlyReserved() async throws {
        let model = try model(), identity = try syntheticIdentity(); try compose(model, types: ["NRB"]); try stock(model, "NRB", syntheticNumbers(1))
        try await model.review(); let item = try await model.prepare(model.reviewing[1])
        let other = LocalPDFSigner.Identity(reference: identity.reference, certificate: identity.certificate, name: "OUTRA PESSOA:11144477735")
        #expect(throws: (any Error).self) { try model.willSign(item, with: DocumentCertificate(identity: other, source: .keychain, icp: true)) }
        #expect(model.pending.first?.state == .reserved)
    }

    @Test func productionNeedsACompleteProfileAndAnICPBrasilCertificate() throws {
        let identity = try syntheticIdentity(), doctor = syntheticDoctor()
        let certificate = { (icp: Bool) in DocumentCertificate(identity: identity, source: .keychain, icp: icp) }
        #expect(throws: Never.self) { try RxProduction.check(certificate(true), doctor: doctor, environment: .production) }
        #expect(throws: (any Error).self) { try RxProduction.check(certificate(false), doctor: doctor, environment: .production) }
        #expect(throws: (any Error).self) { try RxProduction.check(certificate(true), doctor: DoctorProfile(fullName: "Médica Sintética"), environment: .production) }
        let model = try model()
        #expect(model.environment == .homologation)
        try DoctorProfileStore.save(DoctorProfile(fullName: "Médica Sintética"), defaults: defaults)
        #expect(throws: (any Error).self) { try model.use(.production) }
        #expect(model.environment == .homologation)
        try DoctorProfileStore.save(doctor, defaults: defaults); try model.use(.production)
        #expect(model.environment == .production && model.vault?.environment == .production)
    }

    @Test func onlyProductionDropsTheTrialMarks() async throws {
        let model = try model(); try compose(model, types: ["NRB"]); try await model.review()
        for draft in model.reviewing {
            for environment in SNCREnvironment.allCases {
                let pdf = try await model.composer.render(draft, number: nil, doctor: model.doctor, environment: environment).pdf
                let text = try #require(PDFDocument(data: pdf)?.string)
                #expect(text.contains("CRM"), "\(draft.title)")
                #expect((text.range(of: "ensaio", options: .caseInsensitive) != nil) == (environment == .homologation), "\(draft.title) \(environment)")
            }
        }
    }

    @Test(arguments: SNCRNumbering.types) func aSyntheticAnswerOfTheSNCRFillsTheVault(_ type: String) async throws {
        let model = try model(), range = ["RCE", "RET"].contains(type), intent = try syntheticIntent(type, range ? 1000 : 10)
        try model.onVault { try $0.prepare(intent, prescriber: model.prescriber.key) }
        // The three shapes seen so far: a range, a list of 14 digits and a text of 16.
        let list = (1...10).map { "9911635" + String(format: "%07d", $0) }, text = (1...10).map { "9911.6-35." + String(format: "%09d", $0) }.joined(separator: ", ")
        var answer: [String: Any] = ["numerosReceita": "[" + text + "]"]
        if range { answer = ["inicio": "9911.6-35.000000001", "fim": "9911.6-35.000001000", "quantidade": 1000] }
        if type == "NRA" { answer = ["numeroReceita": list] }
        let body = try JSONSerialization.data(withJSONObject: answer), token = Data(#"{"token_type":"Bearer","access_token":"sintetico"}"#.utf8)
        let client = SNCRClient(send: { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (request.url!.path.hasSuffix("token") ? token : body, response)
        })
        try await model.requestNumbers(intent, returned: URL(string: "https://rx.openpep.com.br/sncr/retorno?state=\(intent.state)&session_id=sintetico")!, client: client)
        #expect(model.available(type) == (range ? 1000 : 10))
        let file = try Data(contentsOf: folder.appending(path: "numeros/numeros-homologation.cofre"))
        #expect(!String(decoding: file, as: UTF8.self).contains("9911.6-35"))
    }

    @Test func patientsAreSearchedAndNotDuplicated() throws {
        let model = try model(); try model.save(Self.patient())
        #expect(model.store.patients(matching: "sintetico").count == 1 && model.store.patients(matching: "529982").count == 1 && model.store.patients(matching: "outra").isEmpty)
        var other = Self.patient(); other.id = UUID()
        #expect(throws: (any Error).self) { try model.save(other) }
        other.document.cpf = "111.111.111-11"
        #expect(throws: (any Error).self) { try model.save(other) }
    }

    @Test func repeatingMakesNewDocuments() async throws {
        let model = try model(), identity = try syntheticIdentity(); try compose(model, types: ["NRB"]); try stock(model, "NRB", syntheticNumbers(2))
        try await model.review(); let item = try await model.prepare(model.reviewing[1])
        try await model.finish(item, signed: signed(item, model, identity: identity)); model.clear()
        try model.repeatDocument(try #require(model.store.records.first)); try await model.review()
        #expect(model.reviewing.count == 1 && model.reviewing[0].id != item.draft.id && model.record(model.reviewing[0]) == nil)
        #expect(try await model.prepare(model.reviewing[0]).number != item.number)
    }

    /// One prescription signed as three documents comes back as one, and only the chosen items go on.
    @Test func renewingBringsTheChosenItemsOfOneEarlierPrescription() async throws {
        let model = try model(), identity = try syntheticIdentity(); try compose(model)
        try stock(model, "RET", ["9911.6-35.000000001"]); try stock(model, "NRB", ["9911.6-35.000000002"])
        try await model.review(); let old = Set(model.reviewing.map(\.id))
        for draft in model.reviewing { let item = try await model.prepare(draft); try await model.finish(item, signed: signed(item, model, identity: identity)) }
        model.conclude()
        let patient = try #require(model.store.patients.first); try model.choose(patient)
        let renewal = try #require(model.renewals(of: patient.id).first)
        #expect(model.renewals(of: patient.id).count == 1 && renewal.medications.count == 3)
        #expect(throws: (any Error).self) { try model.renew(renewal, keeping: []) }

        let kept = renewal.medications.filter { $0.assistance != nil }
        #expect(try model.renew(renewal, keeping: Set(kept.map(\.id))).isEmpty)
        let list = try #require(model.composition.prescription).draft.medications
        #expect(list.map(\.nome) == kept.map(\.nome) && list.map(\.posologia) == kept.map(\.posologia))
        #expect(Set(list.map(\.id)).isDisjoint(with: renewal.medications.map(\.id)))
        try await model.review()
        #expect(model.reviewing.map(\.numberedType) == ["RET", "NRB"] && old.isDisjoint(with: model.reviewing.map(\.id)))

        // What is being written stays, and a drug already there is not added twice.
        model.composition.prescription!.draft.medications[0].posologia = "Texto alterado."
        #expect(try model.renew(renewal, keeping: Set(renewal.medications.map(\.id))).count == 2)
        #expect(model.composition.prescription!.draft.medications.count == 3 && model.composition.prescription!.draft.medications[0].posologia == "Texto alterado.")

        var other = Self.patient(); other.id = UUID(); other.document.cpf = ""; other.document.name = "Outra Pessoa Sintética"
        try model.save(other); try model.choose(other)
        #expect(model.renewals(of: other.id).isEmpty)
        #expect(throws: (any Error).self) { try model.renew(renewal, keeping: Set(kept.map(\.id))) }
    }

    @Test func whatTheDoctorSignedIsOfferedForTheSameDrug() async throws {
        let model = try model(), identity = try syntheticIdentity(); try compose(model, types: [])
        let item = CockpitPrescription.Medication(nome: "Losartana potássica", concentracao: "50 mg", forma: "comprimido", quantidade: "60", posologia: "Tomar 1 comprimido às 7 h e às 19 h.")
        model.composition.prescription!.draft.medications = [item]
        #expect(!model.suggestions(for: item).contains { if case .own = $0.origin { true } else { false } })
        try await model.review(); let issuing = try await model.prepare(model.reviewing[0])
        try await model.finish(issuing, signed: signed(issuing, model, identity: identity))
        let first = try #require(model.suggestions(for: item).first)
        #expect(first.plan.text == item.posologia && first.plan.quantity == 60)
        guard case .own(uses: 1, _) = first.origin else { Issue.record("deveria vir das receitas assinadas"); return }
        model.hide(first)
        #expect(!model.suggestions(for: item).contains { $0.id == first.id } && model.store.records.count == 1)
    }

    @Test func whatsAppOpensTheChatOfThePhoneInTheRegistry() throws {
        // The registry writes phones without the country code; the link must carry it, whole.
        let phone = try #require(ContactDestination.whatsApp(PatientInputText.brazilianPhone("11900000001")))
        #expect(phone == "+5511900000001")
        let url = try #require(DocumentHandoff.whatsAppURL(to: phone, message: "Olá"))
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "phone" }?.value == "5511900000001")
        #expect(DocumentHandoff.whatsAppURL(to: "11900000001", message: "Olá") == nil)
        #expect(ContactDestination.whatsApp("90000-0001") == nil && ContactDestination.whatsApp("+351 900 000 001") == "+351900000001")
    }

    @Test func whoCanReceiveTheDocuments() throws {
        let email = try #require(DeliveryContact(channel: .email, registered: "paciente@example.org"))
        #expect(DeliveryContact(channel: .email, registered: "a@example.org,b@example.org") == nil && DeliveryContact(channel: .whatsApp, registered: "") == nil)
        var choice = DeliveryChoice(message: "")
        #expect(choice.destination(among: [email]) == "paciente@example.org" && choice.canOpen(among: [email], requiresContact: true))
        choice.channel = .whatsApp
        // No phone in the registry: the record's documents stop here; elsewhere the person picks or types a valid one.
        #expect(!choice.canOpen(among: [email], requiresContact: true) && choice.canOpen(among: [email], requiresContact: false))
        choice.typed = "1234"
        #expect(!choice.canOpen(among: [email], requiresContact: false))
        choice.typed = "(11) 90000-0001"
        #expect(choice.destination(among: [email]) == "+5511900000001" && !choice.canOpen(among: [email], requiresContact: true))
    }

    @Test func aChangedPDFIsNotDelivered() async throws {
        let model = try model(), identity = try syntheticIdentity(); try compose(model, types: []); try await model.review()
        let item = try await model.prepare(model.reviewing[0]); try await model.finish(item, signed: signed(item, model, identity: identity))
        let record = try #require(model.store.records.first)
        try (Data(contentsOf: model.store.pdfURL(record)) + Data(" ".utf8)).write(to: model.store.pdfURL(record))
        #expect(throws: (any Error).self) { _ = try model.deliveryFiles([record]) }
    }

    @Test func savingTheProfileUpdatesTheOpenScreens() throws {
        try DoctorProfileStore.save(DoctorProfile(), defaults: defaults)
        let model = try model(), changed = Mutex(false)
        #expect(!withObservationTracking { model.prescriber.isComplete } onChange: { changed.withLock { $0 = true } })
        try DoctorProfileStore.save(syntheticDoctor(), defaults: defaults); model.doctorSaved()
        #expect(changed.withLock { $0 } && model.prescriber.isComplete)
    }

    @Test func everyPlaceOfTheSidebarCanBeSelected() async throws {
        let host = NSHostingView(rootView: RxRootView(model: try model()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; defer { window.orderOut(nil) }
        for _ in 0..<8 { try await Task.sleep(for: .milliseconds(60)); host.layoutSubtreeIfNeeded() }
        func find(_ view: NSView) -> NSOutlineView? { view as? NSOutlineView ?? view.subviews.lazy.compactMap(find).first }
        let list = try #require(find(host))
        #expect((0..<list.numberOfRows).map { row in list.item(atRow: row).map { list.delegate?.outlineView?(list, shouldSelectItem: $0) ?? true } ?? false } == [true, true, true, true, true])
    }

    @Test func crmTakesNumberAndUFApartAndKeepsOneText() {
        for (text, number, state) in [("CRM 89405 / RS", "89405", "RS"), ("1234/ac", "1234", "AC"), ("CRM-SP 123.456", "123456", "SP"), ("CRM 89405", "89405", ""), ("", "", "")] {
            let parts = DoctorProfileInput.crmParts(text)
            #expect(parts == (number, state), "\(text)")
            #expect(DoctorProfileInput.crmParts(DoctorProfileInput.crm(number: number, state: state)) == parts)
            #expect((DoctorProfileInput.crmIssue(text) == nil) == (text.isEmpty || !state.isEmpty))
        }
        #expect(DoctorProfileInput.crm(number: "89405", state: "RS") == "CRM 89405 / RS")
        #expect(DoctorProfileInput.crmIssue("CRM 89405 / XX") != nil)
        #expect(CockpitPrescription(patient: DocumentPatient(), doctor: DoctorProfile(registration: "CRM-SP 1234")).prescriber.crm == "1234")
    }

    @Test func theCEPNeverErasesWhatWasTypedBeforeIt() throws {
        let found = ["street": "Rua Sintética", "district": "Bairro Exemplo", "city": "Cidade Sintética", "state": "SP"]
        // A registration from before the parts existed: the whole address is one line.
        let old = try JSONDecoder().decode(RxPatient.self, from: Data(#"{"id":"0198F5C2-0000-4000-8000-000000000001","email":"","document":{"name":"Paciente Sintético","cpf":"","birthDate":"","sex":"","phone":"","address":"Rua Fictícia, 20 ap 9","city":"","state":""}}"#.utf8))
        var patient = old
        patient.postal.fill(found, since: patient.postal, keepsTyped: true)
        #expect(patient.document.address == "Rua Fictícia, 20 ap 9, Bairro Exemplo" && patient.document.city == "Cidade Sintética" && patient.document.state == "SP")
        // Another CEP replaces the address of the first, but not what changed while it was answering.
        let before = PostalAddress(postalCode: "00000-000", street: "Rua anterior", number: "7", city: "Outra"); var now = before; now.city = "Digitada"
        now.fill(found, since: before, keepsTyped: false)
        #expect(now.street == "Rua Sintética" && now.number == "7" && now.city == "Digitada")
    }

    @Test func aLookalikeNameIsReleasedOnlyByTheDoctorAndOnlyForThatName() async throws {
        let model = try model(); try compose(model, types: [])
        model.composition.prescription!.draft.medications[0].nome = "Soro fisiológico nasal"
        #expect(UnifiedPrescription.pendingReason(for: model.composition.prescription!.draft.medications[0], catalog: model.catalog) == nil)
        try await model.review()
        #expect(model.reviewing.map(\.numberedType) == [nil])
        // A brand shared with a controlled combination: only the doctor knows which one it is.
        model.composition.prescription!.draft.medications[0].typedName = "Decadron"
        await #expect(throws: (any Error).self) { try await model.review() }
        #expect(UnifiedPrescription.pendingReason(for: model.composition.prescription!.draft.medications[0], catalog: model.catalog) != nil)
        model.composition.prescription!.draft.medications[0].recipeOverride = "SIMPLE"
        try await model.review()
        #expect(model.reviewing.map(\.numberedType) == [nil])
        // The choice does not follow the item to another medication.
        model.composition.prescription!.draft.medications[0].typedName = "Tramadol 50 mg"
        await #expect(throws: (any Error).self) { try await model.review() }
    }

    /// Tab walks every field in reading order with the keyboard navigation of macOS left as it comes.
    @Test func tabWalksThePatientForm() async throws {
        var patient = Self.patient()
        patient.postal = PostalAddress(postalCode: "01001-000", street: "Rua Fictícia", number: "20", complement: "ap 9", neighborhood: "Bairro Exemplo", city: "São Paulo", state: "SP")
        let host = NSHostingView(rootView: RxPatientEditor(model: try model(), patient: patient) { _ in })
        let window = KeyWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.makeKeyAndOrderFront(nil); defer { window.orderOut(nil) }
        for _ in 0..<8 { try await Task.sleep(for: .milliseconds(60)); host.layoutSubtreeIfNeeded() }
        var seen: [String] = []
        for _ in 0..<13 {
            seen.append(((window.firstResponder as? NSTextView)?.delegate as? NSTextField)?.stringValue ?? "?")
            let tab = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
            window.sendEvent(tab); try await Task.sleep(for: .milliseconds(80))
        }
        #expect(seen == ["Paciente Sintético", "529.982.247-25", "10/05/1980", "F", "(11) 98888-0000", "paciente@example.org",
                         "01001-000", "Rua Fictícia", "20", "ap 9", "Bairro Exemplo", "São Paulo", "SP"])
    }

    /// The editor is read once more while it leaves the screen, when the prescription no longer exists.
    @Test func clearingWithThePrescriptionOnScreenKeepsTheAppOpen() async throws {
        for typing in [false, true] {
            let model = try model()
            if model.store.patients.isEmpty { try compose(model) } else { try model.choose(try #require(model.store.patients.first)) }
            let host = NSHostingView(rootView: RxRootView(model: model))
            let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; window.makeKeyAndOrderFront(nil); defer { window.orderOut(nil) }
            func settle() async throws { for _ in 0..<8 { try await Task.sleep(for: .milliseconds(60)); host.layoutSubtreeIfNeeded() } }
            func field(_ view: NSView) -> NSTextField? { (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first }
            try await settle()
            if typing { #expect(window.makeFirstResponder(try #require(field(host)))) }
            model.clear(); try await settle()
            // Nothing left on the screen writes the discarded prescription back.
            #expect(model.composition == RxComposition())
        }
    }

    @Test func removingTheDefaultOfficeChoosesAnother() {
        var profile = DoctorProfile(); let first = DoctorOffice(name: "A"), second = DoctorOffice(name: "B")
        profile.offices = [first, second]; profile.defaultOfficeID = first.id
        profile.removeOffice(first.id)
        #expect(profile.offices == [second] && profile.defaultOfficeID == second.id)
        profile.removeOffice(second.id)
        #expect(profile.offices.isEmpty && profile.defaultOfficeID == nil)
    }

    /// Lays out every screen; with OPENPEP_RX_SAMPLES set to a folder, also writes them as images to look at.
    @Test func everyScreenLaysOut() async throws {
        let model = try model(), identity = try syntheticIdentity(); try compose(model); try stock(model, "NRB", syntheticNumbers(12))
        let settings = RxSettingsView(model: model)
        try await picture(RxRootView(model: model), "emissao"); try await picture(settings, "ajustes")
        try await picture(RxSettingsView(model: model, pane: .issuing), "ajustes-emissao")
        try await model.review()
        let item = try await model.prepare(model.reviewing[2]); try await model.finish(item, signed: signed(item, model, identity: identity))
        try await picture(RxRootView(model: model), "revisao")
        try await picture(RxRootView(model: model, place: .numbers), "numeros")
        try await picture(RxRootView(model: model, place: .documents), "documentos")
        try await picture(RxRootView(model: model, place: .patients), "pacientes")
        try await picture(RxRootView(model: model, place: .signer), "assinador")
        try await picture(RxDeliveryView(model: model, records: model.store.records) {}, "enviar")
        try await picture(RxPatientEditor(model: model, patient: Self.patient()) { _ in }, "paciente")
    }
    private func picture(_ view: some View, _ name: String) async throws {
        let host = NSHostingView(rootView: view.environment(\.locale, Locale(identifier: "pt_BR")).background(Color.white))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: max(size.width, 520), height: max(size.height, 300)), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua); window.contentView = host
        if name != "enviar" && name != "paciente" { window.setContentSize(NSSize(width: 1180, height: 800)) }
        for _ in 0..<12 { try await Task.sleep(for: .milliseconds(60)); host.layoutSubtreeIfNeeded() }
        #expect(host.bounds.width > 100 && host.bounds.height > 100)
        if name == "revisao" { // PDFView draws outside this capture, so its document is checked instead.
            func find(_ view: NSView) -> PDFView? { view as? PDFView ?? view.subviews.lazy.compactMap(find).first }
            let page = try #require(find(host)?.document?.page(at: 0))
            #expect(page.string?.contains("Soro fisiológico") == true)
        }
        if let folder = ProcessInfo.processInfo.environment["OPENPEP_RX_SAMPLES"], let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appending(path: "tela-\(name).png"))
        }
        window.orderOut(nil)
    }
}

private final class KeyWindow: NSWindow { override var isKeyWindow: Bool { true }; override var canBecomeKey: Bool { true } }

func openssl(_ arguments: [String], in folder: URL) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl"); process.arguments = arguments; process.currentDirectoryURL = folder
    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
    try process.run(); process.waitUntilExit()
    return process.terminationStatus
}
/// A self-signed certificate held only in memory; it never enters the keychain.
func syntheticIdentity() throws -> LocalPDFSigner.Identity {
    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    #expect(try openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "key.pem", "-out", "cert.pem", "-days", "1", "-subj", "/CN=OpenPEP Synthetic Certificate"], in: root) == 0)
    #expect(try openssl(["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "synthetic.p12", "-passout", "pass:synthetic-test-only"], in: root) == 0)
    var items: CFArray?
    #expect(SecPKCS12Import(try Data(contentsOf: root.appending(path: "synthetic.p12")) as CFData,
        [kSecImportExportPassphrase: "synthetic-test-only", kSecImportToMemoryOnly: true] as CFDictionary, &items) == errSecSuccess)
    let imported = try #require((items as? [[String: Any]])?.first)
    let identity = try #require(imported[kSecImportItemIdentity as String]) as! SecIdentity
    var certificate: SecCertificate?
    #expect(SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess)
    return .init(reference: identity, certificate: SecCertificateCopyData(try #require(certificate)) as Data, name: "Synthetic")
}
