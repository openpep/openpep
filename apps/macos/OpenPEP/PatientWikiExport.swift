// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import OpenPEPDocumentos

struct PatientWikiExport {
    static let ipsProfile = "http://hl7.org/fhir/uv/ips/StructureDefinition/"
    static let absent: [[String: String]] = [[
        "url": "http://hl7.org/fhir/StructureDefinition/data-absent-reason", "valueCode": "unknown"
    ]]

    static func okf(summary: PatientWikiSummary, context: PatientWikiContext) throws -> [String: Data] {
        guard summary.sourceFingerprint == context.fingerprint else { throw PatientAIIssue.changed }
        var files: [String: Data] = [:]
        var sources: [[String: String]] = []
        // The export carries summary.md alone: links to the other wiki pages keep only their text.
        var markdown = PatientWikiMarkdown.plainLinks(summary.markdown)
        for (index, source) in summary.sources.enumerated() {
            guard let entry = context.entries.first(where: {
                $0.id == source.id && $0.source == source.path && PatientAIContext.digest(Data($0.text.utf8)) == source.sha256
            }) else { throw PatientAIIssue.changed }
            let path = "references/source-\(index + 1).md"
            sources.append(["id": source.id, "resource": path, "title": entry.title])
            markdown = markdown.replacingOccurrences(of: "[F\(index + 1)]", with: "[^\(source.id)]")
            markdown += "\n[^\(source.id)]: [\(escapeLinkText(entry.title))](\(path))\n"
            let fence = String(repeating: "`", count: max(3, (entry.text.components(separatedBy: CharacterSet(charactersIn: "`").inverted).map(\.count).max() ?? 0) + 1))
            files[path] = try page(metadata: ["type": "Clinical Source", "title": entry.title,
                "x_openpep": ["source_id": source.id, "extracted_text_sha256": source.sha256,
                              "source_recorded_at": entry.timestamp]],
                body: "# Fonte textual\n\n" + fence + "text\n" + entry.text + "\n" + fence + "\n")
        }
        files["summary.md"] = try page(metadata: [
            "type": "Patient Summary", "title": "Resumo do paciente",
            "description": summary.overview ?? "Interpretação longitudinal de IA.",
            "sources": sources,
            "generated": ["by": "openpep/" + summary.model, "at": summary.generatedAt],
            "x_openpep": ["patient_id": context.patient.patientID, "review_state": "unverified",
                          "source_fingerprint": summary.sourceFingerprint,
                          "omitted_fact_count": summary.omittedFactCount,
                          "coverage": summary.exclusions?.description ?? "Cobertura não registrada nesta versão."]
        ], body: markdown)
        let omission = summary.omittedFactCount > 0
            ? "\n* Dados não incluídos no IPS: \(summary.omittedFactCount). As fontes permanecem separadas deste recorte.\n"
            : ""
        files["index.md"] = Data(("---\n{\"okf_version\":\"0.2\"}\n---\n# Paciente\n\n"
            + "* [Resumo](summary.md) - Interpretação de IA com fontes.\n"
            + "* [Fontes](references/) - Textos usados na geração.\n"
            + omission).utf8)
        files["references/index.md"] = Data(("# Fontes\n\n" + summary.sources.enumerated().map {
            "* [Fonte \($0.offset + 1)](source-\($0.offset + 1).md) - Texto identificado."
        }.joined(separator: "\n") + "\n").utf8)
        return files
    }

    /// IPS 2.0.1 sections by LOINC, in document order. The first three are required.
    static let ipsSections: [(key: String, loinc: String, title: String)] = [
        ("problems", "11450-4", "Problemas em acompanhamento"),
        ("allergies", "48765-2", "Alergias e intolerâncias"),
        ("medications", "10160-0", "Medicamentos"),
        ("past", "11348-0", "Problemas anteriores"),
        ("vitals", "8716-3", "Sinais vitais"),
        ("results", "30954-2", "Exames e rastreamentos"),
        ("procedures", "47519-4", "Procedimentos e cirurgias"),
        ("immunizations", "11369-6", "Imunizações"),
        ("social", "29762-2", "História social e estilo de vida")
    ]
    static let requiredIPSSections: Set<String> = ["11450-4", "48765-2", "10160-0"]

    /// What a publication includes: the latest review accepted the fact, its evidence still
    /// matches the sources, and no complementary note in force retired it. Given the wiki summary,
    /// only what the IPS shows now is included, so an acceptance the wiki dropped is not published.
    static func publishableFacts(context: PatientWikiContext, reviews: PatientWikiReviews,
                                 summary: PatientWikiSummary? = nil) -> [PatientWikiFact] {
        let current = summary.map { Set(reviews.current(for: $0, in: context).map(\.id)) }
        return reviews.accepted(in: context).filter {
            ComplementaryNotes.retirementNote(for: $0, in: context.patient.complementaryNotes) == nil
                && current?.contains($0.id) != false
        }
    }

    /// The IPS as the current wiki proposes it, built in memory and never stored. Items keep their
    /// review notes; nothing here is approved, and divergent items are shown as the latest one.
    static func ipsPreview(context: PatientWikiContext, reviews: PatientWikiReviews,
                           summary: PatientWikiSummary, date: Date = Date()) throws -> Data {
        var preview = reviews
        let stamp = ISO8601DateFormatter().string(from: date)
        for fact in reviews.exportable(for: summary, in: context) where reviews.decision(for: fact) != .accepted {
            preview.records.append(PatientWikiReview(fact: fact, decision: .accepted, reviewer: previewAuthor,
                reviewedAt: stamp, note: reviews.latestReview(for: fact)?.note))
        }
        return try ipsDocument(context: context, reviews: preview, author: previewAuthor, timestamp: stamp,
                               version: 1, previousCompositionIdentifier: nil, summary: summary,
                               allowingConflicts: true).data
    }

    static let previewAuthor = "Proposta da wiki, não aprovada"

    static func ips(context: PatientWikiContext, reviews: PatientWikiReviews, author: String,
                    date: Date = Date()) throws -> Data {
        try ipsDocument(context: context, reviews: reviews, author: author,
                        timestamp: ISO8601DateFormatter().string(from: date), version: 1,
                        previousCompositionIdentifier: nil).data
    }

    /// Deterministic mapping of the accepted facts: the same input yields the same bytes. Identifiers
    /// derive from the patient, the version and the fact; no model call or code inference happens here,
    /// and each coding is exactly the one stored on the accepted review.
    static func ipsDocument(context: PatientWikiContext, reviews: PatientWikiReviews, author: String,
                            timestamp: String, version: Int,
                            previousCompositionIdentifier: String?, summary: PatientWikiSummary? = nil,
                            allowingConflicts: Bool = false) throws -> PatientIPSDocument {
        guard reviews.patientID == context.patient.patientID,
              !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, author.count <= 300,
              !author.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              (1...PatientIPSArtifact.maximumVersions).contains(version),
              (version == 1) == (previousCompositionIdentifier == nil),
              ISO8601DateFormatter().date(from: timestamp) != nil else {
            throw PatientAIIssue.changed
        }
        let facts = publishableFacts(context: context, reviews: reviews, summary: summary)
        guard allowingConflicts || PatientWikiFact.conflictingIDs(in: facts).isEmpty else {
            throw VaultValidationIssue(rule: "wiki.unresolved_conflict", path: "wiki/review.json",
                message: "Há dados divergentes aceitos para o mesmo assunto. Retire uma das versões na revisão do IPS antes de publicar.")
        }
        let patientID = context.patient.patientID
        let versionName = PatientIPSArtifact.fileName(version)
        let patientURL = "urn:uuid:" + stableUUID(patientID, "patient")
        let authorURL = "urn:uuid:" + stableUUID(patientID, "practitioner", author)
        let compositionURL = "urn:uuid:" + stableUUID(patientID, "composition", versionName)
        var resources: [[String: Any]] = []
        func ref(_ url: String) -> [String: String] { ["reference": url] }
        func add(_ resource: [String: Any], url: String) {
            var resource = resource
            resource["id"] = String(url.dropFirst("urn:uuid:".count))
            resource["language"] = "pt-BR"
            resources.append(["fullUrl": url, "resource": resource])
        }
        guard let patient = context.patient.record, patient.patientID == patientID,
              let patientName = patient.fullName?.trimmingCharacters(in: .whitespacesAndNewlines), !patientName.isEmpty else {
            throw VaultValidationIssue(rule: "wiki.patient_name_required", path: "patient.yaml",
                message: "O nome do paciente não está disponível. Confira o cadastro antes de publicar o IPS.")
        }
        var patientResource: [String: Any] = ["resourceType": "Patient",
            "meta": profile("Patient-uv-ips"), "identifier": [["system": "urn:openpep:patient-id", "value": patientID]],
            "name": [["text": patientName]], "text": narrative(patientName)]
        if let birth = patient.birthDate { patientResource["birthDate"] = birth }
        else { patientResource["_birthDate"] = ["extension": absent] }
        add(patientResource, url: patientURL)
        add(["resourceType": "Practitioner", "meta": profile("Practitioner-uv-ips"), "name": [["text": author]], "text": narrative(author)], url: authorURL)

        var refsBySection: [String: [[String: String]]] = [:]
        var textBySection: [String: [String]] = [:]
        var items: [PatientIPSDocumentItem] = []
        var groups: [(key: String, facts: [PatientWikiFact])] = []
        for fact in facts {
            let key = ipsEntryKey(fact)
            if let index = groups.firstIndex(where: { $0.key == key }) { groups[index].facts.append(fact) }
            else { groups.append((key, [fact])) }
        }
        for group in groups {
            var groupReviews: [PatientWikiReview] = []
            for member in group.facts {
                try member.validate()
                guard let review = reviews.records.last(where: { $0.fact.id == member.id }) else { throw PatientAIIssue.changed }
                groupReviews.append(review)
            }
            // The most recent dated fact supplies the values shown; on a tie, the later one.
            let chosen = group.facts.indices.max { (group.facts[$0].draft.date, $0) < (group.facts[$1].draft.date, $1) }!
            let fact = group.facts[chosen]
            let review = groupReviews[chosen]
            let draft = fact.draft
            // A blank line only ever separates items in a section narrative.
            let text = factDescription(fact, note: review.note)
                .replacingOccurrences(of: "\n(?:[ \t\r]*\n)+", with: "\n", options: .regularExpression)
            let section = ipsSectionKey(draft)
            var resource: [String: Any] = ["subject": ref(patientURL), "text": narrative(text)]
            switch draft.kind {
            case .problem:
                resource["resourceType"] = "Condition"
                resource["meta"] = profile("Condition-uv-ips")
                resource["code"] = clinicalCode(fact)
                if draft.clinicalStatus != "unknown" {
                    resource["clinicalStatus"] = code(draft.clinicalStatus, system: "http://terminology.hl7.org/CodeSystem/condition-clinical")
                }
                if draft.certainty != "unknown" {
                    resource["verificationStatus"] = code(draft.certainty == "suspected" ? "provisional" : draft.certainty,
                        system: "http://terminology.hl7.org/CodeSystem/condition-ver-status")
                }
                if !draft.date.isEmpty { resource["recordedDate"] = draft.date }
                resource["note"] = [["text": draft.text]]
            case .allergy:
                resource["resourceType"] = "AllergyIntolerance"
                resource["meta"] = profile("AllergyIntolerance-uv-ips")
                resource.removeValue(forKey: "subject")
                resource["patient"] = ref(patientURL)
                resource["code"] = clinicalCode(fact)
                resource["clinicalStatus"] = draft.clinicalStatus == "unknown" ? ["extension": absent] : code(draft.clinicalStatus, system: "http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical")
                if draft.certainty != "unknown" {
                    resource["verificationStatus"] = code(draft.certainty == "suspected" ? "unconfirmed" : draft.certainty,
                        system: "http://terminology.hl7.org/CodeSystem/allergyintolerance-verification")
                }
                resource["note"] = [["text": draft.text]]
            case .medication:
                let prescribed = draft.medicationUse == "prescribed"
                resource["resourceType"] = prescribed ? "MedicationRequest" : "MedicationStatement"
                resource["meta"] = profile(prescribed ? "MedicationRequest-uv-ips" : "MedicationStatement-uv-ips")
                resource["status"] = draft.clinicalStatus == "resolved" ? "stopped" : draft.clinicalStatus
                resource["medicationCodeableConcept"] = clinicalCode(fact)
                resource["note"] = [["text": draft.text]]
                if prescribed { resource["intent"] = "order" }
                else if draft.date.isEmpty { resource["_effectiveDateTime"] = ["extension": absent] }
                else { resource["effectiveDateTime"] = draft.date }
                let dosage = [draft.dosage, draft.ips?.frequency ?? "", draft.ips?.route ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                if !dosage.isEmpty { resource[prescribed ? "dosageInstruction" : "dosage"] = [["text": dosage]] }
            case .measurement:
                resource["resourceType"] = "Observation"
                resource["meta"] = draft.measurement == "weight"
                    ? ["profile": ["http://hl7.org/fhir/StructureDefinition/bodyweight|4.0.1"]]
                    : profile("Observation-results-laboratory-pathology-uv-ips")
                resource["status"] = draft.observationStatus
                resource["category"] = [code(draft.measurement == "weight" ? "vital-signs" : "laboratory",
                    system: "http://terminology.hl7.org/CodeSystem/observation-category")]
                // No LOINC release is pinned in the app, so the coding carries no version.
                resource["code"] = ["coding": [["system": "http://loinc.org", "code": fact.loinc!, "display": fact.loincDisplay!]],
                                    "text": draft.label]
                resource["effectiveDateTime"] = draft.date
                // The reviewed decimal text, not a binary floating-point rendering.
                resource["valueQuantity"] = ["value": NSDecimalNumber(string: draft.value), "unit": draft.unit,
                    "system": "http://unitsofmeasure.org", "code": draft.unit]
                resource["performer"] = [["extension": absent, "display": "Executor não informado"]]
                if !draft.method.isEmpty { resource["method"] = ["text": draft.method] }
            case .socialHistory:
                resource["resourceType"] = "Observation"
                resource["status"] = "unknown"
                resource["performer"] = [["extension": absent, "display": "Executor não informado"]]
                resource["category"] = [code("social-history", system: "http://terminology.hl7.org/CodeSystem/observation-category")]
                let domain = draft.ips?.socialDomain ?? "other"
                if domain == "tobacco" || domain == "alcohol" {
                    resource["meta"] = profile(domain == "tobacco" ? "Observation-tobaccouse-uv-ips" : "Observation-alcoholuse-uv-ips")
                    resource["code"] = ["coding": [["system": "http://loinc.org",
                        "code": domain == "tobacco" ? "72166-2" : "74013-4",
                        "display": domain == "tobacco" ? "Tobacco smoking status" : "Alcoholic drinks per day"]],
                        "text": draft.label]
                } else {
                    resource["code"] = ["text": PatientIPSSocialDomain(rawValue: domain)?.title ?? draft.label]
                }
                resource["valueString"] = draft.text
                if draft.date.isEmpty { resource["_effectiveDateTime"] = ["extension": absent] }
                else { resource["effectiveDateTime"] = draft.date }
            case .procedure, .result, .screening, .immunization:
                // Narrative preserves performed/unknown/planned states; a structured event
                // mapping needs its own profile increment. The coding stays in validations.ndjson.
                break
            }
            for note in groupReviews.compactMap(\.note) where !note.isEmpty {
                var notes = resource["note"] as? [[String: String]] ?? []
                notes.append(["text": "Observação do médico: " + note])
                resource["note"] = notes
            }
            // R4 requires a coded allergy clinicalStatus and has no unknown value.
            // Preserve such an assertion in the section narrative without inventing an active allergy.
            let narrativeOnly = [.procedure, .result, .screening, .immunization].contains(draft.kind) || (draft.kind == .allergy && draft.clinicalStatus == "unknown")
            var resourceURL: String?
            if !narrativeOnly {
                let url = "urn:uuid:" + stableUUID(patientID, "item", fact.id)
                add(resource, url: url)
                refsBySection[section, default: []].append(ref(url))
                resourceURL = url
            }
            textBySection[section, default: []].append(text)
            let loinc = ipsSections.first { $0.key == section }!.loinc
            // Every accepted fact keeps its own validation record and evidence, bound to the one entry.
            for (member, memberReview) in zip(group.facts, groupReviews) {
                items.append(PatientIPSDocumentItem(fact: member, review: memberReview, section: loinc, resource: resourceURL))
            }
        }
        var sections: [[String: Any]] = []
        for (key, loinc, title) in ipsSections {
            let entries = refsBySection[key] ?? []
            if entries.isEmpty && textBySection[key] == nil && !requiredIPSSections.contains(loinc) { continue }
            var sectionText = textBySection[key]?.joined(separator: "\n\n") ?? "Informação não disponível no IPS validado; não representa ausência clínica."
            if key == "allergies" && facts.contains(where: { $0.draft.kind == .allergy && $0.draft.clinicalStatus == "unknown" }) {
                sectionText += "\nAlergia com estado clínico não informado foi preservada somente na narrativa."
            }
            var section: [String: Any] = ["title": title, "code": code(loinc, system: "http://loinc.org"), "text": narrative(sectionText)]
            if entries.isEmpty && textBySection[key] == nil { section["emptyReason"] = code("unavailable", system: "http://terminology.hl7.org/CodeSystem/list-empty-reason") }
            else if !entries.isEmpty { section["entry"] = entries }
            sections.append(section)
        }
        var composition: [String: Any] = ["resourceType": "Composition", "meta": profile("Composition-uv-ips"),
            "identifier": ["system": "urn:ietf:rfc:3986", "value": compositionURL],
            "status": "final", "type": code("60591-5", system: "http://loinc.org"),
            "subject": ref(patientURL), "author": [ref(authorURL)], "date": timestamp,
            "title": "Resumo Internacional do Paciente", "confidentiality": "N", "section": sections,
            "text": narrative("IPS validado pelo profissional com \(facts.count) \(facts.count == 1 ? "item aceito" : "itens aceitos"). Dados ausentes não representam ausência clínica. "
                              + "Datas dos fatos preservadas; revisão de extração não confirma diagnóstico suspeito."),
            "attester": [["mode": "professional", "time": timestamp, "party": ref(authorURL)]]]
        if let previousCompositionIdentifier {
            composition["relatesTo"] = [["code": "replaces",
                "targetIdentifier": ["system": "urn:ietf:rfc:3986", "value": previousCompositionIdentifier]]]
        }
        add(composition, url: compositionURL)
        resources.insert(resources.removeLast(), at: 0)
        let bundleID = stableUUID(patientID, "bundle", versionName)
        let bundle: [String: Any] = ["resourceType": "Bundle", "type": "document", "language": "pt-BR",
            "meta": profile("Bundle-uv-ips"), "id": bundleID,
            "identifier": ["system": "urn:ietf:rfc:3986", "value": "urn:uuid:" + bundleID],
            "timestamp": timestamp, "entry": resources]
        try validateDocument(bundle)
        let data = try JSONSerialization.data(withJSONObject: bundle, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return PatientIPSDocument(data: data, items: items, compositionIdentifier: compositionURL)
    }

    /// Accepted facts of one subject become one IPS entry: the same kind and normalized label.
    /// Observations and events (measurements, social history, results, screenings, procedures,
    /// immunizations) stay separate when their dates differ.
    /// The IPS section (a key of `ipsSections`) an item goes to. The export and the IPS shown on
    /// the patient page both use it, so an item never sits in one box on screen and another on file.
    static func ipsSectionKey(_ draft: PatientWikiFactDraft) -> String {
        switch draft.kind {
        case .problem: draft.clinicalStatus == "resolved" ? "past" : "problems"
        case .allergy: "allergies"
        case .medication: "medications"
        case .measurement: draft.measurement == "weight" ? "vitals" : "results"
        case .socialHistory: "social"
        case .procedure: "procedures"
        case .immunization: "immunizations"
        case .result, .screening: "results"
        }
    }

    static func ipsEntryKey(_ fact: PatientWikiFact) -> String {
        let draft = fact.draft
        let subject = draft.kind.rawValue + "|" + PatientSearch.normalize(draft.label)
        return [.problem, .allergy, .medication].contains(draft.kind) ? subject : subject + "|" + draft.date
    }

    /// Local structural checks only. No HL7 validator runs in this repository, so neither profile
    /// nor terminology conformance is verified here or claimed.
    static func validateDocument(_ bundle: [String: Any]) throws {
        guard bundle["resourceType"] as? String == "Bundle", bundle["type"] as? String == "document",
              let entries = bundle["entry"] as? [[String: Any]],
              let composition = entries.first?["resource"] as? [String: Any],
              composition["resourceType"] as? String == "Composition" else {
            throw OpenAITextIssue.invalidResponse
        }
        let urls = entries.compactMap { $0["fullUrl"] as? String }
        guard urls.count == entries.count, Set(urls).count == urls.count else { throw OpenAITextIssue.invalidResponse }
        // The lean document carries no evidence: sources and validations stay outside the Bundle.
        let types = entries.compactMap { ($0["resource"] as? [String: Any])?["resourceType"] as? String }
        guard types.count == entries.count, !types.contains("Provenance"), !types.contains("DocumentReference") else {
            throw OpenAITextIssue.invalidResponse
        }
        let sectionCodes = (composition["section"] as? [[String: Any]] ?? []).compactMap {
            (($0["code"] as? [String: Any])?["coding"] as? [[String: Any]])?.first?["code"] as? String
        }
        guard requiredIPSSections.isSubset(of: Set(sectionCodes)),
              Set(sectionCodes).isSubset(of: Set(ipsSections.map(\.loinc))) else { throw OpenAITextIssue.invalidResponse }
        func visit(_ value: Any) throws {
            if let object = value as? [String: Any] {
                if let reference = object["reference"] as? String, !urls.contains(reference) { throw OpenAITextIssue.invalidResponse }
                for member in object.values { try visit(member) }
            } else if let array = value as? [Any] { for member in array { try visit(member) } }
        }
        try visit(bundle)
    }

    static func factDescription(_ fact: PatientWikiFact, note: String? = nil) -> String {
        let d = fact.draft
        return "\(d.label): \(d.text)\nData: \(d.date.isEmpty ? "não informada" : d.date). "
            + "Estado na fonte: \(d.clinicalStatusText). Certeza: \(d.certaintyText)."
            + (d.kind == .measurement ? "\n\(d.value) \(d.unit). Situação do resultado: \(d.observationStatusText). Método: \(d.method.isEmpty ? "não informado" : d.method)." : "")
            + (d.kind == .medication ? "\nUso: \(d.medicationUseText). Posologia: \(d.dosage.isEmpty ? "não informada" : d.dosage)." : "")
            + (d.ips.map { "\n" + (d.kind == .problem ? $0.courseText : "")
                + (d.kind == .medication ? [$0.frequency, $0.route].filter { !$0.isEmpty }.joined(separator: " · ") : "")
                + ([.procedure, .result, .screening, .immunization].contains(d.kind) ? $0.eventText : "")
                + ($0.nextDate.isEmpty ? "" : "; próxima data documentada: " + $0.nextDate) } ?? "")
            + (note.flatMap { $0.isEmpty ? nil : "\nObservação do médico: " + $0 } ?? "")
    }

    /// The coding stored on the accepted review, with the terminology version it was bound against
    /// (the bundled IPS subset URI for SNOMED CT), and the professional's label as text.
    private static func clinicalCode(_ fact: PatientWikiFact) -> [String: Any] {
        var result: [String: Any] = ["text": fact.draft.label]
        var codings: [[String: Any]] = []
        if let coding = fact.terminology {
            codings.append(["system": coding.system, "version": coding.version, "code": coding.code, "display": coding.display])
        }
        // CID-10 or OBM code as listed in the bundled Ministry lists; no CodeSystem version is claimed (the server has only HEAD).
        if let cid = fact.classification {
            codings.append(["system": cid.system, "code": cid.code, "display": cid.display])
        }
        if !codings.isEmpty { result["coding"] = codings }
        return result
    }

    /// A name-based UUID (RFC 9562 version 8) from SHA-256, so identical input gives identical identifiers.
    static func stableUUID(_ parts: String...) -> String {
        let digest = PatientAIContext.digest(Data((["openpep-ips@1"] + parts).joined(separator: "\n").utf8))
        var bytes = stride(from: 0, to: 32, by: 2).map { offset -> UInt8 in
            let start = digest.index(digest.startIndex, offsetBy: offset)
            return UInt8(digest[start..<digest.index(start, offsetBy: 2)], radix: 16)!
        }
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let groups = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { range in
            String(hex[hex.index(hex.startIndex, offsetBy: range.lowerBound)..<hex.index(hex.startIndex, offsetBy: range.upperBound)])
        }
        return groups.joined(separator: "-")
    }

    static func write(_ files: [String: Data], to destination: URL, validate: () throws -> Void) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else { throw PatientAIIssue.changed }
        let staging = destination.deletingLastPathComponent().appending(path: ".openpep-export-" + UUID().uuidString)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        for (path, data) in files {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  !path.contains("\\"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw OpenAITextIssue.invalidResponse
            }
            let url = staging.appending(path: path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .withoutOverwriting)
            guard try Data(contentsOf: url) == data else { throw PatientAIIssue.changed }
        }
        try validate()
        try manager.moveItem(at: staging, to: destination)
    }

    private static func profile(_ name: String) -> [String: [String]] { ["profile": [ipsProfile + name + "|2.0.1"]] }
    private static func code(_ value: String, system: String) -> [String: Any] { ["coding": [["system": system, "code": value]]] }
    private static func narrative(_ value: String) -> [String: String] {
        let escaped = value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\n", with: "<br/>")
        return ["status": "generated", "div": "<div xmlns=\"http://www.w3.org/1999/xhtml\" lang=\"pt-BR\" xml:lang=\"pt-BR\">\(escaped)</div>"]
    }
    private static func escapeLinkText(_ text: String) -> String {
        text.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            .replacingOccurrences(of: "\n", with: " ")
    }
    private static func page(metadata: [String: Any], body: String) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys, .withoutEscapingSlashes])
        return Data(("---\n" + String(decoding: json, as: UTF8.self) + "\n---\n" + body).utf8)
    }
}
