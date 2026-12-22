// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import OpenPEPAssinador
import CryptoKit
import Foundation
import Observation
import OpenPEPDocumentos

/// What production needs before a document without the trial marks can exist.
public enum RxProduction {
    public static func issues(_ doctor: DoctorProfile) -> [String] {
        let prescriber = CockpitPrescription(patient: DocumentPatient(), doctor: doctor).prescriber
        let office = doctor.offices.first { $0.id == doctor.defaultOfficeID } ?? doctor.offices.first
        var result: [String] = []
        if prescriber.nome.trimmingCharacters(in: .whitespaces).isEmpty { result.append("nome completo") }
        if prescriber.crm.isEmpty || prescriber.uf.isEmpty { result.append("CRM e UF, como 123456/SP") }
        if !PatientCPF.isStructurallyValid(prescriber.cpf) { result.append("CPF válido") }
        if office == nil || office!.street.isEmpty || office!.city.isEmpty || office!.state.isEmpty { result.append("endereço do consultório") }
        return result
    }
    /// Right before the key is used. In production only an ICP-Brasil certificate signs; in either environment, one that
    /// states a CPF must state the doctor's.
    public static func check(_ certificate: DocumentCertificate, doctor: DoctorProfile, environment: SNCREnvironment) throws {
        if environment == .production {
            let missing = issues(doctor)
            guard missing.isEmpty else { throw CockpitError.message("Complete em Ajustes: " + missing.joined(separator: ", ") + ".") }
            guard certificate.icp else { throw CockpitError.message("Em produção, só um certificado cuja cadeia ICP-Brasil foi conferida assina. Nada foi assinado.") }
        }
        let name = certificate.identity.name
        if let match = name.range(of: #":\s*\d{11}\s*$"#, options: .regularExpression),
           PatientInputText.asciiDigits(String(name[match])) != PatientInputText.asciiDigits(doctor.cpf) {
            throw CockpitError.message("O CPF do certificado é diferente do CPF em Dados do médico. Nada foi assinado.")
        }
    }
}

/// A document typeset for signing.
public struct RxIssuing: Identifiable, Sendable {
    public var id: UUID { draft.id }
    public let draft: RxDraft
    public let pdf: Data
    public let term: Data?
    public let number: String?
    public let environment: SNCREnvironment
    public let profile: SignatureProfile
}

@MainActor @Observable public final class RxModel {
    public static let formatKey = "openpep.rx.signature.format"
    /// Whether the address may be looked up by CEP outside this Mac. Off until the doctor turns it on.
    public static let postalCodeKey = "openpep.rx.cep.lookup"
    public let store: RxStore
    public let composer: RxComposer
    public let catalog: CockpitMedicationCatalog
    public let commonPosologies: CommonPosologies
    public let defaults: UserDefaults
    public private(set) var environment: SNCREnvironment
    public private(set) var vault: NumberVault?
    public private(set) var vaultIssue: String?
    /// Grows with every change of the vault, which is not observable itself.
    public private(set) var vaultVersion = 0
    public var composition: RxComposition { didSet { if composition != oldValue { saveComposition() } } }
    public private(set) var reviewing: [RxDraft] = []
    /// Documents shown with an earlier content, because they were already signed or have a number set apart for it.
    public private(set) var kept: Set<UUID> = []
    /// The review came from an interrupted emission, not from the current list.
    private var resumed = false
    public var message: String?
    private let secrets: any VaultSecrets

    public init(root: URL, secrets: any VaultSecrets = KeychainSecrets(), defaults: UserDefaults = .standard) throws {
        store = try RxStore(root: root)
        catalog = try CockpitMedicationCatalog.load()
        commonPosologies = try CommonPosologies.load()
        composer = RxComposer(catalog: catalog, renderer: CockpitPDFRenderer())
        self.secrets = secrets; self.defaults = defaults
        environment = SNCREnvironment(rawValue: defaults.string(forKey: SNCREnvironment.defaultsKey) ?? "") ?? .homologation
        composition = try store.composition()
        openVault()
    }

    /// Grows when the profile is saved, so the screens read it again.
    private var doctorVersion = 0
    public var doctor: DoctorProfile { _ = doctorVersion; return DoctorProfileStore.load(defaults: defaults) }
    public func doctorSaved() { doctorVersion += 1 }
    public var prescriber: CockpitPrescription.Prescriber { CockpitPrescription(patient: DocumentPatient(), doctor: doctor).prescriber }
    public var patient: RxPatient? { store.patient(composition.patientID) }
    var numbersFolder: URL { store.root.appending(path: "numeros") }

    // MARK: Environment and vault

    public func openVault() {
        vault = nil
        do { vault = try NumberVault(directory: numbersFolder, environment: environment, secrets: secrets); vaultIssue = nil; try reconcile() }
        catch { vaultIssue = error.localizedDescription }
        vaultVersion += 1
    }
    /// A document archived right before an interruption still had its number waiting for the last mark.
    private func reconcile() throws {
        guard let vault else { return }
        for number in vault.pending where number.state == .signing {
            if let record = store.records.first(where: { $0.id == number.documentID && $0.number == number.id }) { try vault.issued(record.id, pdfHash: record.pdfSHA256) }
        }
    }
    public func use(_ next: SNCREnvironment) throws {
        guard next != environment else { return }
        if next == .production {
            let missing = RxProduction.issues(doctor)
            guard missing.isEmpty else { throw CockpitError.message("Para ativar a produção, complete em Dados do médico: " + missing.joined(separator: ", ") + ".") }
        }
        defaults.set(next.rawValue, forKey: SNCREnvironment.defaultsKey)
        environment = next; reviewing = []
        openVault()
    }
    public func onVault<T>(_ work: (NumberVault) throws -> T) throws -> T {
        guard let vault else { throw CockpitError.message(vaultIssue ?? "O cofre de números não está disponível.") }
        defer { vaultVersion += 1 }
        return try work(vault)
    }
    public func available(_ type: String) -> Int { _ = vaultVersion; return vault?.available(type, prescriber: prescriber.key) ?? 0 }
    public var pending: [NumberVault.Number] { _ = vaultVersion; return vault?.pending ?? [] }

    public func restore(_ data: Data, recoveryKey: String, nothingIssuedSince: Bool) throws {
        // The open vault holds the lock; if restoring fails it is opened again as it was.
        vault = nil
        do { _ = try NumberVault.restore(data, recoveryKey: recoveryKey, nothingIssuedSince: nothingIssuedSince, directory: numbersFolder, environment: environment, secrets: secrets) }
        catch { openVault(); throw error }
        openVault()
    }
    public func requestNumbers(_ intent: SNCRClient.Intent, returned url: URL, client: SNCRClient = SNCRClient()) async throws {
        guard let vault else { throw CockpitError.message(vaultIssue ?? "O cofre de números não está disponível.") }
        defer { vaultVersion += 1 }
        try await client.execute(intent, returnedURL: url, store: vault)
    }

    // MARK: Composition

    private func saveComposition() { do { try store.save(composition) } catch { message = "O rascunho não foi salvo. " + error.localizedDescription } }

    /// The list is kept when the patient changes; whose document it is changes everywhere.
    public func choose(_ patient: RxPatient) throws {
        var next = composition
        next.patientID = patient.id
        let fresh = try UnifiedPrescription(patient: patient.document, text: "").draft
        if next.prescription == nil { next.prescription = try UnifiedPrescription(patient: patient.document, text: "") }
        next.prescription?.draft.paciente = fresh.paciente
        next.prescription?.draft.responsavel = fresh.responsavel; next.prescription?.draft.includesGuardian = false
        composition = next; reviewing = []
    }
    public func save(_ patient: RxPatient) throws {
        try store.save(patient)
        if composition.patientID == patient.id { try choose(patient) }
    }
    public func clear() { composition = RxComposition(); reviewing = [] }

    /// Splits and typesets everything. What was already signed or has a number waiting keeps its first version.
    public func review(date: Date = Date()) async throws {
        guard var patient else { throw CockpitError.message("Escolha o paciente antes de revisar.") }
        var composition = composition
        let current = CockpitPrescription(patient: patient.document, doctor: doctor)
        composition.prescription?.draft.prescriber = current.prescriber
        if composition.prescription?.draft.emitente.endereco.isEmpty == true { composition.prescription?.draft.emitente = current.emitente }
        // Corrections made in the prescription's own fields also go to its simple documents.
        if let person = composition.prescription?.draft.paciente, !(composition.prescription?.text.isEmpty ?? true) {
            patient.document.name = person.nome; patient.document.cpf = person.documento; patient.document.sex = person.sexo; patient.document.phone = person.telefone
            patient.document.birthDate = person.nascimento; patient.document.address = person.endereco
            patient.document.city = person.cidade; patient.document.state = person.uf
        }
        let drafts = try await composer.drafts(composition, patient: patient, doctor: doctor, environment: environment, date: date)
        kept = []; resumed = false
        reviewing = drafts.map { draft in
            guard let earlier = store.records.first(where: { $0.id == draft.id })?.draft ?? pending.first(where: { $0.documentID == draft.id })?.draft else { return draft }
            if !earlier.says(theSameAs: draft) { kept.insert(draft.id) }
            return earlier
        }
    }
    public func leaveReview() { reviewing = []; kept = [] }
    /// Goes on with a document whose number is already set apart, even when the list that wrote it is gone.
    public func resume(_ number: NumberVault.Number) {
        guard let draft = number.draft else { return }
        reviewing = [draft]; kept = []; resumed = true
    }
    /// Everything under review was signed.
    public func conclude() { if resumed { leaveReview() } else { clear() } }
    public func record(_ draft: RxDraft) -> RxRecord? { store.records.first { $0.id == draft.id } }
    /// The documents under review, as the shared screen shows them.
    public var reviewDocuments: [ReviewDocument] {
        reviewing.map { draft in
            let record = record(draft)
            var item = ReviewDocument(id: draft.id.uuidString, title: draft.title, summary: draft.summary,
                state: record.map { .signed(number: $0.number) } ?? .open, isNumbered: draft.numberedType != nil)
            item.version = environment.rawValue
            let waiting = pending.contains { $0.documentID == draft.id }
            if let type = draft.numberedType, record == nil {
                let count = available(type)
                item.note = waiting ? "Número já reservado" : count == 0 ? "Sem números deste tipo: veja Meus números" : count == 1 ? "1 número disponível" : "\(count) números disponíveis"
                item.noteIsProblem = count == 0 && !waiting
            }
            // What has a number set apart is finished as it is.
            item.canEdit = record == nil && !waiting && !resumed
            if kept.contains(draft.id) {
                item.warning = "A lista mudou depois que este documento foi assinado ou recebeu número. Vale o que está aqui; para outro conteúdo, inutilize o número em Meus números ou inclua um novo medicamento."
            }
            return item
        }
    }
    func reviewPage(_ draft: RxDraft) async throws -> ReviewPage {
        if let record = record(draft) { return ReviewPage(pdf: try store.pdf(record), term: try store.term(record)) }
        let result = try await composer.render(draft, number: nil, doctor: doctor, environment: environment)
        return ReviewPage(pdf: result.pdf, term: result.term)
    }

    /// Starts another composition from something already signed: same content, new documents, new numbers.
    public func repeatDocument(_ record: RxRecord) throws {
        guard let patient = store.patient(record.draft.patientID) else { throw CockpitError.message("O paciente deste documento não está mais no cadastro.") }
        var next = composition.patientID == patient.id ? composition : RxComposition()
        next.patientID = patient.id
        var list = try next.prescription ?? UnifiedPrescription(patient: patient.document, text: "")
        switch record.draft.content {
        case let .prescription(old):
            try list.renew(old.medications, catalog: catalog)
        case let .text(section, title, body):
            guard (next.texts[section] ?? "").isEmpty else { throw CockpitError.message("Já há um rascunho deste tipo. Conclua ou limpe a emissão atual antes de repetir.") }
            next.texts[section] = body
            if section == .custom { next.customTitle = title }
        }
        next.prescription = list
        composition = next; reviewing = []
    }

    /// Earlier prescriptions of the patient, by day, from the documents signed in this environment.
    public func renewals(of patientID: UUID) -> [PrescriptionRenewal] {
        PrescriptionRenewal.days(store.records(of: patientID).compactMap { record in
            guard record.environment == environment, case let .prescription(draft) = record.draft.content else { return nil }
            return (record.signedAt, draft.medications)
        })
    }
    /// Adds the chosen items of an earlier prescription to the current list of the same patient; returns those it already had.
    @discardableResult public func renew(_ renewal: PrescriptionRenewal, keeping chosen: Set<UUID>) throws -> [CockpitPrescription.Medication] {
        guard let patient else { throw CockpitError.message("Escolha o paciente antes de renovar a receita.") }
        guard renewals(of: patient.id).contains(renewal) else { throw CockpitError.message("Esta receita é de outro paciente.") }
        let items = renewal.medications.filter { chosen.contains($0.id) }
        guard !items.isEmpty else { throw CockpitError.message("Escolha ao menos um medicamento para renovar.") }
        var next = composition
        var list = try next.prescription ?? UnifiedPrescription(patient: patient.document, text: "")
        let repeated = try list.renew(items, catalog: catalog)
        next.prescription = list; composition = next; reviewing = []
        return repeated
    }

    static let hiddenPosologiesKey = "openpep.rx.posologies.hidden"
    /// Rebuilt from the archive when it grows; nothing about earlier patients is kept apart from it.
    private var hiddenChanges = 0
    @ObservationIgnored private var own: (records: Int, environment: SNCREnvironment, hidden: Int, value: OwnPosologies)?
    private var ownPosologies: OwnPosologies {
        let hidden = Set(defaults.stringArray(forKey: Self.hiddenPosologiesKey) ?? []), records = store.records
        if let own, own.records == records.count, own.environment == environment, own.hidden == hidden.count { return own.value }
        let value = OwnPosologies(records.compactMap { record in
            guard record.environment == environment, case let .prescription(draft) = record.draft.content else { return nil }
            return .init(date: record.signedAt, patientName: record.draft.patient.name, medications: draft.medications)
        }, hidden: hidden)
        own = (records.count, environment, hidden.count, value)
        return value
    }
    /// Dosages offered for an item: what the doctor already signed for the same drug, then the usual ones.
    public func suggestions(for medication: CockpitPrescription.Medication) -> [PosologySuggestion] {
        _ = hiddenChanges
        return PosologySuggestion.all(for: medication, own: ownPosologies, common: commonPosologies)
    }
    /// Stops offering one of the doctor's own texts. The signed documents stay as they are.
    public func hide(_ suggestion: PosologySuggestion) {
        guard case .own = suggestion.origin else { return }
        let hidden = defaults.stringArray(forKey: Self.hiddenPosologiesKey) ?? []
        if !hidden.contains(suggestion.id) { defaults.set(hidden + [suggestion.id], forKey: Self.hiddenPosologiesKey) }
        own = nil; hiddenChanges += 1
    }

    // MARK: Issuing

    public func profile(_ draft: RxDraft) -> SignatureProfile {
        let who = prescriber
        let kind: SignatureProfile.Kind? = switch draft.section {
        case .prescription: .prescription
        case .certificate: .certificate
        case .exams: .exams
        default: nil
        }
        return SignatureProfile(kind: kind, crm: who.crm, uf: who.uf, specialty: doctor.specialty,
            format: SignatureProfile.Format(rawValue: defaults.string(forKey: Self.formatKey) ?? "") ?? .cms)
    }
    /// The number is set apart here, so the bytes shown for signing already carry it.
    public func prepare(_ draft: RxDraft) async throws -> RxIssuing {
        guard record(draft) == nil else { throw CockpitError.message("Este documento já foi assinado e guardado.") }
        let number = draft.numberedType == nil ? nil : try onVault { try $0.reserve(draft, prescriber: prescriber.key) }
        let result = try await composer.render(draft, number: number, doctor: doctor, environment: environment)
        return RxIssuing(draft: draft, pdf: result.pdf, term: result.term, number: number, environment: environment, profile: profile(draft))
    }
    public func willSign(_ item: RxIssuing, with certificate: DocumentCertificate) throws {
        guard item.environment == environment else { throw CockpitError.message("O ambiente mudou. Revise o documento de novo.") }
        try RxProduction.check(certificate, doctor: doctor, environment: item.environment)
        if item.number != nil { try onVault { try $0.startSigning(item.draft) } }
    }
    /// Keeps the signed PDF, then marks the number. Trying again after a failure goes on from where it stopped.
    public func finish(_ item: RxIssuing, signed: Data) throws {
        let record = try self.record(item.draft) ?? store.archive(item.draft, pdf: signed, term: item.term, number: item.number, environment: item.environment, format: item.profile.format)
        guard record.pdfSHA256 == SNCRNumbering.hash(signed) else { throw CockpitError.message("Este documento já foi guardado com outra assinatura.") }
        if item.number != nil { try onVault { try $0.issued(item.draft.id, pdfHash: record.pdfSHA256) } }
    }
    public func giveUp(_ number: NumberVault.Number) throws {
        guard let id = number.documentID else { return }
        try onVault { try $0.void(id, reason: "Emissão abandonada pelo médico.") }
        // The abandoned document keeps its number's mark, so what is still in the list becomes another document.
        if composition.prescription?.draft.medications.contains(where: { $0.id == id }) == true {
            composition.prescription!.draft.medications = composition.prescription!.draft.medications.map { item in
                var item = item; if item.id == id { item.id = UUID() }; return item
            }
        }
        reviewing.removeAll { $0.id == id }
    }

    // MARK: Delivery

    /// Copies with readable names, checked against what was signed.
    public func deliveryFiles(_ records: [RxRecord]) throws -> [URL] {
        try ReviewDelivery.copies(records.flatMap { record in
            [(name: record.draft.title, data: try store.pdf(record))]
                + (try store.term(record).map { [(name: "Termo - " + record.draft.title, data: $0)] } ?? [])
        }, prefix: "envio-")
    }
    public static func removeDeliveryCopies() {
        let folder = FileManager.default.temporaryDirectory
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where url.lastPathComponent.hasPrefix("envio-") {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
