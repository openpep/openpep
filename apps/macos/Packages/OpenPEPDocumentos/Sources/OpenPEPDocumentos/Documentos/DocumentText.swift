// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public enum ConsultationFieldsError: LocalizedError {
    case ambiguous, invalidCatalog, emptyDocument, tooLarge
    public var errorDescription: String? {
        switch self {
        case .ambiguous: "Os campos foram modificados no texto livre e não podem ser interpretados sem perda. Revise o bloco na nota; o original foi preservado."
        case .invalidCatalog: "Use um arquivo UTF-8 TSV com duas colunas: código CID-10 e descrição, separados por tabulação. Códigos repetidos ou inválidos não são aceitos."
        case .emptyDocument: "Preencha o conteúdo antes de preparar o documento."
        case .tooLarge: "O conteúdo excede o limite desta prévia. Divida-o em documentos menores."
        }
    }
}

/// An explicit page boundary inside the existing editable Markdown, preserved by old readers.
public enum DocumentPages {
    public static let separator = "\n\n<!-- openpep:page-break -->\n\n"
    public static func split(_ text: String) -> [String] { text.components(separatedBy: separator) }
    public static func joining(_ pages: [String]) -> String { pages.joined(separator: separator) }
}

public struct PrescriptionPage: Sendable {
    public struct Medication: Identifiable, Sendable {
        public var id = UUID()
        public var name: String
        public var dosage: String
        public var metadata: MedicationCatalogMetadata? = nil

        public init(id: UUID = UUID(), name: String, dosage: String, metadata: MedicationCatalogMetadata? = nil) { self.id = id; self.name = name; self.dosage = dosage; self.metadata = metadata }
    }
    public var special = false
    public var compounded = false
    public var medications: [Medication] = []
    public var freeText = ""
    public var legacy = false

    public init(text: String) {
        guard !text.isEmpty else { return }
        let lines = text.components(separatedBy: "\n\n")
        guard let header = lines.first,
              ["## Receita simples", "## Receita especial", "## Receita simples · Manipulado", "## Receita especial · Manipulado"].contains(header) else {
            legacy = true; freeText = text; return
        }
        special = header.contains("especial")
        compounded = header.contains("Manipulado")
        let content = lines.dropFirst().joined(separator: "\n\n")
        if compounded { freeText = content; return }
        if content.isEmpty { return }
        guard content.hasPrefix("### ") else { legacy = true; freeText = text; return }
        for block in content.dropFirst(4).components(separatedBy: "\n\n### ") {
            let pieces = block.components(separatedBy: "\n")
            let metadata = pieces.count > 1 ? MedicationCatalogMetadata.read(pieces[1]) : nil
            medications.append(.init(name: pieces[0], dosage: pieces.dropFirst(metadata == nil ? 1 : 2).joined(separator: "\n"), metadata: metadata))
        }
        if self.text.trimmingCharacters(in: .newlines) != text.trimmingCharacters(in: .newlines) { legacy = true; freeText = text; medications = [] }
    }
    public var text: String {
        if legacy { return freeText }
        let content = compounded ? freeText : medications.map { "### \($0.name)\n" + ($0.metadata.map { $0.markdown + "\n" } ?? "") + $0.dosage }.joined(separator: "\n\n")
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        return "## Receita \(special ? "especial" : "simples")\(compounded ? " · Manipulado" : "")\n\n" + content
    }
}

/// Marks the prescription list kept inside the editable text. A plain renderer refuses text that carries it.
public enum PrescriptionDraftMarker {
    public static let text = "<!-- openpep:prescription-v1 "
}
