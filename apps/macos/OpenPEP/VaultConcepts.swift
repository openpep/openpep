// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

/// The kinds of fact that get a page in the vault-level wiki; the folder name is the same one the
/// patient wiki uses for its pages, when it has one.
enum VaultConceptKind: String, CaseIterable, Codable, Sendable {
    case problems = "problemas"
    case allergies = "alergias"
    case medications = "medicamentos"
    case procedures = "procedimentos"

    init?(_ kind: PatientWikiFactKind) {
        switch kind {
        case .problem: self = .problems
        case .allergy: self = .allergies
        case .medication: self = .medications
        case .procedure: self = .procedures
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .problems: "Problemas"
        case .allergies: "Alergias"
        case .medications: "Medicamentos"
        case .procedures: "Procedimentos"
        }
    }
}

/// A concept is a kind plus a SNOMED CT code when the fact has one (exact or decision coding),
/// else a kind plus the normalized label. The page path is derived from it.
struct VaultConceptKey: Hashable, Sendable {
    let kind: VaultConceptKind
    let code: String?
    let slug: String

    /// Relative to wiki/conceitos/.
    var path: String { kind.rawValue + "/" + (code.map { "snomed-" + $0 } ?? slug) + ".md" }

    init?(_ fact: PatientWikiFact) {
        guard let kind = VaultConceptKind(fact.draft.kind) else { return nil }
        self.kind = kind
        if let coding = fact.terminology, coding.system == PatientIPSTerminology.system,
           coding.code.range(of: "^[0-9]{6,18}$", options: .regularExpression) != nil {
            code = coding.code
            slug = "snomed-" + coding.code
        } else {
            guard let slug = Self.slug(fact.draft.label) else { return nil }
            code = nil
            self.slug = slug
        }
    }

    /// Lowercase ASCII words joined by hyphens, as in patient page paths; nil when nothing remains.
    /// A label that would read as a code page gets a suffix, so it never takes a coded concept's path.
    static func slug(_ label: String) -> String? {
        var result = ""
        var pendingHyphen = false
        for scalar in PatientSearch.normalize(label).lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                if pendingHyphen && !result.isEmpty { result.append("-") }
                result.unicodeScalars.append(scalar)
                pendingHyphen = false
            } else {
                pendingHyphen = true
            }
        }
        if result.count > 96 {
            result = String(result.prefix(96))
            while result.hasSuffix("-") { result.removeLast() }
        }
        guard !result.isEmpty else { return nil }
        if result.range(of: "^snomed-[0-9]+$", options: .regularExpression) != nil { result += "-rotulo" }
        return result
    }
}

/// One patient's wiki as the concept pages see it: page titles and the facts that count.
struct VaultConceptPatient: Sendable {
    let patientID: String
    let name: String
    /// Every page of the current wiki, summary.md included, by path.
    let pages: [String: String]
    /// Facts of the current wiki that were not rejected, superseded or refuted.
    let facts: [PatientWikiFact]
}

struct VaultConceptBacklink: Codable, Equatable, Sendable {
    let patientID: String
    /// The patient's wiki page that best matches the concept, relative to that wiki.
    let page: String
    let labels: [String]
    /// The latest fact date (yyyy-MM-dd), when any fact has one.
    let latestDate: String?

    enum CodingKeys: String, CodingKey {
        case patientID = "patient_id"
        case page, labels
        case latestDate = "latest_date"
    }
}

struct VaultConceptCoding: Codable, Equatable, Sendable {
    let system: String
    let version: String
    let code: String
    let display: String
}

/// Front matter of a concept page. The backlinks are computed by code, never by a model; the
/// optional synthesis is model text the professional asked for, kept apart with what it read.
struct VaultConceptHeader: Codable, Equatable, Sendable {
    var schema = VaultConceptBuilder.pageSchema
    let kind: VaultConceptKind
    let title: String
    let coding: VaultConceptCoding?
    let backlinks: [VaultConceptBacklink]
    var synthesis: VaultConceptSynthesis? = nil
}

/// A patient page read by a synthesis: its label in the text, where it is and the SHA-256 of its file.
struct VaultConceptSynthesisSource: Codable, Equatable, Sendable {
    let label: String
    let patientID: String
    let page: String
    let sha256: String

    enum CodingKeys: String, CodingKey {
        case label, page, sha256
        case patientID = "patient_id"
    }
}

/// Model text about a concept across the linked patients, written only when the professional asks.
struct VaultConceptSynthesis: Codable, Equatable, Sendable {
    let text: String
    let model: String
    let promptVersion: String
    let generatedAt: String
    let sources: [VaultConceptSynthesisSource]

    enum CodingKeys: String, CodingKey {
        case text, model, sources
        case promptVersion = "prompt_version"
        case generatedAt = "generated_at"
    }
}

struct VaultConceptIndexEntry: Codable, Equatable, Sendable {
    let kind: VaultConceptKind
    let path: String
    let title: String
    let patients: Int
}

struct VaultConceptIndexHeader: Codable, Equatable, Sendable {
    var schema = VaultConceptBuilder.indexSchema
    let concepts: [VaultConceptIndexEntry]
}

/// Builds wiki/conceitos/ from the patient wikis. Same input, same bytes: every list is sorted by
/// plain string order and nothing depends on the clock or the locale.
enum VaultConceptBuilder {
    static let pageSchema = "openpep/vault-concept@1"
    static let indexSchema = "openpep/vault-concepts-index@1"
    static let index = "index.md"

    /// The facts of one wiki that count for concepts: every proposal of the current generation the
    /// professional did not reject or replace, except findings the source itself refutes.
    static func facts(of summary: PatientWikiSummary, reviews: PatientWikiReviews) -> [PatientWikiFact] {
        let superseded = reviews.supersededIDs
        return summary.proposals.filter { fact in
            VaultConceptKind(fact.draft.kind) != nil && fact.draft.certainty != "refuted"
                && !superseded.contains(fact.id) && reviews.decision(for: fact) != .rejected
        }
    }

    /// Files relative to wiki/conceitos/. Empty when no patient has a multi-page wiki. A synthesis
    /// already on a concept page is carried over while the concept exists.
    static func build(_ patients: [VaultConceptPatient],
                      syntheses: [String: VaultConceptSynthesis] = [:]) -> [String: Data] {
        guard !patients.isEmpty else { return [:] }
        var grouped: [VaultConceptKey: [(patient: VaultConceptPatient, fact: PatientWikiFact)]] = [:]
        for patient in patients {
            for fact in patient.facts {
                guard let key = VaultConceptKey(fact) else { continue }
                grouped[key, default: []].append((patient, fact))
            }
        }
        var files: [String: Data] = [:]
        var entries: [VaultConceptIndexEntry] = []
        let names = names(patients)
        for (key, members) in grouped {
            var header = header(for: key, members: members)
            header.synthesis = syntheses[key.path]
            files[key.path] = encode(header, markdown: markdown(header, names: names))
            entries.append(VaultConceptIndexEntry(kind: key.kind, path: key.path, title: header.title,
                                                  patients: header.backlinks.count))
        }
        entries.sort { (sortKey($0.title), $0.title, $0.path) < (sortKey($1.title), $1.title, $1.path) }
        let indexHeader = VaultConceptIndexHeader(concepts: entries)
        files[index] = encode(indexHeader, markdown: indexMarkdown(entries))
        return files
    }

    private static func header(for key: VaultConceptKey,
                               members: [(patient: VaultConceptPatient, fact: PatientWikiFact)]) -> VaultConceptHeader {
        let labels = members.map { clean($0.fact.draft.label) }
        var counts: [String: Int] = [:]
        for label in labels { counts[label, default: 0] += 1 }
        let frequent = counts.sorted {
            $0.value != $1.value ? $0.value > $1.value : (sortKey($0.key), $0.key) < (sortKey($1.key), $1.key)
        }.first?.key ?? key.slug
        let coding = key.code == nil ? nil : members.compactMap(\.fact.terminology)
            .map { VaultConceptCoding(system: $0.system, version: $0.version, code: $0.code, display: clean($0.display)) }
            .min { ($0.version, $0.display) < ($1.version, $1.display) }
        let byPatient = Dictionary(grouping: members, by: \.patient.patientID)
        let backlinks = byPatient.keys.sorted().compactMap { patientID -> VaultConceptBacklink? in
            guard let group = byPatient[patientID], let patient = group.first?.patient else { return nil }
            let labels = Array(Set(group.map { clean($0.fact.draft.label) })).sorted()
            let dates = group.map(\.fact.draft.date).filter { !$0.isEmpty }
            return VaultConceptBacklink(patientID: patientID, page: page(for: key.kind, labels: labels, in: patient.pages),
                                        labels: labels, latestDate: dates.max())
        }
        // The title is the doctors' own label; the SNOMED CT display stays in the coding.
        return VaultConceptHeader(kind: key.kind, title: frequent, coding: coding, backlinks: backlinks)
    }

    /// The patient page about the concept: a page named after a label, first in the folder of the
    /// kind, then a page titled with a label; summary.md when none matches.
    static func page(for kind: VaultConceptKind, labels: [String], in pages: [String: String]) -> String {
        let candidates = pages.keys.filter {
            $0 != PatientWikiPagePath.index && $0 != PatientWikiPagePath.summary
        }.sorted { ($0.hasPrefix(kind.rawValue + "/") ? 0 : 1, $0) < ($1.hasPrefix(kind.rawValue + "/") ? 0 : 1, $1) }
        let slugs = Set(labels.compactMap(VaultConceptKey.slug))
        if let match = candidates.first(where: {
            slugs.contains(String(($0.split(separator: "/").last ?? "").dropLast(3)))
        }) { return match }
        let normalized = Set(labels.map(PatientSearch.normalize))
        if let match = candidates.first(where: { normalized.contains(PatientSearch.normalize(pages[$0] ?? "")) }) {
            return match
        }
        return PatientWikiPagePath.summary
    }

    private static func names(_ patients: [VaultConceptPatient]) -> [String: String] {
        Dictionary(patients.map { ($0.patientID, clean($0.name)) }, uniquingKeysWith: { first, _ in first })
    }

    static func markdown(_ header: VaultConceptHeader, names: [String: String]) -> String {
        var lines = ["# \(linkText(header.title))", "", "- Tipo: \(header.kind.title)"]
        if let coding = header.coding {
            lines.append("- SNOMED CT \(coding.code) · \(coding.display) · \(coding.system) · \(coding.version)")
        } else {
            lines.append("- Sem código SNOMED CT: agrupado pelo rótulo normalizado.")
        }
        lines += ["", "## Pacientes", "",
                  "Lista calculada pelo aplicativo a partir das wikis dos pacientes; a IA não escreve esta seção.", ""]
        let sorted = header.backlinks.sorted {
            let left = names[$0.patientID] ?? $0.patientID, right = names[$1.patientID] ?? $1.patientID
            return (sortKey(left), left, $0.patientID) < (sortKey(right), right, $1.patientID)
        }
        for link in sorted {
            let name = names[link.patientID] ?? link.patientID
            lines.append("- [\(linkText(name))](\(patientLink(link))) · rótulos: "
                + link.labels.map(linkText).joined(separator: "; ")
                + " · última data: \(link.latestDate.map(displayDate) ?? "não informada")")
        }
        if let synthesis = header.synthesis {
            lines += ["", "## Síntese da IA", "",
                      "Escrita pela IA a pedido do profissional, a partir das páginas dos pacientes listadas abaixo; "
                        + "o aplicativo não a revisa. A lista de pacientes acima é calculada pelo código.", "",
                      "- Modelo: \(clean(synthesis.model)) · prompt \(clean(synthesis.promptVersion))"
                        + " · \(clean(synthesis.generatedAt))", ""]
            lines += sanitizedSynthesis(synthesis.text).components(separatedBy: "\n")
            lines += ["", "Páginas lidas:"]
            lines += synthesis.sources.map { source in
                let name = names[source.patientID] ?? source.patientID
                return "- \(source.label) · [\(linkText(name))](../../../patients/\(source.patientID)/wiki/\(source.page))"
                    + " · sha256 \(source.sha256)"
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The synthesis as plain paragraphs and lists: no headings, so it never reads as a section the
    /// app wrote; no control characters; at most one blank line in a row.
    static func sanitizedSynthesis(_ text: String) -> String {
        var lines: [String] = []
        let normalized = text.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        for raw in normalized.components(separatedBy: "\n") {
            var line = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
                !CharacterSet.controlCharacters.contains($0) || $0 == "\t"
            })).trimmingCharacters(in: .whitespaces)
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty && (lines.last?.isEmpty ?? true) { continue }
            lines.append(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// From wiki/conceitos/<kind>/<page>.md to patients/<id>/wiki/<page>.
    static func patientLink(_ link: VaultConceptBacklink) -> String {
        "../../../patients/\(link.patientID)/wiki/\(link.page)"
    }

    private static func indexMarkdown(_ entries: [VaultConceptIndexEntry]) -> String {
        var lines = ["# Conceitos", "",
                     "Páginas calculadas pelo aplicativo a partir das wikis dos pacientes: cada conceito lista os "
                        + "pacientes cujas wikis o mencionam. A IA não escreve estas listas."]
        if entries.isEmpty { lines += ["", "Nenhum conceito nas wikis atuais."] }
        for kind in VaultConceptKind.allCases {
            let ofKind = entries.filter { $0.kind == kind }
            guard !ofKind.isEmpty else { continue }
            lines += ["", "## \(kind.title)", ""]
            lines += ofKind.map {
                "- [\(linkText($0.title))](\($0.path)) · \($0.patients) \($0.patients == 1 ? "paciente" : "pacientes")"
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func displayDate(_ date: String) -> String {
        let parts = date.split(separator: "-")
        guard parts.count == 3 else { return date }
        return "\(parts[2])/\(parts[1])/\(parts[0])"
    }

    private static func encode<Header: Encodable>(_ header: Header, markdown: String) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let metadata = (try? encoder.encode(header)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return Data(("---\n" + metadata + "\n---\n" + markdown).precomposedStringWithCanonicalMapping.utf8)
    }

    /// One line of plain text: labels and names can carry line breaks or control characters.
    static func clean(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }
            .joined().split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    private static func linkText(_ value: String) -> String {
        value.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
    }

    private static func sortKey(_ value: String) -> String { PatientSearch.normalize(value).lowercased() }

    /// Splits a page or the index into its JSON front matter and Markdown.
    static func decode<Header: Decodable>(_ type: Header.Type, from data: Data) -> (header: Header, markdown: String)? {
        guard data.count <= 2 * 1_048_576, let text = String(data: data, encoding: .utf8), text.hasPrefix("---\n") else {
            return nil
        }
        let start = text.index(text.startIndex, offsetBy: 4)
        guard let separator = text.range(of: "\n---\n", range: start..<text.endIndex),
              let header = try? JSONDecoder().decode(type, from: Data(text[start..<separator.lowerBound].utf8)) else {
            return nil
        }
        return (header, String(text[separator.upperBound...]))
    }
}
