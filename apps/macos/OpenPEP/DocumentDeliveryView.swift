// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import OpenPEPDocumentos

struct DocumentDelivery: Identifiable {
    let id = UUID()
    let files: [URL]
}

/// The module's sheet for documents of the record: only a contact in the patient's registry can receive them.
struct DocumentDeliveryView: View {
    let files: [URL]
    let patient: PatientSummary?
    let onClose: () -> Void
    let onCompleted: () -> Void
    var body: some View {
        DocumentDeliverySheet(patientName: patient?.displayName, documents: "\(files.count) arquivo(s)", contacts: Self.contacts(of: patient),
            requiresContact: true, files: { files }, onClose: onClose, onCompleted: onCompleted)
    }
    static func contacts(of patient: PatientSummary?) -> [DeliveryContact] {
        guard let patient else { return [] }
        return ConsultationInvitation.emailContacts(for: patient).map { DeliveryContact(channel: .email, label: $0.displayValue, destination: $0.destination) }
            + WhatsAppShare.contacts(for: patient).map { DeliveryContact(channel: .whatsApp, label: $0.displayValue, destination: $0.destination) }
    }
}
