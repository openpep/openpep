// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public enum ConsultationTextSection: String, CaseIterable, Identifiable, Sendable {
    case consultation, guidance, prescription, exams, certificate, custom
    public static let documentSections: [Self] = [.guidance, .certificate, .prescription, .exams, .custom]
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .consultation: "Consulta"
        case .guidance: "Orientações"
        case .prescription: "Receita"
        case .exams: "Exames"
        case .custom: "Personalizado"
        case .certificate: "Atestado"
        }
    }
    public var kind: ConsultationFieldKind? {
        switch self {
        case .consultation: nil
        case .guidance: .guidance
        case .prescription: .medication
        case .exams: .exam
        case .custom: .custom
        case .certificate: .certificate
        }
    }
    public var initialTemplate: String {
        switch self {
        case .consultation: "Queixa e evolução:\n\nExame:\n\nConduta:\n"
        case .guidance: "Orientações:\n\nRetorno:\n"
        case .prescription: "Prescrevo:\n\n"
        case .exams: "Solicito:\n\n"
        case .custom: "Texto do documento:\n\n"
        case .certificate: ""
        }
    }
}

/// Plain Markdown/text templates are optional conveniences, never automatically persisted clinical facts.
public struct ConsultationTextTemplate: Sendable {
    public var text: String
    public var title: String = ""

    public static func read(_ content: String, section: ConsultationTextSection) throws -> Self {
        guard content.utf8.count <= 300_000 else { throw ConsultationFieldsError.tooLarge }
        if content.contains(ConsultationFields.start) || content.contains(ConsultationFields.end) {
            let page = try LinearConsultationPage(body: content)
            guard let kind = section.kind, let text = page.text(for: kind) else { throw ConsultationFieldsError.emptyDocument }
            return Self(text: text, title: kind == .custom ? page.customTitle : "")
        }
        if section == .custom, content.hasPrefix("# "), let end = content.firstIndex(of: "\n") {
            return Self(
                text: String(content[content.index(after: end)...]).trimmingCharacters(in: .newlines),
                title: String(content[content.index(content.startIndex, offsetBy: 2)..<end]))
        }
        return Self(text: content)
    }

    public static func requiresReplacement(currentText: String) -> Bool {
        !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var fileText: String { title.isEmpty ? text : "# \(title)\n\n\(text)" }

    public init(text: String, title: String = "") { self.text = text; self.title = title }
}
