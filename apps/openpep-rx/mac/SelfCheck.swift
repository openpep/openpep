// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Foundation
import OpenPEPAssinador
import PDFKit
import Security

/// Headless modes for tests/mac-app.test.js, which compares them with the Node helper:
///   --check-prepare <in.pdf> <out.pdf> <options.json>   prepares the PDF as the app does
///   --check-icp <cases.json>                            one line, true or false, per chain
///   --check-placement <cases.json>                      one JSON line per simulated click
///   --check-keep-position <in.pdf>                       scroll offsets before and after swapping the document
///   --check-fit <in.pdf> <width> <height>               whole first page in view after opening, as the app does
///   --check-default <cases.json>                         default certificate choice, expiry notices, saved preferences
///   --check-sign <in.pdf> <out.pdf> <options.json> <synthetic.p12> <password>
///                                                        prepares and signs as the app does, with a PKCS#12 kept in memory
/// Only synthetic files and the public embedded CAs are passed; no keychain, token or network is used.
/// Preferences are read and written in a throwaway suite, never in the app's own.
enum SelfCheck {
    static func run(_ arguments: [String]) -> Never {
        switch (arguments[1], arguments.count) {
        case ("--check-prepare", 5):
            Task { @MainActor in
                do {
                    let preparer = try DocumentStamp.preparer()
                    let result = try await preparer.prepare(try Data(contentsOf: URL(fileURLWithPath: arguments[2])), options: arguments[4])
                    try result.pdf.write(to: URL(fileURLWithPath: arguments[3]))
                    print(result.range.map(String.init).joined(separator: " "))
                    exit(0)
                } catch LocalSignerError.message(let text) {
                    FileHandle.standardError.write(Data((text + "\n").utf8)); exit(2)
                } catch { exit(1) }
            }
            RunLoop.main.run()
            exit(1)
        case ("--check-sign", 7):
            // The synthetic identity is imported into this process's memory only (kSecImportToMemoryOnly), never into a keychain.
            Task { @MainActor in
                do {
                    let options = arguments[4], dated = (try? JSONSerialization.jsonObject(with: Data(options.utf8)) as? [String: Any])?["signingTime"] as? Bool == true
                    let prepared = try await DocumentStamp.preparer().prepare(try Data(contentsOf: URL(fileURLWithPath: arguments[2])), options: options)
                    var items: CFArray?
                    let imported = SecPKCS12Import(try Data(contentsOf: URL(fileURLWithPath: arguments[5])) as CFData,
                                                   [kSecImportExportPassphrase: arguments[6], kSecImportToMemoryOnly: true] as CFDictionary, &items)
                    if imported != errSecSuccess { FileHandle.standardError.write(Data("PKCS#12 sintético não importado: \(imported)\n".utf8)) }
                    guard imported == errSecSuccess,
                          let first = (items as? [[String: Any]])?.first, let value = first[kSecImportItemIdentity as String] else { exit(1) }
                    let reference = value as! SecIdentity
                    var certificate: SecCertificate?
                    guard SecIdentityCopyCertificate(reference, &certificate) == errSecSuccess, let certificate else { exit(1) }
                    let identity = LocalPDFSigner.Identity(reference: reference, certificate: SecCertificateCopyData(certificate) as Data, name: "TITULAR SINTETICO")
                    let signed = try LocalPDFSigner.sign(try LocalPDFSignaturePreparation(pdf: prepared.pdf, byteRange: prepared.range), with: identity, signingTime: dated)
                    try LocalPDFSigner.verifyPDF(signed, certificate: identity.certificate)
                    try signed.write(to: URL(fileURLWithPath: arguments[3]))
                    exit(0)
                } catch LocalSignerError.message(let text) {
                    FileHandle.standardError.write(Data((text + "\n").utf8)); exit(2)
                } catch { FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1) }
            }
            RunLoop.main.run()
            exit(1)
        case ("--check-icp", 3):
            struct Case: Decodable { let leaf: Data; let extra: [Data]; let roots: [Data]; let intermediates: [Data]; let date: Date; let allowCA: Bool? }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: arguments[2])), let cases = try? decoder.decode([Case].self, from: data) else { exit(1) }
            for input in cases {
                let anchors = ICPBrasil.Anchors(roots: input.roots, intermediates: input.intermediates)
                print(ICPBrasil.chains(input.leaf, extra: input.extra, anchors: anchors, at: input.date, allowCA: input.allowCA == true))
            }
            exit(0)
        case ("--check-placement", 3):
            struct Case: Decodable { let pdf: String; let page: Int; let x: Double; let y: Double; let size: Double }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: arguments[2])), let cases = try? JSONDecoder().decode([Case].self, from: data) else { exit(1) }
            MainActor.assumeIsolated {
                _ = NSApplication.shared
                for input in cases {
                    // An off-screen window with the whole page in view; (x, y) is a point in the page's own space.
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
                    let view = PlacementView(frame: window.contentLayoutRect)
                    window.contentView = view
                    view.displayMode = .singlePage
                    view.autoScales = true
                    view.document = PDFDocument(url: URL(fileURLWithPath: input.pdf))
                    guard let page = view.document?.page(at: input.page - 1) else { exit(1) }
                    view.go(to: page)
                    view.layoutSubtreeIfNeeded()
                    view.layoutDocumentView()
                    let point = view.convert(view.convert(NSPoint(x: input.x, y: input.y), from: page), to: nil)
                    if let p = view.placement(at: point, size: input.size), let frame = view.frame(of: p) {
                        // Grabbing the stamp at its centre and dropping it without moving must give the same placement.
                        let again = view.placement(at: view.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil), size: input.size)
                        let same = again.map { abs($0.x - p.x) < 1e-6 && abs($0.y - p.y) < 1e-6 && $0.page == p.page } ?? false
                        print("{\"page\":\(p.page),\"x\":\(p.x),\"y\":\(p.y),\"width\":\(p.width),\"height\":\(p.height),\"dropInPlace\":\(same)}")
                    } else { print("null") }
                }
            }
            exit(0)
        case ("--check-keep-position", 3):
            // Scrolls a continuous view into page 2, swaps in another copy of the PDF and prints both offsets.
            MainActor.assumeIsolated {
                _ = NSApplication.shared
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
                let view = PlacementView(frame: window.contentLayoutRect)
                window.contentView = view
                view.displayMode = .singlePageContinuous
                view.autoScales = true
                view.document = PDFDocument(url: URL(fileURLWithPath: arguments[2]))
                view.layoutSubtreeIfNeeded()
                view.layoutDocumentView()
                guard let page = view.document?.page(at: 1), let clip = view.documentView?.enclosingScrollView?.contentView else { exit(1) }
                view.go(to: PDFDestination(page: page, at: NSPoint(x: 0, y: page.bounds(for: .cropBox).midY)))
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + 37))
                let before = view.scrollOrigin
                view.replaceKeepingPosition(PDFDocument(url: URL(fileURLWithPath: arguments[2])))
                let after = view.scrollOrigin
                guard let before, let after else { exit(1) }
                print("\(before.x) \(before.y) \(after.x) \(after.y)")
            }
            exit(0)
        case ("--check-fit", 5):
            // An off-screen window of the given size: after the fit, the first page must lie entirely inside the view.
            MainActor.assumeIsolated {
                _ = NSApplication.shared
                guard let width = Double(arguments[3]), let height = Double(arguments[4]) else { exit(1) }
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
                let view = PlacementView(frame: window.contentLayoutRect)
                window.contentView = view
                view.displayMode = .singlePageContinuous
                view.autoScales = true
                view.document = PDFDocument(url: URL(fileURLWithPath: arguments[2]))
                view.layoutSubtreeIfNeeded()
                guard let page = view.document?.page(at: 0), PDFNavigation.fitPage(view, page: page) else { exit(1) }
                view.layoutDocumentView()
                let frame = view.convert(page.bounds(for: .cropBox), from: page), bounds = view.bounds
                let inside = bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame)
                let fill = max(frame.width / bounds.width, frame.height / bounds.height)
                print("{\"inside\":\(inside),\"fill\":\(fill)}")
            }
            exit(0)
        case ("--check-default", 3):
            struct Pick: Decodable { let remembered: String?; let listed: [String] }
            struct Expiry: Decodable { let notAfter: Date; let now: Date }
            struct Stamp: Decodable { let date: Date; let zone: String }
            struct Cases: Decodable { let picks: [Pick]; let expiry: [Expiry]; let stamps: [Stamp]; let suite: String }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: arguments[2])), let cases = try? decoder.decode(Cases.self, from: data),
                  cases.suite.hasSuffix(".selfcheck") else { exit(1) }
            let picks = cases.picks.map { SigningCertificateMemory.preselected(remembered: $0.remembered, listed: $0.listed) as Any? ?? NSNull() }
            let expiry = cases.expiry.map { DocumentCertificate.expiryNotice($0.notAfter, now: $0.now) as Any? ?? NSNull() }
            let stamps = cases.stamps.map { PDFPreparer.stampTime($0.date, zone: TimeZone(identifier: $0.zone)!) }
            // Round trip: what 0.1.1 kept is read once; then change, read back in a new instance, forget and read back again.
            let trip: [String: Bool] = MainActor.assumeIsolated {
                guard let store = UserDefaults(suiteName: cases.suite) else { exit(1) }
                store.removePersistentDomain(forName: cases.suite)
                defer { store.removePersistentDomain(forName: cases.suite) }
                let empty = SigningCertificateMemory(defaults: store)
                let startsEmpty = empty.preferred == nil && empty.stampSize == 140 && empty.includesTime
                store.set(Data(#"{"id":"ab12","source":"vidaas","name":"MEDICA SINTETICA"}"#.utf8), forKey: "certificadoPadrao")
                store.set(180.0, forKey: "tamanhoPadrao"); store.set(false, forKey: "dataHoraNaAssinatura")
                let first = SigningCertificateMemory(defaults: store); first.importEarlierPreferences()
                let earlier = first.preferred == SigningCertificateChoice(id: "ab12", vidaas: true, name: "MEDICA SINTETICA") && first.stampSize == 180 && !first.includesTime
                first.stampSize = 230
                let second = SigningCertificateMemory(defaults: store)
                let kept = second.preferred?.id == "ab12" && second.stampSize == 230
                second.preferred = nil
                let third = SigningCertificateMemory(defaults: store); third.importEarlierPreferences()
                return ["startsEmpty": startsEmpty, "earlierKept": earlier, "kept": kept, "forgotten": third.preferred == nil,
                        "sizeKept": third.stampSize == 230, "timeOffKept": !third.includesTime]
            }
            let out = try! JSONSerialization.data(withJSONObject: ["picks": picks, "expiry": expiry, "stamps": stamps, "roundTrip": trip])
            print(String(decoding: out, as: UTF8.self))
            exit(0)
        default:
            exit(64)
        }
    }
}
