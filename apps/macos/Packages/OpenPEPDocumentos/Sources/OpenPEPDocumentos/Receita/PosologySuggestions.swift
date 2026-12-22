// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// A drug in one form and strength, whatever the salt spelling, brand or laboratory.
public struct PosologyKey: Hashable, Sendable {
    let substance: String, form: String, strength: String

    public init?(_ medication: CockpitPrescription.Medication) {
        // Once the name is edited by hand, the presentation chosen in the search no longer says what the item is.
        if let entry = medication.assistance, !entry.matches(medication) { return nil }
        let edited = medication.catalog.map { ![$0.substance, $0.product].map(MedicationSearchIndex.key).contains(MedicationSearchIndex.key(medication.nome)) } ?? true
        let name = medication.assistance?.name ?? (edited ? medication.nome : medication.catalog?.substance ?? medication.nome)
        substance = MedicationSearchIndex.key(name)
        guard !substance.isEmpty else { return nil }
        let printed = medication.printedStrength
        // A presentation that could not be split was written whole in the form field.
        if printed.isEmpty, let presentation = medication.catalog?.presentation, !medication.forma.isEmpty {
            form = MedicationForm.family(presentation); strength = MedicationStrength(presentation: presentation)?.key ?? ""
        } else {
            form = MedicationForm.written(medication.forma)
            // Two pens may share the concentration; the dose in front of it tells them apart.
            strength = medication.assistance?.device.isEmpty == false ? printed : MedicationStrength(presentation: printed)?.key ?? printed.lowercased()
        }
    }
}

/// Usual dosages from the package leaflets, for drugs outside the special-prescription catalog.
/// They only fill the text: the receituário is never read from here.
public struct CommonPosologies: Sendable {
    public struct Item: Codable, Sendable {
        /// Active ingredient as the CMED table writes it, in every spelling found there.
        public let substances: [String]
        public let form: String
        /// Empty when the dosage does not depend on the strength.
        public let strengths: [String]
        public let plans: [Plan]
        /// Units of the leaflet's daily limit, when it states one.
        public let maxPerDay: Double?
        public let source: String
    }
    public struct Plan: Codable, Sendable {
        public let label: String, text: String
        public let quantity: Int?, days: Int?
        /// Units a day, for the check against the leaflet's limit and the quantity.
        public let perDay: Double?
        var plan: CockpitMedicationCatalog.Plan { .init(label: label, text: text, quantity: quantity, days: days) }
    }
    private struct File: Decodable { let version: Int, items: [Item] }
    public let items: [Item]
    private let index: [String: [(strengths: Set<String>, item: Item)]]

    public init(items: [Item]) {
        self.items = items
        var index: [String: [(Set<String>, Item)]] = [:]
        for item in items {
            let strengths = Set(item.strengths.compactMap { MedicationStrength(presentation: $0)?.key })
            for key in Set(item.substances.map(MedicationSearchIndex.key)) { index[key + "|" + item.form, default: []].append((strengths, item)) }
        }
        self.index = index
    }
    public static func load() throws -> Self {
        guard let url = DocumentResources.bundle.url(forResource: "posologias-comuns", withExtension: "json", subdirectory: "CockpitPDF") else { throw CockpitError.message("Posologias comuns indisponíveis nesta instalação.") }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        guard file.version == 1 else { throw CockpitError.message("Não foi possível conferir as posologias comuns.") }
        return Self(items: file.items)
    }
    public func items(for medication: CockpitPrescription.Medication) -> [Item] {
        guard let key = PosologyKey(medication) else { return [] }
        return (index[key.substance + "|" + key.form] ?? []).filter { $0.item.strengths.isEmpty || $0.strengths.contains(key.strength) }.map(\.item)
    }
}

/// What the doctor already prescribed for the same drug, read from finished prescriptions. Nothing else is stored.
public struct OwnPosologies: Sendable {
    public struct Source: Sendable {
        public let date: Date, patientName: String, medications: [CockpitPrescription.Medication]
        public init(date: Date, patientName: String, medications: [CockpitPrescription.Medication]) { self.date = date; self.patientName = patientName; self.medications = medications }
    }
    struct Use: Sendable { var plan: CockpitMedicationCatalog.Plan; var count: Int; var last: Date; let id: String }
    private let uses: [PosologyKey: [Use]]

    /// `hidden` has the identifiers of the texts the doctor does not want to see again.
    public init(_ sources: [Source], hidden: Set<String> = []) {
        var found: [PosologyKey: [String: Use]] = [:]
        for source in sources.sorted(by: { $0.date < $1.date }) {
            let names = Set(MedicationName.tokens(source.patientName).filter { $0.count > 2 })
            for item in source.medications {
                // The catalog's instructions have their own button; with them, each combination would be another dosage.
                let text = item.bareDosage
                guard !text.isEmpty, !text.contains("__"), let key = PosologyKey(item),
                      // A text that names the patient belongs to that patient alone.
                      names.isDisjoint(with: MedicationName.tokens(text)) else { continue }
                let id = Self.identifier(key, text)
                guard !hidden.contains(id) else { continue }
                var use = found[key]?[id] ?? Use(plan: .init(label: "", text: text), count: 0, last: source.date, id: id)
                // The most recent quantity goes with the text.
                use.plan = .init(label: "", text: text, quantity: Int(item.quantidade), tempo: item.tempo.isEmpty ? nil : item.tempo)
                use.count += 1; use.last = source.date
                found[key, default: [:]][id] = use
            }
        }
        uses = found.mapValues { $0.values.sorted { ($0.count, $0.last, $1.id) > ($1.count, $1.last, $0.id) } }
    }
    func uses(for medication: CockpitPrescription.Medication) -> [Use] { PosologyKey(medication).flatMap { uses[$0] } ?? [] }
    static func identifier(_ key: PosologyKey, _ text: String) -> String {
        let normal = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR")).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return SNCRNumbering.hash(Data([key.substance, key.form, key.strength, normal].joined(separator: "|").utf8))
    }
}

/// One dosage offered for an item, with where it comes from.
public struct PosologySuggestion: Identifiable, Equatable, Sendable {
    public enum Origin: Equatable, Sendable { case own(uses: Int, last: Date), catalog, leaflet(source: String) }
    public let id: String
    public let plan: CockpitMedicationCatalog.Plan
    public let origin: Origin

    /// The doctor's own first, then the curated catalog, then the leaflets; the same text appears once.
    public static func all(for medication: CockpitPrescription.Medication, own: OwnPosologies?, common: CommonPosologies?, hidden: Set<String> = [], ownLimit: Int = 3) -> [Self] {
        var seen: Set<String> = [], result: [Self] = []
        guard let key = PosologyKey(medication) else { return [] }
        func add(_ plan: CockpitMedicationCatalog.Plan, _ origin: Origin) {
            let id = OwnPosologies.identifier(key, plan.text)
            if seen.insert(id).inserted { result.append(Self(id: id, plan: plan, origin: origin)) }
        }
        for use in own?.uses(for: medication).filter({ !hidden.contains($0.id) }).prefix(ownLimit) ?? [] { add(use.plan, .own(uses: use.count, last: use.last)) }
        if let entry = medication.assistance { entry.plans.forEach { add($0, .catalog) } }
        if medication.assistance?.plans.isEmpty ?? true {
            for item in common?.items(for: medication) ?? [] { item.plans.forEach { add($0.plan, .leaflet(source: item.source)) } }
        }
        return result
    }
}
