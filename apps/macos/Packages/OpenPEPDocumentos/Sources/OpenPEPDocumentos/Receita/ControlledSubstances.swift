// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Names compared without accents, hydrates, parentheses or punctuation, so one substance has one spelling.
enum MedicationName {
    static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR")).lowercased()
        var words: [String] = [], word = "", depth = 0
        let scalars = Array(folded.unicodeScalars)
        func isWord(_ scalar: Unicode.Scalar) -> Bool { ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) }
        func close() {
            let value = word.replacingOccurrences(of: "dihidro", with: "diidro"); word = ""
            guard !value.isEmpty, !["anidro", "anidra", "anidros", "anidras", "h2o"].contains(value),
                  !["idratado", "idratada", "idratados", "idratadas"].contains(where: value.hasSuffix) else { return }
            words.append(value)
        }
        for (index, scalar) in scalars.enumerated() {
            if scalar == "(" { close(); depth += 1 } else if scalar == ")" { depth = max(0, depth - 1) }
            else if depth > 0 { continue }
            else if isWord(scalar) { word.unicodeScalars.append(scalar) }
            else if scalar == "-", index > 0, index + 1 < scalars.count, isWord(scalars[index - 1]), isWord(scalars[index + 1]) { continue }
            else { close() }
        }
        close()
        return words
    }
    static func key(_ text: String) -> String { tokens(text).joined(separator: " ") }

    /// Edits between two words, or nil above the limit.
    static func distance(_ a: [UInt8], _ b: [UInt8], limit: Int) -> Int? {
        guard abs(a.count - b.count) <= limit else { return nil }
        var previous = Array(0...b.count), current = previous
        for i in 0..<a.count {
            current[0] = i + 1
            var best = current[0]
            for j in 0..<b.count {
                current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (a[i] == b[j] ? 0 : 1))
                best = min(best, current[j + 1])
            }
            guard best <= limit else { return nil }
            swap(&previous, &current)
        }
        return previous[b.count] <= limit ? previous[b.count] : nil
    }
}

/// Decides whether a text names something that leaves the simple prescription. It only ever stops: the type of
/// receituário comes from the curated presentation, because several lists have exceptions by dose and form.
public struct ControlledSubstances: Sendable {
    /// Lists A1 to C5 of Portaria SVS/MS 344/1998 (RDC 1.036/2026), as in apps/openpep-rx/scripts/medicamentos/gerar-rce.mjs.
    /// Left out, by the addenda of the lists: loperamida, carisoprodol, adapaleno (topical only) and benzidamina.
    static let notified = """
        Acetilmetadol; Alfacetilmetadol; Alfameprodina; Alfametadol; Alfaprodina; Alfentanila; Alilprodina; Anileridina; Bezitramida; Benzetidina;
        Benzilmorfina; Benzoilmorfina; Betacetilmetadol; Betameprodina; Betametadol; Betaprodina; Buprenorfina; Butorfanol; Clonitazeno; Codoxima;
        Concentrado de palha de dormideira; Dextromoramida; Diampromida; Dietiltiambuteno; Difenoxilato; Difenoxina; Diidromorfina; Dimefeptanol;
        metadol; Dimenoxadol; Dimetiltiambuteno; Dioxafetila; Dipipanona; Drotebanol; Etilmetiltiambuteno; Etonitazeno; Etoxeridina; Fenadoxona;
        Fenampromida; Fenazocina; Fenomorfano; Fenoperidina; Fentanila; Furetidina; Hidrocodona; Hidromorfinol; Hidromorfona; Hidroxipetidina;
        Intermediário da metadona; Intermediário da moramida; Intermediário "a" da petidina; Intermediário "b" da petidina; Intermediário "c" da
        petidina; Isometadona; Levofenacilmorfano; Levometorfano; Levomoramida; Levorfanol; Metadona; Metazocina; Metildesorfina; Metildiidromorfina;
        Metopona; Mirofina; Morferidina; Morfina; Morinamida; Nicomorfina; Noracimetadol; Norlevorfanol; Normetadona; Normorfina; Norpipanona;
        N-oxicodeína; N-oximorfina; Ópio; Oripavina; Oxicodona; Oximorfona; Petidina; Piminodina; Piritramida; Proeptazina; Properidina;
        Racemetorfano; Racemoramida; Racemorfano; Remifentanila; Sufentanila; Tapentadol; Tebacona; Tebaína; Tilidina; Trimeperidina; Viminol;
        Acetildiidrocodeina; Codeína; Dextropropoxifeno; Diidrocodeína; Etilmorfina; Folcodina; Nalbufina; Nalorfina; Nicocodina; Nicodicodina;
        Norcodeína; Propiram; Tramadol; Anfetamina; Catina; Clorfentermina; Dexanfetamina; Dronabinol; Femetrazina; Fenciclidina; Fenetilina;
        Fenfluramina; Levanfetamina; Lisdexanfetamina; Metilfenidato; Metilsinefrina; Tanfetamina; Alfaxalona; Alobarbital; Alprazolam; Amineptina;
        Amobarbital; Aprobarbital; Armodafinila; Barbexaclona; Barbital; Bromazepam; Bromazolam; Brotizolam; Butabarbital; Butalbital; Camazepam;
        Cetamina; Cetazolam; Ciclobarbital; Clobazam; Clonazepam; Clonazolam; Clorazepam; Clorazepato; Clordiazepóxido; Cloreto de etila; Cloreto de
        metileno/diclorometano; Clotiazepam; Cloxazolam; Delorazepam; Diazepam; Diclazepam; Escetamina; Estazolam; Eszopiclona; Etclorvinol;
        Etilanfetamina; N-etilanfetamina; Etinamato; Etizolam; Fenazepam; Fenobarbital; Flualprazolam; Flubromazolam; Fludiazepam; Flunitrazepam;
        Flunitrazolam; Flurazepam; GBL; GHB; ácido gama; Glutetimida; Halazepam; Haloxazolam; Lefetamina; Lemborexante; Loflazepato de etila;
        Loprazolam; Lorazepam; Lormetazepam; Medazepam; Meprobamato; Mesocarbo; Metilfenobarbital; prominal; Metiprilona; Midazolam; Modafinila;
        Nimetazepam; Nitrazepam; Norcanfano; fencanfamina; Nordazepam; Oxazepam; Oxazolam; Pemolina; Pentazocina; Pentobarbital; Perampanel;
        Pinazepam; Pipradrol; Pirovalerona; Prazepam; Prolintano; Propilexedrina; Remimazolam; Secbutabarbital; Secobarbital; Temazepam; Tetrazepam;
        Tiamilal; Tiopental; Triazolam; Tricloroetileno; Triexifenidil; Vinilbital; Zaleplona; Zolpidem; Zopiclona; Aminorex; Anfepramona;
        Femproporex; Fendimetrazina; Fentermina; Mazindol; Mefenorex; Sibutramina; Acepromazina; Ácido valpróico; Agomelatina; Amantadina;
        Amissulprida; Amitriptilina; Amoxapina; Aripiprazol; Asenapina; Atomoxetina; Azaciclonol; Beclamida; Benactizina; Benfluorex; Benzoctamina;
        Benzoquinamida; Biperideno; Brexpiprazol; Brivaracetam; Bupropiona; Buspirona; Butaperazina; Butriptilina; Canabidiol; CBD; Captodiamo;
        Carbamazepina; Caroxazona; Celecoxibe; Cenobamato; Ciclarbamato; Ciclexedrina; Ciclopentolato; Cisaprida; Citalopram; Clomacrano; Clometiazol;
        Clomipramina; Clorexadol; Clorpromazina; Clorprotixeno; Clotiapina; Clozapina; Dapoxetina; Desflurano; Desipramina; Desvenlafaxina;
        Deutetrabenazina; Dexetimida; Dexmedetomidina; Dibenzepina; Dimetracrina; Disopiramida; Dissulfiram; Divalproato de sódio; Dixirazina;
        Donepezila; Doxepina; Droperidol; Duloxetina; Ectiluréia; Emilcamato; Enflurano; Entacapona; Escitalopram; Estiripentol; Etomidato;
        Etoricoxibe; Etossuximida; Facetoperano; Femprobamato; Fenaglicodol; Fenelzina; Feniprazina; Fenitoina; Flufenazina; Flumazenil; Fluoxetina;
        Flupentixol; Fluvoxamina; Gabapentina; Galantamina; Haloperidol; Halotano; Hidrato de cloral; Hidroclorbezetilamina; Hidroxidiona;
        Homofenazina; Imicloprazina; Imipramina; Imipraminóxido; Iproclozida; Isocarboxazida; Isoflurano; Isopropil-crotonil-uréia; Lacosamida;
        Lamotrigina; Leflunomida; Levetiracetam; Levomepromazina; Levomilnaciprana; Lisurida; Lítio; Loxapina; Lumiracoxibe; Lurasidona; Mavacanteno;
        Maprotilina; Meclofenoxato; Mefenoxalona; Mefexamida; Memantina; Mepazina; Mesoridazina; Metilnaltrexona; Metilpentinol; Metisergida;
        Metixeno; Metopromazina; Metoxiflurano; Mianserina; Milnaciprana; Miltefosina; Minaprina; Mirtazapina; Misoprostol; Moclobemida; Molnupiravir;
        Moperona; Naloxona; Naltrexona; Nefazodona; Nialamida; Nitrito de isobutila; Nitrito de isopentila; Nitrito de isopropila; Nomifensina;
        Nortriptilina; Noxiptilina; Olanzapina; Opipramol; Oxcarbazepina; Oxibuprocaína; benoxinato; Oxifenamato; Oxipertina; Paliperidona;
        Parecoxibe; Paroxetina; Penfluridol; Perfenazina; Pergolida; Periciazina; propericiazina; Pimozida; Pipamperona; Pipotiazina; Pramipexol;
        Pregabalina; Primidona; Proclorperazina; Promazina; Propanidina; Propiomazina; Propofol; Protipendil; Protriptilina; Proximetacaina;
        Quetiapina; Ramelteona; Rasagilina; Reboxetina; Ribavirina; Rimonabanto; Risperidona; Rivastigmina; Rofecoxibe; Ropinirol; Rotigotina;
        Rufinamida; Selegilina; Sertralina; Sevoflurano; Sulpirida; Sultoprida; Tacrina; Teriflunomida; Tetrabenazina; Tetracaína; Tiagabina;
        Tianeptina; Tiaprida; Tioproperazina; Tioridazina; Tiotixeno; Tolcapona; Topiramato; Tranilcipromina; Trazodona; Triclofós; Trifluoperazina;
        Trifluperidol; Trimipramina; Troglitazona; Valdecoxibe; Valproato sódico; Venlafaxina; Veraliprida; Vigabatrina; Vilazodona; Vortioxetina;
        Ziprasidona; Zotepina; Zuclopentixol; Acitretina; Bexaroteno; Isotretinoína; Tretinoína; Ftalimidoglutarimida; talidomida; Lenalidomida;
        Pomalidomida; Androstanolona; Bolasterona; Boldenona; Cloroxomesterona; Clostebol; Deidroclormetiltestosterona; Drostanolona; Estanolona;
        Estanozolol; Etilestrenol; Fluoximesterona; fluoximetiltestosterona; Formebolona; Gestrinona; Mesterolona; Metandienona; metandrostenolona;
        Metandranona; Metandriol; Metenolona; Metiltestosterona; Mibolerona; Nandrolona; Noretandrolona; Oxandrolona; Oximesterona; Oximetolona;
        Prasterona; deidroepiandrosterona; Somapacitana; Somatrogona; Somatropina; hormônio do crescimento humano; Testosterona; Trembolona; Cannabis;
        Tetraidrocanabinol; Tetrahidrocanabinol; Valproato; Valproico; Divalproato; Talidomida
        """
    /// IN 360/2025 (antimicrobials and GLP-1, alone or combined), as in gerar-retencao.mjs, plus cefdinir.
    static let retained = """
        ácido clavulânico; clavulanato; ácido fusídico; fusidato; ácido nalidíxico; ácido oxolínico; ácido pipemídico; amicacina; amoxicilina;
        ampicilina; axetilcefuroxima; axetil cefuroxima; azitromicina; aztreonam; bacitracina; besifloxacino; besifloxacina; brodimoprima;
        capreomicin; capreomicina; carbenicilina; cefaclor; cefadroxil; cefadroxila; cefalexina; cefalotina; cefazolina; cefepima; cefodizima;
        cefoperazona; cefotaxima; cefoxitina; cefpodoxima; cefefpiroma; cefpiroma; cefprozil; cefprozila; ceftadizima; ceftazidima; ceftarolina
        fosamila; ceftarolina; ceftobiprol; ceftobiprole; ceftriaxona; cefuroxima; ciprofloxacina; ciprofloxacino; claritromicina; clindamicina;
        clofazimina; clorfenesina; cloranfenicol; cloxacilina; dactinomicina; daptomicina; dapsona; delamanide; delamanida; dicloxacilina;
        difenilsulfona; diidroestreptomicina; diritromicina; doripenem; doxiciclina; eritromicina; ertapenem; espectinomicina; espiramicina;
        estreptomicina; etambutol; etionamida; fosfomicina; ftalilsulfatiazol; gatifloxacina; gatifloxacino; gemifloxacino; gemifloxacina;
        gentamicina; gramicidina; imipenem; isoniazida; levofloxacina; levofloxacino; linezolida; limeciclina; lincomicina; lomefloxacina;
        lomefloxacino; loracarbef; mandelamina; meropenem; metampicilina; metronidazol; benzoilmetronidazol; minociclina; miocamicina; mitomicina;
        moxifloxacino; moxifloxacina; mupirocina; neomicina; netilmicina; nitrofural; nitrofurazona; nitrofurantoína; nitroxolina; norfloxacina;
        norfloxacino; ofloxacina; ofloxacino; oxacilina; oxitetraciclina; pefloxacina; pefloxacino; penicilina G; benzilpenicilina; penicilina V;
        fenoximetilpenicilina; piperacilina; pirazinamida; polimixina B; pristinamicina; protionamida; retapamulina; rifabutina; rifamicina;
        rifampicina; rifapentina; rosoxacina; roxitromicina; sulbactam; sulfacetamida; sulfadiazina; sulfadoxina; sulfaguanidina; sulfamerazina;
        sulfanilamida; sulfametizol; sulfametoxazol; sulfametoxipiridazina; sulfametoxipirimidina; sulfatiazol; sultamicilina; tazobactam; tedizolida;
        teicoplanina; telitromicina; tetraciclina; tianfenicol; ticarcilina; tigeciclina; tirotricina; tobramicina; trimetoprima; trovafloxacina;
        trovafloxacino; vancomicina; semaglutida; liraglutida; dulaglutida; tirzepatida; lixisenatida; cefdinir; fusídico; penicilina
        """
    /// Uncontrolled names of the CMED table within reach of the spelling tolerance.
    static let distinct: Set<String> = ["taurina", "benzocaina", "hidroxizina", "feniramina", "prometazina", "protamina", "clorfenamina",
        "clisterol", "gastrinon", "penicilamina", "rifaximina", "multitosse", "duratocin", "tinidazol", "vedotina", "oncilega"]
    /// Words of brand names that say nothing about the medication.
    static let generic: Set<String> = ["oral", "nasal", "spray", "dual", "sigma", "colirio", "flash", "tabs", "patch", "retard", "funed", "micro", "multidose", "dolo", "bacter"]

    private struct Term: Sendable { let name: String; let retained: Bool; let brand: Bool }
    private var terms: [String: Term] = [:]
    private var spellings: [(text: [UInt8], key: String)] = []
    private var longest = 1

    init(entries: [CockpitMedicationCatalog.Entry]) {
        func add(_ key: String, _ name: String, retained: Bool = false, brand: Bool = false) {
            guard !key.isEmpty, terms[key] == nil else { return }
            terms[key] = Term(name: name, retained: retained, brand: brand)
            longest = max(longest, key.split(separator: " ").count)
        }
        func names(_ text: String) -> [String] {
            text.replacingOccurrences(of: "\n", with: " ").components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        for name in names(Self.notified) { add(MedicationName.key(name), name) }
        for name in names(Self.retained) { add(MedicationName.key(name), name.prefix(1).uppercased() + name.dropFirst(), retained: true) }
        let substances = Set(entries.flatMap { MedicationName.tokens($0.name) })
        for entry in entries {
            for brand in entry.brands { add(MedicationName.key(brand), entry.name, brand: true) }
            for word in entry.keys.flatMap(MedicationName.tokens) where word.count > 3 && !substances.contains(word) && !Self.generic.contains(word) {
                add(word, entry.name, brand: true)
            }
        }
        spellings = terms.keys.filter { $0.count >= 7 && !$0.contains(" ") }.sorted().map { (Array($0.utf8), $0) }
    }
    private func terms(in words: [String]) -> [Term] {
        var found: [Term] = []
        for start in words.indices {
            for length in 1...longest where start + length <= words.count {
                if let term = terms[words[start..<start + length].joined(separator: " ")] { found.append(term) }
            }
        }
        return found
    }
    /// Controlled names in a substance of a published table: exact spelling, no brands.
    public func substances(in text: String) -> [String] { unique(terms(in: MedicationName.tokens(text)).filter { !$0.brand }) }
    /// Controlled names in a typed text: substance, brand or something spelled almost like them.
    public func names(in text: String) -> [String] {
        let words = MedicationName.tokens(text)
        var found = terms(in: words)
        for word in words where word.count >= 7 && terms[word] == nil && !Self.distinct.contains(word) {
            let typed = Array(word.utf8)
            for spelling in spellings where spelling.text[0] == typed[0] {
                let term = terms[spelling.key]!
                if MedicationName.distance(typed, spelling.text, limit: min(typed.count, spelling.text.count) >= 9 && !term.brand ? 2 : 1) != nil { found.append(term) }
            }
        }
        return unique(found)
    }
    /// Every controlled component is retained whatever its dose or form (IN 360/2025).
    public func isRetainedOnly(_ substance: String) -> Bool {
        let found = terms(in: MedicationName.tokens(substance)).filter { !$0.brand }
        return !found.isEmpty && found.allSatisfy(\.retained)
    }
    private func unique(_ terms: [Term]) -> [String] {
        var seen: Set<String> = []
        return terms.map(\.name).filter { seen.insert($0).inserted }
    }
}
