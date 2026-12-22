// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public struct CockpitPrescription: Codable, Equatable, Sendable {
    public struct Person: Codable, Equatable, Sendable {
        public var nome = "", documento = "", endereco = "", cidade = "", uf = "", nascimento = "", sexo = "", cid = "", telefone = ""

        public init(
            nome: String = "", documento: String = "", endereco: String = "", cidade: String = "", uf: String = "", nascimento: String = "", sexo: String = "", cid: String = "", telefone: String = ""
        ) { self.nome = nome; self.documento = documento; self.endereco = endereco; self.cidade = cidade; self.uf = uf; self.nascimento = nascimento; self.sexo = sexo; self.cid = cid; self.telefone = telefone }
    }
    public struct Emitter: Codable, Equatable, Sendable {
        public var endereco = "", cidade = "", uf = "", telefone = "", especialidade = "", cadastro = ""

        public init(endereco: String = "", cidade: String = "", uf: String = "", telefone: String = "", especialidade: String = "", cadastro: String = "") { self.endereco = endereco; self.cidade = cidade; self.uf = uf; self.telefone = telefone; self.especialidade = especialidade; self.cadastro = cadastro }
    }
    public struct Medication: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var catalog: MedicationCatalogMetadata? = nil
        public var assistance: CockpitMedicationCatalog.Entry? = nil
        public var recipeOverride: String? = nil
        /// Brand chosen in the search; `nome` keeps the active ingredient.
        public var brand: String? = nil
        public var nome = "", concentracao = "", forma = "", quantidade = "", unidade = "", posologia = "", tempo = "", orientacoes = ""

        public init(
            id: UUID = UUID(),
            catalog: MedicationCatalogMetadata? = nil,
            assistance: CockpitMedicationCatalog.Entry? = nil,
            recipeOverride: String? = nil,
            brand: String? = nil,
            nome: String = "", concentracao: String = "", forma: String = "", quantidade: String = "", unidade: String = "", posologia: String = "", tempo: String = "", orientacoes: String = ""
        ) {
            self.id = id
            self.catalog = catalog
            self.assistance = assistance
            self.recipeOverride = recipeOverride
            self.brand = brand
            self.nome = nome; self.concentracao = concentracao; self.forma = forma; self.quantidade = quantidade; self.unidade = unidade; self.posologia = posologia; self.tempo = tempo; self.orientacoes = orientacoes
        }
        /// "Rivotril (clonazepam)", or the ingredient alone. The brand stands by itself when the composition would not fit the form.
        public var printedName: String {
            guard let brand, !brand.isEmpty else { return nome }
            let full = brand + " (" + nome.prefix(1).lowercased() + nome.dropFirst() + ")"
            return full.count <= 120 ? full : brand
        }
        /// "0,5 mg (1,34 mg/mL)" for a pen: different pens share the same concentration, so the dose has to be written too.
        public var printedStrength: String {
            guard let assistance, !assistance.dose.isEmpty, !assistance.device.isEmpty, concentracao == assistance.concentration else { return concentracao }
            return assistance.dose + " (" + concentracao + ")"
        }
        public mutating func apply(_ plan: CockpitMedicationCatalog.Plan) {
            posologia = plan.text
            if let quantity = plan.quantity { quantidade = String(quantity) }
            if let value = plan.tempo { tempo = value }
        }
        public mutating func appendInstruction(_ note: String, recipeType: String) throws {
            let current = recipeType == "NRT" ? orientacoes : posologia
            guard !current.contains(note) else { return }
            let next = [current.trimmingCharacters(in: .whitespacesAndNewlines), note].filter { !$0.isEmpty }.joined(separator: " ")
            guard next.count <= (recipeType == "NRT" ? 300 : 600) else { throw CockpitError.message("A orientação excede o espaço do modelo. Resuma o texto antes de incluir.") }
            if recipeType == "NRT" { orientacoes = next } else { posologia = next }
        }
    }
    public struct Prescriber: Codable, Equatable, Sendable {
        public var nome = "", crm = "", uf = "", cpf = ""
        public var key: String { SNCRNumbering.hash(Data([cpf, crm, uf].joined(separator: "|").utf8)) }
        public var isComplete: Bool {
            !nome.trimmingCharacters(in: .whitespaces).isEmpty && !crm.isEmpty && crm.allSatisfy(\.isNumber)
                && CockpitPrescription.states.contains(uf) && cpf.filter(\.isNumber).count == 11
        }

        public init(nome: String = "", crm: String = "", uf: String = "", cpf: String = "") { self.nome = nome; self.crm = crm; self.uf = uf; self.cpf = cpf }
    }
    public static let states = "AC AL AP AM BA CE DF ES GO MA MT MS MG PA PB PR PE PI RJ RN RS RO RR SC SP SE TO".components(separatedBy: " ")
    public static let names = ["SIMPLE":"Receita simples", "NRA":"Notificação A", "NRB":"Notificação B", "NRB2":"Notificação B2", "RCE":"Controle especial",
        "RET":"Sujeita a retenção", "NRR":"Retinoides sistêmicos", "NRT":"Talidomida"]
    public var id = UUID()
    public var tipo = "RCE"
    public var paciente = Person()
    public var emitente = Emitter()
    public var responsavel = Person()
    public var prescriber = Prescriber()
    public var medications = [Medication()]
    public var includesGuardian = false
    public var date = Date()
    public var multiItem: Bool { ["RCE", "RET"].contains(tipo) }
    public var needsBirth: Bool { ["RET", "NRR", "NRT"].contains(tipo) }
    public var hash: String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return SNCRNumbering.hash((try? encoder.encode(self)) ?? Data())
    }
    public mutating func choose(_ entry: CockpitMedicationCatalog.Entry, for medicationID: UUID) throws {
        guard let index = medications.firstIndex(where: { $0.id == medicationID }) else { throw CockpitError.invalidRegistry }
        if medications[index].assistance?.id == entry.id, entry.matches(medications[index]) { return }
        guard medications.count == 1 || entry.recipeType == tipo else {
            throw CockpitError.message("Esta apresentação usa \(Self.names[entry.recipeType] ?? entry.recipeType). Emita em outra receita para preservar os outros medicamentos.")
        }
        if medications.count == 1 { tipo = entry.recipeType }
        let id = medications[index].id
        if medications[index].assistance?.id != entry.id {
            medications[index] = Medication(id: id)
        }
        medications[index].nome = entry.name; medications[index].concentracao = entry.concentration
        medications[index].forma = entry.form; medications[index].unidade = entry.unit
        medications[index].quantidade = entry.quantity.map(String.init) ?? ""
        medications[index].assistance = entry; medications[index].catalog = nil
    }
    public func input(number: String? = nil) throws -> [String: Any] {
        let encoder = JSONEncoder()
        func object<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: encoder.encode(value)) }
        guard prescriber.isComplete, (1...(multiItem ? 3 : 1)).contains(medications.count) else {
            throw CockpitError.message("Confira nome, CPF, CRM/UF do médico e a quantidade de medicamentos para este modelo.")
        }
        for medication in medications {
            if let assistance = medication.assistance {
                guard assistance.matches(medication), (medication.recipeOverride ?? assistance.recipeType) == tipo else {
                    throw CockpitError.message("Confira o tipo de receita e a apresentação de \(medication.nome).")
                }
            }
            guard !medication.posologia.contains("__"), !medication.tempo.contains("__") else {
                throw CockpitError.message("Complete os espaços da posologia de \(medication.nome) antes de revisar.")
            }
        }
        var body: [String: Any] = ["tipo": tipo, "paciente": try object(paciente), "emitente": try object(emitente)]
        let printed = medications.map { item in var copy = item; copy.nome = item.printedName; copy.concentracao = item.printedStrength; return copy }
        if multiItem { body["medicamentos"] = try object(printed) } else { body["medicamento"] = try object(printed[0]) }
        if includesGuardian { body["responsavel"] = try object(responsavel) }
        return ["id": id.uuidString.lowercased(), "body": body, "prescriber": try object(prescriber),
                "date": date.timeIntervalSince1970 * 1000, "number": number as Any? ?? NSNull()]
    }
    public init(patient: DocumentPatient, doctor: DoctorProfile = DoctorProfileStore.load()) {
        paciente.nome = patient.name; paciente.nascimento = patient.birthDate; paciente.documento = patient.cpf
        paciente.sexo = patient.sex; paciente.telefone = patient.phone; paciente.endereco = patient.address
        paciente.cidade = patient.city; paciente.uf = patient.state
        prescriber.nome = doctor.fullName; prescriber.cpf = doctor.cpf
        let registration = DoctorProfileInput.crmParts(doctor.registration)
        if !registration.number.isEmpty, Self.states.contains(registration.state) {
            prescriber.crm = registration.number; prescriber.uf = registration.state
        }
        emitente.especialidade = doctor.specialty
        if let office = doctor.offices.first(where: { $0.id == doctor.defaultOfficeID }) ?? doctor.offices.first {
            emitente.endereco = office.postal.line
            emitente.cidade = office.city; emitente.uf = office.state; emitente.telefone = office.phone
        }
    }
}
