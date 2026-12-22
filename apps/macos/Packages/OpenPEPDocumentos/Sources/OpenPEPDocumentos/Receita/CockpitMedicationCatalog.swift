// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Offline snapshot of the Cockpit RX catalog. Suggestions always require professional review.
public struct CockpitMedicationCatalog: Decodable, Sendable {
    public let version: Int
    public let entries: [Entry]
    public let controlled: ControlledSubstances

    public init(version: Int, entries: [Entry]) {
        self.version = version; self.entries = entries; controlled = ControlledSubstances(entries: entries)
    }
    private enum CodingKeys: String, CodingKey { case version, entries }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(version: try values.decode(Int.self, forKey: .version), entries: try values.decode([Entry].self, forKey: .entries))
    }
    public struct Plan: Codable, Equatable, Identifiable, Sendable {
        public var label: String
        public var text: String
        public var quantity: Int?
        public var days: Int?
        public var tempo: String?
        public var id: String { label + text }

        public init(label: String, text: String, quantity: Int? = nil, days: Int? = nil, tempo: String? = nil) {
            self.label = label
            self.text = text
            self.quantity = quantity
            self.days = days
            self.tempo = tempo
        }
    }
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let substanceID: String
        public let name: String
        public let keys: [String]
        public let concentration: String
        public let form: String
        public let unit: String
        public let quantity: Int?
        public let recipeType: String
        public let category: String
        public let sales: Int
        public let brands: [String]
        public let dose: String
        public let device: String
        public let plans: [Plan]
        public let notes: [String]
        public let calculator: Calculator?
        public let sources: [String]
        public let publication: String
        public let origin: String
        public var presentation: String {
            [concentration, form, dose, device, brands.first ?? "", quantity.map { "\($0) \(unit)" } ?? unit]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        }

        public init(
            id: String,
            substanceID: String,
            name: String,
            keys: [String],
            concentration: String,
            form: String,
            unit: String,
            quantity: Int?,
            recipeType: String,
            category: String,
            sales: Int,
            brands: [String],
            dose: String,
            device: String,
            plans: [Plan],
            notes: [String],
            calculator: Calculator?,
            sources: [String],
            publication: String,
            origin: String
        ) {
            self.id = id
            self.substanceID = substanceID
            self.name = name
            self.keys = keys
            self.concentration = concentration
            self.form = form
            self.unit = unit
            self.quantity = quantity
            self.recipeType = recipeType
            self.category = category
            self.sales = sales
            self.brands = brands
            self.dose = dose
            self.device = device
            self.plans = plans
            self.notes = notes
            self.calculator = calculator
            self.sources = sources
            self.publication = publication
            self.origin = origin
        }
        public func matches(_ medication: CockpitPrescription.Medication) -> Bool {
            medication.nome == name && medication.concentracao == concentration && medication.forma == form && medication.unidade == unit
        }
    }
    public struct Calculator: Codable, Equatable, Sendable {
        public let mgKgDia: Double
        public let mgKgDiaMax: Double?
        public let dosesDia: Int
        public let mgPorMl: Double?
        public let mgPorUnidade: Double?
        public let maxMgDia: Double?
        public let doseAcumuladaMgKg: [Double]?
        public let dias: Int
        public let texto: String
        public let componente: String?
        public var steps: [Double] {
            guard let max = mgKgDiaMax else { return [mgKgDia] }
            return Array(Set([mgKgDia, (mgKgDia + max) / 2, max])).sorted()
        }

        public init(
            mgKgDia: Double,
            mgKgDiaMax: Double?,
            dosesDia: Int,
            mgPorMl: Double?,
            mgPorUnidade: Double?,
            maxMgDia: Double?,
            doseAcumuladaMgKg: [Double]?,
            dias: Int,
            texto: String,
            componente: String?
        ) {
            self.mgKgDia = mgKgDia
            self.mgKgDiaMax = mgKgDiaMax
            self.dosesDia = dosesDia
            self.mgPorMl = mgPorMl
            self.mgPorUnidade = mgPorUnidade
            self.maxMgDia = maxMgDia
            self.doseAcumuladaMgKg = doseAcumuladaMgKg
            self.dias = dias
            self.texto = texto
            self.componente = componente
        }
        /// Same rounding and bounds as Cockpit RX; no inferred schedule or patient weight.
        public func calculate(weight: Double, perKg: Double?, unit: String) throws -> (plan: Plan, explanation: String) {
            func decimal(_ n: Double) -> String { n.formatted(.number.locale(Locale(identifier: "pt_BR")).precision(.fractionLength(0...1))) }
            guard weight.isFinite, mgKgDia > 0, dias > 0, dosesDia > 0 else { throw CockpitError.message("Confira o peso para calcular.") }
            if let capsule = mgPorUnidade {
                let rate = perKg ?? mgKgDia
                guard (20...200).contains(weight), capsule > 0, steps.contains(rate) else { throw CockpitError.message("Informe peso entre 20 e 200 kg e selecione a dose proposta.") }
                let units = max(1, Int((rate * weight / capsule).rounded()))
                let daily = Double(units) * capsule
                var explanation = "\(decimal(weight)) kg × \(decimal(rate)) mg/kg/dia → \(units) de \(decimal(capsule)) mg (\(decimal(daily)) mg/dia)."
                if let range = doseAcumuladaMgKg, range.count == 2 {
                    explanation += " Dose acumulada de \(decimal(range[0])) a \(decimal(range[1])) mg/kg: \(Int((range[0] * weight / daily).rounded())) a \(Int((range[1] * weight / daily).rounded())) dias nesta dose."
                }
                let text = texto.replacingOccurrences(of: "__", with: "\(units) \(units == 1 ? "cápsula" : "cápsulas") (\(decimal(daily)) mg)")
                guard units * dias <= 999 else { throw CockpitError.message("A quantidade calculada excede o limite do modelo.") }
                return (Plan(label: "Usar cálculo", text: text, quantity: units * dias, days: dias), explanation)
            }
            guard (1...150).contains(weight), let concentration = mgPorMl, concentration > 0 else { throw CockpitError.message("Informe peso entre 1 e 150 kg.") }
            let daily = min(mgKgDia * weight, maxMgDia ?? .infinity)
            let mg = (daily / Double(dosesDia)).rounded()
            let ml = (mg / concentration * 10).rounded() / 10
            guard ml > 0 else { throw CockpitError.message("O volume arredondado é zero. Confira a apresentação e a dose manualmente.") }
            var quantity: Int?
            let regex = try NSRegularExpression(pattern: #"(\d+(?:,\d+)?)\s*mL"#)
            let ns = unit as NSString
            if let match = regex.firstMatch(in: unit, range: NSRange(location: 0, length: ns.length)),
               let volume = Double(ns.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: ".")), volume > 0 {
                quantity = Int(ceil(ml * Double(dosesDia * dias) / volume))
            }
            guard quantity.map({ (1...999).contains($0) }) ?? true else { throw CockpitError.message("A quantidade calculada excede o limite do modelo.") }
            let text = texto.replacingOccurrences(of: "__ mL", with: "\(decimal(ml)) mL (\(decimal(mg)) mg\(componente.map { " de " + $0 } ?? ""))")
                .replacingOccurrences(of: "__", with: decimal(ml))
            let cap = daily < mgKgDia * weight ? " (limitado a \(decimal(daily)) mg/dia)" : ""
            return (Plan(label: "Usar cálculo", text: text, quantity: quantity, days: dias),
                    "\(decimal(mgKgDia)) mg/kg/dia\(cap), \(dosesDia) tomada(s): \(decimal(ml)) mL (\(decimal(mg)) mg) por tomada, \(dias) dias." + (quantity.map { " \($0) frasco(s)." } ?? ""))
        }
    }
    public static func load() throws -> Self {
        guard let url = DocumentResources.bundle.url(forResource: "medication-assistance", withExtension: "json", subdirectory: "CockpitPDF") else { throw CockpitError.message("Catálogo assistido indisponível nesta instalação.") }
        let catalog = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard catalog.version == 1, Set(catalog.entries.map(\.id)).count == catalog.entries.count else { throw CockpitError.message("Não foi possível conferir o catálogo assistido.") }
        return catalog
    }
    public func search(_ query: String, type: String) -> [Entry] {
        let words = query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return Array(entries.filter { entry in
            words.isEmpty ? entry.recipeType == type : words.allSatisfy { word in entry.keys.contains { $0.hasPrefix(word) } }
        }.sorted {
            if ($0.recipeType == type) != ($1.recipeType == type) { return $0.recipeType == type }
            if $0.sales != $1.sales { return $0.sales > $1.sales }
            return $0.id < $1.id
        }.prefix(30))
    }
}
