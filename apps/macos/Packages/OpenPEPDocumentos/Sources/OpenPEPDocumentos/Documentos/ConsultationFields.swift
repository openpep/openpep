// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

public enum ConsultationFieldKind: String, CaseIterable, Identifiable, Sendable {
    case diagnosis, medication, exam, guidance, custom, certificate
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .diagnosis: "Diagnóstico"
        case .medication: "Medicamento"
        case .exam: "Exame"
        case .guidance: "Orientações"
        case .custom: "Documento personalizado"
        case .certificate: "Atestado"
        }
    }
    public var documentTitle: String {
        switch self {
        case .medication: "Receituário"
        case .exam: "Solicitação de exames"
        case .guidance: "Orientações ao paciente"
        default: label
        }
    }
    public var icon: String {
        switch self {
        case .diagnosis: "stethoscope"
        case .medication: "pills"
        case .exam: "testtube.2"
        case .guidance: "text.bubble"
        case .custom: "doc.text"
        case .certificate: "doc.text.badge.plus"
        }
    }
    public var fields: [ConsultationInputField] {
        switch self {
        case .diagnosis: [.title, .code, .course, .certainty, .detail]
        case .medication: [.title, .dose, .route, .frequency, .duration, .quantity, .detail]
        case .exam: [.title, .code, .detail]
        case .guidance, .custom, .certificate: [.title, .detail]
        }
    }
}

public enum ConsultationInputField: String, CaseIterable, Sendable {
    case title, code, course, certainty, dose, route, frequency, duration, quantity, detail
    public var label: String {
        switch self {
        case .title: "Descrição"
        case .code: "Código"
        case .course: "Curso"
        case .certainty: "Certeza"
        case .dose: "Dose"
        case .route: "Via"
        case .frequency: "Frequência"
        case .duration: "Duração / uso contínuo"
        case .quantity: "Quantidade a dispensar"
        case .detail: "Texto / comentários"
        }
    }
}

public struct ConsultationFieldItem: Identifiable, Sendable {
    public var id = UUID()
    public var kind: ConsultationFieldKind
    public var values: [ConsultationInputField: String] = [:]
    public subscript(_ field: ConsultationInputField) -> String {
        get { values[field] ?? "" }
        set { values[field] = newValue }
    }
    public var isEmpty: Bool { values.values.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

    public init(id: UUID = UUID(), kind: ConsultationFieldKind, values: [ConsultationInputField: String] = [:]) { self.id = id; self.kind = kind; self.values = values }
}

/// A reversible editing convention inside the existing Markdown body, never a second clinical authority.
public struct ConsultationFields: Sendable {
    public static let start = "<!-- openpep:consultation-fields:1 -->"
    public static let end = "<!-- /openpep:consultation-fields -->"
    public var items: [ConsultationFieldItem] = []

    public var markdown: String {
        let records = items.filter { !$0.isEmpty }.map { item in
            "### \(item.kind.label)\n\n" + item.kind.fields.compactMap { field -> String? in
                let value = item[field].replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                guard !value.isEmpty else { return nil }
                return "- \(field.label): " + value.replacingOccurrences(of: "\n", with: "\n    ")
            }.joined(separator: "\n")
        }
        guard !records.isEmpty else { return "" }
        return Self.start + "\n## Campos da consulta\n\n" + records.joined(separator: "\n\n") + "\n" + Self.end
    }

    public init(items: [ConsultationFieldItem] = []) { self.items = items }

    public static func read(from body: String) throws -> ConsultationFields {
        guard body.contains(start) || body.contains(end) else { return ConsultationFields() }
        let range = try blockRange(in: body)
        let block = String(body[range])
        let prefix = start + "\n## Campos da consulta\n\n"
        guard block.hasPrefix(prefix) else { throw ConsultationFieldsError.ambiguous }
        let content = String(block.dropFirst(prefix.count).dropLast(("\n" + end).count))
        var result = ConsultationFields()
        var current: ConsultationFieldItem?
        var lastField: ConsultationInputField?
        for line in content.components(separatedBy: "\n") {
            if line.hasPrefix("### ") {
                if let current { result.items.append(current) }
                guard let kind = ConsultationFieldKind.allCases.first(where: { line == "### " + $0.label }) else {
                    throw ConsultationFieldsError.ambiguous
                }
                current = ConsultationFieldItem(kind: kind)
                lastField = nil
            } else if line.hasPrefix("    "), let field = lastField {
                current?[field] += "\n" + String(line.dropFirst(4))
            } else if line.hasPrefix("- "), let kind = current?.kind,
                      let field = kind.fields.first(where: { line.hasPrefix("- \($0.label): ") }) {
                guard current?.values[field] == nil else { throw ConsultationFieldsError.ambiguous }
                current?[field] = String(line.dropFirst(("- \(field.label): ").count))
                lastField = field
            } else if !line.isEmpty {
                throw ConsultationFieldsError.ambiguous
            }
        }
        if let current { result.items.append(current) }
        guard result.markdown == block else { throw ConsultationFieldsError.ambiguous }
        return result
    }

    public func replacing(in body: String) throws -> String {
        let output = markdown
        guard !output.dropFirst(Self.start.count).contains(Self.start),
              output.components(separatedBy: Self.end).count <= 2 else { throw ConsultationFieldsError.ambiguous }
        if body.contains(Self.start) || body.contains(Self.end) {
            _ = try Self.read(from: body)
            return body.replacingCharacters(in: try Self.blockRange(in: body), with: output)
        }
        return output.isEmpty ? body : body + (body.isEmpty ? "" : "\n\n") + output + "\n"
    }

    public static func blockRange(in body: String) throws -> Range<String.Index> {
        guard body.components(separatedBy: start).count == 2,
              body.components(separatedBy: end).count == 2,
              let first = body.range(of: start), let last = body.range(of: end),
              first.upperBound < last.lowerBound else { throw ConsultationFieldsError.ambiguous }
        return first.lowerBound..<last.upperBound
    }

    public func documentText(for kind: ConsultationFieldKind) throws -> String {
        guard kind != .diagnosis else { throw ConsultationFieldsError.emptyDocument }
        let selected = items.filter { $0.kind == kind && !$0.isEmpty }
        guard !selected.isEmpty else { throw ConsultationFieldsError.emptyDocument }
        return selected.enumerated().map { index, item in
            (["\(index + 1). \(item[.title])"] + kind.fields.filter { $0 != .title }.compactMap { field in
                item[field].isEmpty ? nil : (field == .detail ? item[field] : "\(field.label): \(item[field])")
            }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

/// Projects the existing body into linear text areas. Legacy structured items stay intact until that area is edited.
public struct LinearConsultationPage: Sendable {
    public let body: String
    public let fields: ConsultationFields

    public init(body: String) throws {
        self.body = body
        fields = try ConsultationFields.read(from: body)
    }

    public var consultation: String {
        guard let range = try? ConsultationFields.blockRange(in: body) else { return body }
        var before = String(body[..<range.lowerBound])
        var after = String(body[range.upperBound...])
        // Remove only the separator added by the writer, never the physician's trailing newlines.
        if before.hasSuffix("\n\n") { before.removeLast(2) }
        if after.hasPrefix("\n") { after.removeFirst() }
        return before + after
    }

    public func text(for kind: ConsultationFieldKind) -> String? {
        let items = fields.items.filter { $0.kind == kind && !$0.isEmpty }
        guard !items.isEmpty else { return nil }
        if items.count == 1, let item = items.first,
           item.values.filter({ !$0.value.isEmpty }).keys.allSatisfy({ $0 == .detail || (kind == .custom && $0 == .title) }) {
            return item[.detail]
        }
        return items.map { item in
            kind.fields.compactMap { field in
                let value = item[field]
                guard !value.isEmpty else { return nil }
                return field == .title || field == .detail ? value : "\(field.label): \(value)"
            }.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    public var customTitle: String {
        let items = fields.items.filter { $0.kind == .custom }
        return items.count == 1 ? items[0][.title] : ""
    }

    public func replacingConsultation(with text: String) throws -> String {
        // Reject reserved markers typed into a free area instead of absorbing them into another area.
        try Self.requirePlainArea(text)
        return try fields.replacing(in: text)
    }

    public func replacing(_ kind: ConsultationFieldKind, text: String, title: String = "") throws -> String {
        try Self.requirePlainArea(text)
        try Self.requirePlainArea(title)
        var updated = fields
        let insertion = updated.items.firstIndex { $0.kind == kind } ?? updated.items.count
        updated.items.removeAll { $0.kind == kind }
        if !text.isEmpty || !title.isEmpty {
            var item = ConsultationFieldItem(kind: kind)
            item[.detail] = text
            if kind == .custom { item[.title] = title }
            updated.items.insert(item, at: min(insertion, updated.items.count))
        }
        return try updated.replacing(in: body)
    }

    private static func requirePlainArea(_ text: String) throws {
        guard !text.contains(ConsultationFields.start), !text.contains(ConsultationFields.end) else {
            throw ConsultationFieldsError.ambiguous
        }
    }
}
