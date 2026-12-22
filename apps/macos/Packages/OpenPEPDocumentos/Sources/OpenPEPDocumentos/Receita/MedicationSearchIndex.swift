// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Pharmaceutical form in the few words a prescription needs, from CMED abbreviations or from the curated catalog.
enum MedicationForm {
    static let other = "outras apresentações"
    static func family(_ presentation: String) -> String {
        let all = words(presentation), head = Set(all.prefix { !["CT", "CX"].contains($0) }), any = Set(all)
        func has(_ values: String...) -> Bool { values.contains(where: head.contains) }
        let prolonged = head.contains { $0.hasPrefix("PROL") } || has("AP", "MODIFICADA", "MOD")
        if has("COM", "COMP", "COMPRIMIDO", "DRG", "DRAGEA") {
            if prolonged { return "comprimido lib. prolongada" }
            if head.contains(where: { $0.hasPrefix("SUBL") }) { return "comprimido sublingual" }
            if head.contains(where: { $0.hasPrefix("ORODIS") }) { return "comprimido orodispersível" }
            if head.contains(where: { $0.hasPrefix("EFE") }) { return "comprimido efervescente" }
            if head.contains(where: { $0.hasPrefix("MAST") }) { return "comprimido mastigável" }
            return has("VAG", "VAGINAL") ? "comprimido vaginal" : "comprimido"
        }
        if has("CAP", "CAPSULA") { return prolonged ? "cápsula lib. prolongada" : "cápsula" }
        let eye = has("OFT", "OFTALMICA"), vaginal = has("VAG", "VAGINAL", "GINEC")
        if has("CREM", "CREME") { return vaginal ? "creme vaginal" : "creme" }
        if has("POM", "POMADA") { return eye ? "pomada oftálmica" : vaginal ? "pomada vaginal" : "pomada" }
        if has("GEL") { return eye ? "gel oftálmico" : vaginal ? "gel vaginal" : has("OR", "ORAL") ? "gel oral" : "gel" }
        if has("ADES", "ADESIVO") { return "adesivo" }
        if has("SUP", "SUPOSITORIO") { return "supositório" }
        if has("OVL", "OVULO") { return "óvulo" }
        if has("PAS", "PAST", "PASTILHA") { return "pastilha" }
        if has("GOMA") { return "goma" }
        if has("SHAMP", "XAMP", "XAMPU") { return "xampu" }
        if has("ESM") { return "esmalte" }
        if has("COLUT") { return "colutório" }
        if has("NAS", "NASAL") { return "nasal" }
        if eye { return "colírio" }
        if has("OTO", "OTOL", "OTOLOGICA") { return "otológica" }
        if has("INAL", "AER", "AEROS") { return "inalatório" }
        if has("INJ", "INFUS", "INFUSAO", "INJETAVEL", "IV", "IM", "SC", "IVIM", "IMSC", "LIOF", "DEPOT") { return "injetável" }
        if has("CAPI", "CAPILAR") { return "capilar" }
        if has("TOP", "DERM", "DERMATOLOGICA", "LOC", "TOPICA") { return "uso tópico" }
        if has("XPE", "XAROPE") { return "xarope" }
        if has("ELX") { return "elixir" }
        if has("SUS", "SUSPENSAO", "EMU") { return any.contains("GOT") ? "gotas" : "suspensão oral" }
        if has("GRAN", "GRANULADO") { return "granulado" }
        if has("PO") { return head.contains { $0.hasPrefix("EFE") } ? "pó efervescente" : "pó oral" }
        if has("SOL", "SOLUCAO") { return any.contains("GOT") ? "gotas" : "solução oral" }
        return other
    }
    /// A form as stored in the prescription, back to its family.
    static func written(_ form: String) -> String { let known = family(form); return known == other ? form : known }
    /// Drops of a solution or of a suspension: one published form, two ways of writing it.
    static func same(_ a: String, _ b: String) -> Bool { broad(a) == broad(b) }
    private static func broad(_ value: String) -> String { ["gotas", "suspensão oral", "xarope", "pó oral", "granulado"].contains(value) ? "solução oral" : value }
    private static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR")).uppercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// The strength at the start of a CMED presentation ("(37,5 + 325) MG COM REV…"), written as in a prescription.
struct MedicationStrength: Equatable, Sendable {
    let label: String
    /// Same strength, same key: order of the components, spaces and g/mg do not matter.
    let key: String
    /// Numbers a doctor may type for it, in mg when the unit is a mass.
    let values: [Double]
    let keys: [String]
    private let labels: [String]
    private static let number = #"\d+(?:\.\d{3})*(?:,\d+)?"#
    private static let unit = #"(?:MCG|MG|G|MUI|UI|U|UTR|KUI|MEQ|ML|%)"#
    private static let part = try! NSRegularExpression(pattern: "^\\s*(\(number))\\s*(\(unit)(?:\\s*/\\s*(?:\(number)\\s*)?(?:ML|MG|G|DOSE|H|L))?)?(?![A-Z0-9])")

    init?(presentation: String) {
        var rest = presentation.uppercased(), parts: [(String, String)] = []
        rest = rest.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ")
        while let match = Self.part.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), let value = Range(match.range(at: 1), in: rest), let whole = Range(match.range, in: rest) {
            parts.append((String(rest[value]), Range(match.range(at: 2), in: rest).map { String(rest[$0]) } ?? ""))
            rest = String(rest[whole.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard rest.hasPrefix("+") else { break }
            rest.removeFirst()
        }
        guard let last = parts.last(where: { !$0.1.isEmpty })?.1 else { return nil }
        var labels: [String] = [], keys: [String] = [], values: [Double] = []
        for (raw, own) in parts {
            var number = raw, unit = (own.isEmpty ? last : own).filter { $0 != " " }
            if number.contains(",") { while number.hasSuffix("0") { number.removeLast() }; if number.hasSuffix(",") { number.removeLast() } }
            guard var value = Double(number.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")) else { return nil }
            if unit == "G" { value *= 1000; unit = "MG" }
            if !number.contains(","), !number.contains("."), number.count > 3 { number = Int(number).map { $0.formatted(.number.locale(Locale(identifier: "pt_BR"))) } ?? number }
            let shown = unit == "MG" && value >= 1000 && value.truncatingRemainder(dividingBy: 500) == 0
                ? (value / 1000).formatted(.number.locale(Locale(identifier: "pt_BR")).precision(.fractionLength(0...2))) + " g"
                : number + " " + Self.readable(own.isEmpty ? last : own)
            labels.append(shown.replacingOccurrences(of: " %", with: "%")); keys.append("\(value)" + unit); values.append(value)
        }
        self.init(labels: labels, keys: keys, values: values)
    }
    private init(labels: [String], keys: [String], values: [Double]) {
        self.labels = labels; self.keys = keys; self.values = values
        label = labels.joined(separator: " + "); key = keys.sorted().joined(separator: "+")
    }
    /// The same doses with the components in another order.
    func reordered(_ order: [Int]) -> Self { Self(labels: order.map { labels[$0] }, keys: order.map { keys[$0] }, values: order.map { values[$0] }) }
    private static func readable(_ unit: String) -> String {
        unit.filter { $0 != " " }.replacingOccurrences(of: "MCG", with: "mcg").replacingOccurrences(of: "MG", with: "mg")
            .replacingOccurrences(of: "ML", with: "mL").replacingOccurrences(of: "MEQ", with: "mEq").replacingOccurrences(of: "DOSE", with: "dose")
            .replacingOccurrences(of: "/H", with: "/h").replacingOccurrences(of: "/G", with: "/g")
            .replacingOccurrences(of: "^G", with: "g", options: .regularExpression)
    }
}

/// What the doctor picked in the list: the ingredient, maybe a brand, maybe a dose with its form.
public struct MedicationChoice: Sendable {
    public let ingredient: String
    public let brand: String?
    public let dose: MedicationSearchIndex.Dose?
    /// Same text the document will print.
    public var printedName: String { CockpitPrescription.Medication(brand: brand, nome: ingredient).printedName }
}

/// Active ingredients with their brands, from the curated catalog and the CMED table, ready for a tolerant search.
public struct MedicationSearchIndex: Sendable {
    public struct Dose: Equatable, Sendable {
        public let form: String
        public let label: String
        let values: [Double]
        /// Exactly one of them: the curated presentation carries its receituário, the CMED one goes through the check.
        public let entry: CockpitMedicationCatalog.Entry?
        public let metadata: MedicationCatalogMetadata?
        /// False for a combination whose doses could not be tied to each component: only the brand is written with them.
        let namesIngredient: Bool
        /// A presentation that could not be split into strength and form is written whole, never dropped.
        var printedStrength: String { form == MedicationForm.other ? "" : label }
        var printedForm: String { form == MedicationForm.other ? label : form.replacingOccurrences(of: "lib.", with: "de liberação") }
    }
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: String
        /// nil is the active ingredient itself.
        public let brand: String?
        public let detail: String
        public let doses: [Dose]
        let words: [Int]
        /// "Aradois H": the letter tells one product from another but finds nothing by itself.
        var letters: Set<String> { Set(MedicationName.tokens(brand ?? "").filter { $0.count == 1 }) }
    }
    public struct Group: Identifiable, Sendable {
        public let id: String
        public let name: String
        /// "Notificação B", "Conferir receituário"; nil when nothing suggests more than a simple prescription.
        public let tag: String?
        /// The ingredient comes first, then every brand.
        public let rows: [Row]
        public let brandsOnly: Bool
        let words: [Int]
        let weight: Int
        let combination: Bool
    }
    public struct Hit: Identifiable, Sendable {
        public let group: Group
        public let rows: [Row]
        public let isApproximate: Bool
        public let note: String?
        /// Brands the query names.
        public let matchedBrands: Set<String>
        public var id: String { group.id }
    }
    public struct Results: Sendable {
        public let hits: [Hit]
        let amount: Amount?
        public static let empty = Results(hits: [], amount: nil)
        /// Whether a dose is the one typed; nil when no dose was typed.
        public func matches(_ dose: Dose) -> Bool? { amount.map { $0.matches(dose) } }
        /// The single dose of the row that was typed.
        public func typedDose(of row: Row) -> Dose? {
            let found = row.doses.filter { matches($0) == true }
            return found.count == 1 ? found[0] : nil
        }
    }
    struct Amount: Sendable {
        let value: Double, percent: Bool
        func matches(_ dose: Dose) -> Bool {
            dose.values.contains { abs($0 - value) < 0.0001 }
                || (percent && dose.label.contains("/") && dose.values.contains { abs($0 - value * 10) < 0.0001 })
        }
    }

    public let groups: [Group]
    /// Whether the CMED table is in; without it only the curated presentations are searched.
    public let isComplete: Bool
    private let vocabulary: [[UInt8]]
    static let retained = "RET"
    static let unknown = "Conferir receituário"

    public init(catalog: CockpitMedicationCatalog, general: MedicationCatalog? = nil) {
        var vocabulary: [String: Int] = [:]
        func ids(_ words: [String]) -> [Int] {
            var seen: Set<Int> = []
            return words.filter { $0.count > 1 && !Self.links.contains($0) }.map { word in
                if let id = vocabulary[word] { return id }
                vocabulary[word] = vocabulary.count; return vocabulary.count - 1
            }.filter { seen.insert($0).inserted }
        }
        struct Item { let form: String; let strength: MedicationStrength?; let metadata: MedicationCatalogMetadata; var isAttributed = false }
        struct Brand { var name: String; var laboratories: Set<String> = []; var items: [Item] = [] }
        struct Draft { var names: [String: Int] = [:]; var words: [String] = []; var entries: [CockpitMedicationCatalog.Entry] = []; var generic = Brand(name: ""); var brands: [String: Brand] = [:]
            /// Strength of a combination → component of each dose → laboratories that say so.
            var pairings: [String: [[String]: Set<String>]] = [:] }
        var drafts: [String: Draft] = [:], keys: [String: String] = [:], products: [String: String] = [:]
        func substanceKey(_ text: String) -> String {
            if let key = keys[text] { return key }
            let key = Self.key(text); keys[text] = key; return key
        }
        for entry in catalog.entries {
            var draft = drafts[substanceKey(entry.name)] ?? Draft()
            draft.entries.append(entry); draft.words += MedicationName.tokens(entry.name)
            // Without the table there are no brand rows for most controlled items: their search words lead to the ingredient.
            if general == nil { draft.words += entry.keys.flatMap(MedicationName.tokens) }
            for name in entry.brands { let key = MedicationName.key(name); if draft.brands[key] == nil { draft.brands[key] = Brand(name: name) } }
            drafts[substanceKey(entry.name)] = draft
        }
        var parsed: [String: (String, MedicationStrength?)] = [:]
        for item in general?.entries ?? [] where item.metadata.hospitalOnly != true && !item.presentation.contains("EMB HOSP") {
            let key = substanceKey(item.substance)
            guard !key.isEmpty else { continue }
            var draft = drafts[key] ?? Draft()
            if draft.names[item.substance] == nil { draft.words += MedicationName.tokens(item.substance) }
            draft.names[item.substance, default: 0] += 1
            var shape: (String, MedicationStrength?)
            if let known = parsed[item.presentation] { shape = known }
            else { shape = (MedicationForm.family(item.presentation), MedicationStrength(presentation: item.presentation)); parsed[item.presentation] = shape }
            // Kits, and strengths that do not tell every component, are written whole.
            if shape.0 == MedicationForm.other || shape.1?.keys.count != key.components(separatedBy: ";").count { shape = (MedicationForm.other, nil) }
            let name = products[item.name] ?? Self.product(item.name); products[item.name] = name
            // A product named after its substance is the ingredient, whatever its regulatory status.
            if let strength = shape.1, strength.keys.count > 1, substanceKey(name) == key {
                let pairs = zip(name.components(separatedBy: "+").map(Self.key), strength.keys).map { $0 + "=" + $1 }
                draft.pairings[strength.key, default: [:]][pairs.sorted(), default: []].insert(item.laboratory)
            }
            let plain = item.metadata.productType == "Genérico" || [name, String(name.prefix { !$0.isNumber })].contains { substanceKey($0) == key || Self.base(substanceKey($0)) == Self.base(key) }
            if plain { draft.generic.laboratories.insert(item.laboratory); draft.generic.items.append(Item(form: shape.0, strength: shape.1, metadata: item.metadata)) }
            else {
                let id = MedicationName.key(name)
                var brand = draft.brands[id] ?? Brand(name: name)
                brand.laboratories.insert(item.laboratory); brand.items.append(Item(form: shape.0, strength: shape.1, metadata: item.metadata)); draft.brands[id] = brand
            }
            drafts[key] = draft
        }

        func order(_ doses: [Dose]) -> [Dose] {
            doses.sorted {
                if $0.form != $1.form { return ($0.form == MedicationForm.other ? "~" : $0.form) < ($1.form == MedicationForm.other ? "~" : $1.form) }
                for (a, b) in zip($0.values, $1.values) where a != b { return a < b }
                return $0.label < $1.label
            }
        }
        /// One dose for each form and strength of the published presentations.
        func published(_ items: [Item], components: Int, anonymous: Bool) -> [Dose] {
            var order: [String] = [], found: [String: [Item]] = [:]
            for item in items {
                let id = item.strength.map { item.form + "|" + $0.key } ?? Self.packless(item.metadata.presentation)
                if found[id] == nil { order.append(id) }
                found[id, default: []].append(item)
            }
            return order.map { id in
                let same = found[id]!, restricted = same.filter { $0.metadata.hasRestrictedStripe }.count * 2 >= same.count
                let item = same.first { $0.metadata.hasRestrictedStripe == restricted } ?? same[0], source = item.metadata
                // For the ingredient alone no laboratory, product or registration was chosen.
                let metadata = !anonymous ? source : MedicationCatalogMetadata(ggrem: "", registration: nil, substance: source.substance, product: source.substance,
                    presentation: source.presentation, laboratory: "", therapeuticClassCMED: source.therapeuticClassCMED, atc: source.atc, publication: source.publication,
                    hospitalOnly: source.hospitalOnly, stripe: source.stripe, productType: nil)
                return Dose(form: item.strength == nil ? MedicationForm.other : item.form, label: item.strength?.label ?? Self.packless(source.presentation),
                            values: item.strength?.values ?? [], entry: nil, metadata: metadata, namesIngredient: components == 1 || item.isAttributed)
            }
        }
        /// Pens share a concentration, so their dose is what tells them apart.
        func curated(_ entries: [CockpitMedicationCatalog.Entry]) -> [Dose] {
            var seen: Set<String> = []
            return entries.sorted { $0.sales != $1.sales ? $0.sales > $1.sales : $0.id < $1.id }.compactMap { entry in
                let pen = !entry.dose.isEmpty && !entry.device.isEmpty
                let form = pen ? entry.unit.replacingOccurrences(of: "canetas", with: "caneta") : MedicationForm.family(entry.form)
                let label = pen ? entry.dose + " (" + entry.concentration + ")" : entry.concentration
                guard seen.insert(form + "|" + label).inserted else { return nil }
                let numbers = pen ? entry.dose.components(separatedBy: " ou ") : [entry.concentration]
                return Dose(form: form, label: label, values: numbers.flatMap { MedicationStrength(presentation: $0)?.values ?? [] }, entry: entry, metadata: nil, namesIngredient: true)
            }
        }

        var groups: [Group] = []
        for (key, var draft) in drafts {
            let components = key.components(separatedBy: ";")
            if components.count > 1 {
                // The table does not say which component each dose belongs to, and at least one record has them exchanged.
                // They follow the name only when three laboratories agree and none disagrees.
                func attributed(_ item: Item) -> Item? {
                    guard let strength = item.strength, let pairings = draft.pairings[strength.key], pairings.count == 1, let (pairs, laboratories) = pairings.first, laboratories.count >= 3 else { return nil }
                    var order: [Int] = []
                    for component in components {
                        guard let dose = pairs.first(where: { $0.hasPrefix(component + "=") })?.dropFirst(component.count + 1),
                              let index = strength.keys.indices.first(where: { strength.keys[$0] == dose && !order.contains($0) }) else { return nil }
                        order.append(index)
                    }
                    return Item(form: item.form, strength: strength.reordered(order), metadata: item.metadata, isAttributed: true)
                }
                draft.generic.items = draft.generic.items.map { attributed($0) ?? $0 }
                for id in draft.brands.keys { draft.brands[id]!.items = draft.brands[id]!.items.map { attributed($0) ?? $0 } }
            }
            let name = draft.entries.first?.name ?? (components.count > 1 ? components.compactMap { component in
                draft.names.keys.sorted().lazy.flatMap { $0.components(separatedBy: ";") }.first { Self.key($0) == component }
            }.joined(separator: ";") : nil).map(Self.display) ?? Self.display(draft.names.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? key)
            func matching(_ form: String, _ strength: MedicationStrength?) -> [CockpitMedicationCatalog.Entry] {
                guard let strength else { return [] }
                return draft.entries.filter { MedicationStrength(presentation: $0.concentration)?.key == strength.key && MedicationForm.same(MedicationForm.family($0.form), form) }
            }
            var brands: [(count: Int, row: Row)] = []
            for (id, brand) in draft.brands {
                let own = draft.entries.filter { entry in entry.brands.contains { MedicationName.key($0) == id } }
                var chosen: [CockpitMedicationCatalog.Entry] = brand.items.isEmpty ? own : [], rest: [Item] = []
                for item in brand.items {
                    let options = matching(item.form, item.strength), named = options.filter(own.contains)
                    if !named.isEmpty { chosen += named }
                    // The dose of a pen is not in the CMED table: without the brand in the catalog it is not guessed.
                    else if let best = options.filter({ $0.device.isEmpty }).max(by: { $0.sales < $1.sales }) { chosen.append(best) }
                    else { rest.append(item) }
                }
                let laboratories = brand.laboratories.sorted()
                let detail = laboratories.count == 1 ? Self.laboratory(laboratories[0]) : laboratories.isEmpty ? "" : "\(laboratories.count) laboratórios"
                brands.append((brand.items.count, Row(id: key + "|" + id, brand: brand.name, detail: detail,
                    doses: order(curated(chosen) + published(rest, components: components.count, anonymous: false)), words: ids(MedicationName.tokens(brand.name)))))
            }
            brands.sort { $0.count != $1.count ? $0.count > $1.count : $0.row.id < $1.row.id }
            let source = draft.generic.items.isEmpty ? draft.brands.sorted { $0.key < $1.key }.flatMap { $0.value.items } : draft.generic.items
            let doses = order(curated(draft.entries) + published(source.filter { matching($0.form, $0.strength).isEmpty }, components: components.count, anonymous: true).filter(\.namesIngredient))
            let count = draft.generic.laboratories.count, brandsOnly = count == 0 && !brands.isEmpty
            let detail = brandsOnly ? "Princípio ativo · só marcas; o paciente escolhe" : count == 0 ? "Princípio ativo" : "Princípio ativo · " + (count == 1 ? "1 laboratório" : "\(count) laboratórios")
            let row = Row(id: key + "|", brand: nil, detail: doses.isEmpty ? "Princípio ativo · dose a escrever na receita" : detail, doses: doses, words: [])
            let types = Set(draft.entries.map(\.recipeType)), restricted = doses.filter { $0.metadata?.hasRestrictedStripe == true }.count
            let tag: String? = if !types.isEmpty { types.sorted().map { CockpitPrescription.names[$0] ?? $0 }.joined(separator: " ou ") }
                else if catalog.controlled.isRetainedOnly(name) { CockpitPrescription.names[Self.retained] }
                else if !catalog.controlled.substances(in: name).isEmpty || (restricted > 0 && restricted * 2 >= doses.count) { Self.unknown }
                else { nil }
            groups.append(Group(id: key, name: name, tag: tag, rows: [row] + brands.map(\.row), brandsOnly: brandsOnly, words: ids(draft.words),
                                weight: draft.names.values.reduce(0, +) + draft.entries.count, combination: key.contains(";")))
        }
        self.groups = groups.sorted { $0.id < $1.id }
        isComplete = general != nil
        self.vocabulary = vocabulary.sorted { $0.value < $1.value }.map { Array($0.key.utf8) }
    }

    /// Brands with the presentation chosen by the ingredient alone, when only brands sell it: for the doctor to tell the patient, never printed.
    func brands(with medication: CockpitPrescription.Medication) -> [String] {
        guard isComplete, medication.brand == nil, let group = groups.first(where: { $0.brandsOnly && $0.name == medication.nome }),
              let dose = group.rows[0].doses.first(where: { dose in
                  if let entry = medication.assistance { return dose.entry?.id == entry.id }
                  return dose.entry == nil && dose.printedStrength == medication.concentracao && dose.printedForm == medication.forma
              }) else { return [] }
        return group.rows.dropFirst().filter { $0.doses.contains { $0.form == dose.form && $0.label == dose.label } }.compactMap(\.brand)
    }

    // MARK: Search

    private static let links: Set<String> = ["de", "do", "da", "com", "para", "em"]
    private static let units: Set<String> = ["mg", "ml", "mcg", "ui", "mui", "g"]
    private static let forms = ["nasal": "nasal", "spray": "nasal", "gotas": "gotas", "gota": "gotas", "comprimido": "comprimido", "comprimidos": "comprimido", "comp": "comprimido", "cp": "comprimido",
        "capsula": "cápsula", "capsulas": "cápsula", "caps": "cápsula", "injetavel": "injetável", "ampola": "injetável", "caneta": "caneta", "xarope": "xarope", "suspensao": "suspensão oral",
        "colirio": "colírio", "creme": "creme", "pomada": "pomada", "gel": "gel", "adesivo": "adesivo", "supositorio": "supositório"]
    /// Everyday names that no table carries.
    private static let aliases = [(words: ["soro", "fisiologico"], ingredient: "cloreto de sodio", percent: 0.9, note: "Soro fisiológico é o de 0,9% (9 mg/mL)")]
    private static let amount = try! NSRegularExpression(pattern: #"(?<![a-z0-9,.])(\d+(?:[.,]\d+)?)\s*(mcg|mg|mui|ui|ml|g|%)?(?:\s*/\s*(?:\d+\s*)?(?:ml|g|mg|dose))?(?![a-z0-9])"#)

    public func search(_ query: String, limit: Int = 12) -> Results {
        var text = query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR")).lowercased()
        var amount: Amount?
        for match in Self.amount.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let whole = Range(match.range, in: text), let number = Range(match.range(at: 1), in: text) else { continue }
            let unit = Range(match.range(at: 2), in: text).map { String(text[$0]) }
            if let value = Double(text[number].replacingOccurrences(of: ",", with: ".")) { amount = Amount(value: unit == "g" ? value * 1000 : value, percent: unit == "%") }
            text.replaceSubrange(whole, with: " ")
        }
        var form: String?, letters: Set<String> = []
        var words = MedicationName.tokens(text).filter { word in
            if let value = Self.forms[word] { form = value; return false }
            if word.count == 1 { letters.insert(word) }
            return word.count > 1 && !Self.links.contains(word) && !Self.units.contains(word)
        }
        var note: String?
        if let alias = Self.aliases.first(where: { alias in words.contains(alias.words[0]) && words.allSatisfy { word in word == alias.words[0] || alias.words[1].hasPrefix(word) || word.hasPrefix(String(alias.words[1].prefix(8))) } }) {
            words = MedicationName.tokens(alias.ingredient).filter { !Self.links.contains($0) }; note = alias.note
            if amount == nil { amount = Amount(value: alias.percent, percent: true) }
        }
        var scores = words.map { word in let typed = Array(word.utf8); return vocabulary.map { Self.score(typed, $0) } }
        // A word that no name has ("Ritalina LA", a laboratory) does not hide what the others found.
        let known = words.indices.filter { index in scores[index].contains { $0 >= 0.55 } }
        words = known.map { words[$0] }; scores = known.map { scores[$0] }
        guard !words.isEmpty else { return Results(hits: [], amount: amount) }
        func best(_ word: Int, _ ids: [Int]) -> Double { ids.reduce(0) { max($0, scores[word][$1]) } }

        var hits: [(hit: Hit, score: Double, weight: Int)] = []
        for group in groups {
            let ingredient = words.indices.map { best($0, group.words) }
            var top = ingredient.min() ?? 0, brands: [String: Double] = [:]
            for row in group.rows where !row.words.isEmpty {
                let own = words.indices.map { best($0, row.words) }
                guard own.contains(where: { $0 > 0 }) else { continue }
                let score = zip(own, ingredient).map { max($0, $1) }.min() ?? 0
                if score >= 0.55, zip(own, ingredient).contains(where: { $0 > $1 }) { brands[row.id] = score }
                // "Dorflex" is the brand before it is the beginning of "Dorflex Uno".
                let whole = score == 1 && row.words.count == words.count && own.allSatisfy { $0 == 1 } ? 0.08 : 0
                top = max(top, score + whole + (score >= 0.55 && !letters.isEmpty && letters.isSubset(of: row.letters) ? 0.06 : 0))
            }
            guard top >= 0.55 else { continue }
            var rows = group.rows
            if let form {
                func suits(_ dose: Dose) -> Bool { dose.form.hasPrefix(form) }
                func close(_ dose: Dose) -> Bool { MedicationForm.same(dose.form, form) }
                for test in [suits, close] where rows.contains(where: { $0.doses.contains(where: test) }) {
                    rows = rows.map { Row(id: $0.id, brand: $0.brand, detail: $0.detail, doses: $0.doses.filter(test), words: $0.words) }.filter { !$0.doses.isEmpty || $0.brand == nil }
                    break
                }
            }
            func rank(_ row: Row) -> (Int, Double, Int) {
                (row.brand == nil ? 1 : 0, (brands[row.id] ?? 0) + (!letters.isEmpty && letters.isSubset(of: row.letters) ? 0.06 : 0), note != nil && row.doses.contains { amount?.matches($0) == true } ? 1 : 0)
            }
            rows = rows.enumerated().sorted { rank($0.element) != rank($1.element) ? rank($0.element) > rank($1.element) : $0.offset < $1.offset }.map(\.element)
            hits.append((Hit(group: group, rows: rows, isApproximate: top < 0.65, note: note, matchedBrands: Set(brands.keys)), top - (group.combination ? 0.05 : 0), group.weight))
        }
        if hits.isEmpty, words.count > 1, case let long = words.filter({ $0.count > 3 }), !long.isEmpty, long.count < words.count {
            return Results(hits: search(long.joined(separator: " "), limit: limit).hits, amount: amount)
        }
        let cut = (hits.map(\.score).max() ?? 0) - 0.25
        return Results(hits: hits.filter { $0.score >= cut }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.weight != $1.weight ? $0.weight > $1.weight : $0.hit.id < $1.hit.id }
            .prefix(limit).map(\.hit), amount: amount)
    }
    /// Whole word, its beginning, its middle, or a spelling close to it.
    private static func score(_ typed: [UInt8], _ word: [UInt8]) -> Double {
        if typed == word { return 1 }
        if word.starts(with: typed) { return 0.9 }
        if typed.count >= 4, word.count > typed.count, contains(word, typed) { return 0.7 }
        guard typed.count >= 5, let first = word.first, first == typed[0] || typed.count >= 7 else { return 0 }
        let limit = typed.count >= 8 ? 2 : 1
        if MedicationName.distance(typed, word, limit: limit) != nil { return 0.6 }
        return word.count > typed.count && MedicationName.distance(typed, Array(word.prefix(typed.count)), limit: limit) != nil ? 0.58 : 0
    }
    private static func contains(_ word: [UInt8], _ part: [UInt8]) -> Bool {
        (1...(word.count - part.count)).contains { word[$0..<$0 + part.count].elementsEqual(part) }
    }

    // MARK: Names

    /// Components in any order. Sodium is left out because the table writes it or not for the same generic.
    static func key(_ substance: String) -> String {
        substance.replacingOccurrences(of: "+", with: ";").components(separatedBy: ";").map { part in
            var words = MedicationName.tokens(part)
            if words.count > 1, ["sodica", "sodico", "dissodica", "dissodico"].contains(words.last) { words.removeLast() }
            return words.joined(separator: " ")
        }.filter { !$0.isEmpty }.sorted().joined(separator: ";")
    }
    private static func base(_ key: String) -> String {
        key.components(separatedBy: ";").map { part in
            var words = part.split(separator: " ")
            if words.count > 2, words[1] == "de", words[0].hasSuffix("ato") { words.removeFirst(2) }
            if words.count > 1, ["potassica", "potassico", "calcica", "calcico", "magnesica", "magnesico"].contains(words.last) { words.removeLast() }
            return words.joined(separator: " ")
        }.sorted().joined(separator: ";")
    }
    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"\([^)]*\)?"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
    private static func product(_ text: String) -> String {
        let keep: Set<String> = ["XR", "SR", "CR", "LP", "AP", "SL", "ODT", "XL", "ER", "HCT", "D", "H", "AM", "HD", "BD", "DS", "EMS", "UD", "MR", "LA", "II", "III"]
        return clean(text).split(separator: " ").map { keep.contains(String($0)) ? String($0) : links.contains($0.lowercased()) ? $0.lowercased() : $0.capitalized }.joined(separator: " ")
    }
    private static func display(_ substance: String) -> String {
        let text = substance.components(separatedBy: ";").map(clean).filter { !$0.isEmpty }.joined(separator: " + ").lowercased()
        return text.prefix(1).uppercased() + text.dropFirst()
    }
    private static func laboratory(_ text: String) -> String { clean(text).split(separator: " ").prefix(2).map(\.capitalized).joined(separator: " ") }
    private static let abbreviations = ["SOL": "solução", "SUS": "suspensão", "INJ": "injetável", "OR": "oral", "CREM": "creme", "POM": "pomada", "DERM": "dermatológico", "PO": "pó", "LIOF": "liofilizado",
        "LIB": "liberação", "RETARD": "retardada", "PROL": "prolongada", "COMREV": "comprimido revestido", "DURA": "dura", "GEL": "gel", "MOLE": "mole", "DRG": "drágea", "OFT": "oftálmica", "NAS": "nasal", "ADES": "adesivo"]
    private static func packless(_ presentation: String) -> String {
        let text = presentation.replacingOccurrences(of: "\u{a0}", with: " ")
        let end = text.range(of: #"\s(CT|CX|FR|BG)\s"#, options: .regularExpression)?.lowerBound ?? text.endIndex
        let readable = MedicationPresentation.readable(String(text[..<end])).replacingOccurrences(of: "/ML", with: "/mL").replacingOccurrences(of: "/G", with: "/g")
        return readable.split(separator: " ").map { abbreviations[String($0)] ?? String($0) }.joined(separator: " ")
    }
}

/// One index per run: the curated catalog at once, the CMED table when it is ready.
public actor MedicationSearchStore {
    public static let shared = MedicationSearchStore()
    private let table: @Sendable () async throws -> MedicationCatalog
    public init(table: @escaping @Sendable () async throws -> MedicationCatalog = { try await MedicationCatalog.load() }) { self.table = table }
    private var curated: MedicationSearchIndex?
    private var complete: (index: MedicationSearchIndex, publication: String, count: Int)?
    public func local(_ catalog: CockpitMedicationCatalog) -> MedicationSearchIndex {
        if let complete { return complete.index }
        let index = curated ?? MedicationSearchIndex(catalog: catalog); curated = index; return index
    }
    public func full(_ catalog: CockpitMedicationCatalog) async throws -> MedicationSearchIndex {
        let general = try await table()
        if let complete, complete.publication == general.publication, complete.count == general.entries.count { return complete.index }
        let index = MedicationSearchIndex(catalog: catalog, general: general)
        complete = (index, general.publication, general.entries.count); return index
    }
}
