// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit

/// Hands signed PDFs to the person's e-mail or WhatsApp. Nothing is sent here: the person sends it in that app.
@MainActor public enum DocumentHandoff {
    /// Opens the chosen app. The returned mail service must be kept until the compose window opened.
    public static func open(_ choice: DeliveryChoice, among contacts: [DeliveryContact], files: [URL], subject: String) throws -> NSSharingService? {
        let destination = choice.destination(among: contacts)
        if choice.channel == .email { return try email(to: destination, files: files, message: choice.message, subject: subject) }
        try whatsApp(to: destination, files: files, message: choice.message)
        return nil
    }
    /// The archived PDFs themselves, without rendering a second copy.
    public static func attachmentItems(files: [URL], message: String) throws -> [Any] {
        guard !files.isEmpty else { throw CockpitError.message("Nenhum PDF foi selecionado.") }
        for file in files {
            guard file.isFileURL, file.pathExtension.lowercased() == "pdf",
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CockpitError.message("O anexo selecionado não é um arquivo PDF local.")
            }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            guard try handle.read(upToCount: 5) == Data("%PDF-".utf8) else {
                throw CockpitError.message("Não foi possível conferir o PDF antes de preparar o envio.")
            }
        }
        return [message] + files.map { $0 as Any }
    }
    /// The returned service must be kept until the compose window opened. Without a destination, the person picks it there.
    public static func email(to destination: String?, files: [URL], message: String, subject: String) throws -> NSSharingService {
        let items = try attachmentItems(files: files, message: message)
        guard let service = NSSharingService(named: .composeEmail) else { throw CockpitError.message("Nenhum aplicativo de e-mail disponível.") }
        service.recipients = destination.map { [$0] } ?? []
        service.subject = subject
        guard service.canPerform(withItems: items) else { throw CockpitError.message("Não foi possível preparar os anexos no e-mail.") }
        service.perform(withItems: items)
        return service
    }
    /// WhatsApp with the message, and the files shown in the Finder to attach.
    public static func whatsApp(to destination: String?, files: [URL], message: String) throws {
        _ = try attachmentItems(files: files, message: message)
        guard let target = whatsAppURL(to: destination, message: message), NSWorkspace.shared.open(target) else {
            throw CockpitError.message("Não foi possível abrir o WhatsApp.")
        }
        NSWorkspace.shared.activateFileViewerSelecting(files)
    }
    /// WhatsApp Web on the phone's chat with the message (ContactDestination.whatsApp); without a phone, wa.me lets the person choose the chat.
    public nonisolated static func whatsAppURL(to destination: String?, message: String) -> URL? {
        // Without the country code the chat could be somebody else's.
        if let destination, !destination.hasPrefix("+") { return nil }
        var url = URLComponents(string: destination == nil ? "https://wa.me/" : "https://web.whatsapp.com/send")!
        url.queryItems = (destination.map { [URLQueryItem(name: "phone", value: String($0.dropFirst()))] } ?? [])
            + [URLQueryItem(name: "text", value: message)]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url
    }
}
