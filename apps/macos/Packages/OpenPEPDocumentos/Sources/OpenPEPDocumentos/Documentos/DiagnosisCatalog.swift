// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public struct LocalDiagnosisCatalog: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let code: String
        public let title: String
        public let searchText: String
        public init(code: String, title: String) {
            self.code = code; self.title = title
            searchText = PatientSearch.normalize(code.replacingOccurrences(of: ".", with: "") + " " + title)
        }
        public var id: String { code }
    }
    public let entries: [Entry]
    public init(tsv: String) throws {
        guard tsv.utf8.count <= 8_000_000 else { throw ConsultationFieldsError.invalidCatalog }
        var entries: [Entry] = []
        var seen = Set<String>()
        for line in tsv.components(separatedBy: .newlines) where !line.isEmpty {
            let columns = line.components(separatedBy: "\t")
            guard columns.count == 2 else { throw ConsultationFieldsError.invalidCatalog }
            let code = columns[0].trimmingCharacters(in: .whitespaces).uppercased()
            let title = columns[1].trimmingCharacters(in: .whitespaces)
            guard code.range(of: "^[A-Z][0-9]{2}(\\.?[0-9])?$", options: .regularExpression) != nil,
                  !title.isEmpty, title.count <= 500,
                  seen.insert(code.replacingOccurrences(of: ".", with: "")).inserted else {
                throw ConsultationFieldsError.invalidCatalog
            }
            entries.append(Entry(code: code, title: title))
        }
        guard !entries.isEmpty else { throw ConsultationFieldsError.invalidCatalog }
        self.entries = entries
    }
    /// The Ministry list with each cut title replaced by the full DATASUS title it begins.
    public init(ministry: BRTerminology, completingTitlesFrom datasus: LocalDiagnosisCatalog) throws {
        let full = Dictionary(datasus.entries.map { ($0.code, $0.title) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        entries = try ministry.concepts.map { concept in
            let code = concept.code.uppercased()
            guard code.range(of: "^[A-Z][0-9]{2}(\\.[0-9])?$", options: .regularExpression) != nil,
                  seen.insert(code.replacingOccurrences(of: ".", with: "")).inserted else {
                throw ConsultationFieldsError.invalidCatalog
            }
            let title = full[code].flatMap { $0.hasPrefix(concept.display) ? $0 : nil } ?? concept.display
            return Entry(code: code, title: title)
        }
        guard !entries.isEmpty else { throw ConsultationFieldsError.invalidCatalog }
    }
    public func search(_ query: String) -> [Entry] {
        let terms = PatientSearch.normalize(query.replacingOccurrences(of: ".", with: "")).split(separator: " ")
        guard !terms.isEmpty else { return [] }
        return Array(entries.filter { entry in
            let text = entry.searchText
            return terms.allSatisfy { text.contains($0) }
        }.prefix(20))
    }
}

/// CID-10 from the Ministry of Health list (BRCID10), which adds the COVID-19 and Zika codes to the
/// DATASUS V2008 edition. The server cuts titles at 128 characters; those titles are completed from the
/// DATASUS catalog when it holds the same title in full.
public enum BundledDiagnosisCatalog {
    public static let result: Result<LocalDiagnosisCatalog, Error> = Result {
        guard let url = DocumentResources.bundle.url(forResource: "cid10-br-2008", withExtension: "tsv", subdirectory: "CID10") else {
            throw ConsultationFieldsError.invalidCatalog
        }
        guard let ministry = DocumentResources.bundle.url(forResource: "BRCID10", withExtension: "tsv", subdirectory: "CID10") else {
            throw ConsultationFieldsError.invalidCatalog
        }
        let datasus = try LocalDiagnosisCatalog(tsv: String(contentsOf: url, encoding: .utf8))
        return try LocalDiagnosisCatalog(ministry: BRTerminology(tsv: String(contentsOf: ministry, encoding: .utf8)), completingTitlesFrom: datasus)
    }
    public static func normalizedCode(_ code: String) -> String {
        code.uppercased().replacingOccurrences(of: ".", with: "").trimmingCharacters(in: .whitespaces)
    }
    public static let codes: Set<String> = Set((try? result.get().entries.map { normalizedCode($0.code) }) ?? [])
}
