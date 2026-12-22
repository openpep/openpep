// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import WebKit

/// Runs local/prepare-pdf.mjs, bundled by scripts/bundle-prepare.mjs, in a hidden WebKit view.
/// Shared with the OpenPEP app (apps/macos), whose resources are laid out differently: hence script and asset URLs.
/// The PDF never leaves the computer: the view loads no page and makes no request.
/// tests/mac-app.test.js checks that the bytes equal those of the Node helper.
@MainActor public final class PDFPreparer {
    public struct Appearance: Encodable, Sendable {
        public let page: Int
        public let x, y, width, height: Double
        public let name: String
        public let icp: Bool
        public let brand: String
        /// The date line under the name (Self.stampTime), or nil without the date.
        public var time: String? = nil

        public init(
            page: Int,
            x: Double,
            y: Double,
            width: Double,
            height: Double,
            name: String,
            icp: Bool,
            brand: String,
            time: String? = nil
        ) {
            self.page = page
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.name = name
            self.icp = icp
            self.brand = brand
            self.time = time
        }
    }
    /// "em 16/12/2026 às 09:00 (UTC-3)": the time as this Mac's clock reads it, with its offset from UTC.
    public nonisolated static func stampTime(_ date: Date, zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "pt_BR")
        format.timeZone = zone
        format.dateFormat = "dd/MM/yyyy 'às' HH:mm"
        let offset = zone.secondsFromGMT(for: date) / 60, hours = abs(offset) / 60, minutes = abs(offset) % 60
        let utc = offset == 0 ? "UTC" : "UTC" + (offset < 0 ? "-" : "+") + String(hours) + (minutes == 0 ? "" : String(format: ":%02d", minutes))
        return "em \(format.string(from: date)) (\(utc))"
    }
    public struct Prepared: Sendable {
        public let pdf: Data
        public let range: [Int]

        public init(pdf: Data, range: [Int]) { self.pdf = pdf; self.range = range }
    }
    public static let assets = ["assets/fonts/pdf/inter-400-latin.ttf", "assets/fonts/pdf/inter-500-latin.ttf",
                         "assets/icp-brasil/ICP-Brasil_Vertical_Positiva.png", "assets/openpep-mark.png"]
    private let script: URL
    private let assetFiles: [String: URL]
    private let web: WKWebView
    private var loaded = false

    /// The Assinador layout: prepare.js and the assets under their module paths in one folder.
    public convenience init(resources: URL) {
        self.init(script: resources.appendingPathComponent("prepare.js"),
                  assets: Dictionary(uniqueKeysWithValues: Self.assets.map { ($0, resources.appendingPathComponent($0)) }))
    }

    /// `assets` maps each key of `PDFPreparer.assets` to its file.
    public init(script: URL, assets: [String: URL]) {
        self.script = script
        assetFiles = assets
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: configuration)
    }

    private func load() async throws {
        if loaded { return }
        let code = try String(contentsOf: script, encoding: .utf8)
        _ = try await web.callAsyncJavaScript(code + "\nreturn true;", contentWorld: .page)
        var assets: [String: String] = [:]
        for key in Self.assets {
            guard let file = assetFiles[key] else { throw LocalSignerError.message("Recurso ausente do aplicativo: \(key).") }
            assets[key] = try Data(contentsOf: file).base64EncodedString()
        }
        _ = try await web.callAsyncJavaScript(
            "globalThis.openpepAssets = Object.fromEntries(Object.entries(assets).map(([key, value]) => [key, Uint8Array.fromBase64(value)])); return true;",
            arguments: ["assets": assets], contentWorld: .page)
        loaded = true
    }

    /// With `dated`, the PDF's signature dictionary gets /M (the same instant as the stamp's date line).
    public func prepare(_ pdf: Data, appearance: Appearance?, date: Date = Date(), dated: Bool = false) async throws -> Prepared {
        var options: [String: Any] = ["format": "pkcs7", "date": ISO8601DateFormatter().string(from: date), "signingTime": dated]
        if let appearance { options["appearance"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(appearance)) }
        return try await prepare(pdf, options: String(decoding: try JSONSerialization.data(withJSONObject: options), as: UTF8.self))
    }

    /// `options` is the JSON given to prepareSignature; the self-check passes the same JSON to Node.
    public func prepare(_ pdf: Data, options: String) async throws -> Prepared {
        try await load()
        let result: Any?
        do {
            result = try await web.callAsyncJavaScript(
                "const r = await openpepPrepare(Uint8Array.fromBase64(pdf), JSON.parse(options)); return {pdf: r.pdf.toBase64(), range: r.range};",
                arguments: ["pdf": pdf.base64EncodedString(), "options": options], contentWorld: .page)
        } catch {
            // prepare-pdf.mjs and appearance.mjs throw short messages meant for the user.
            let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
            throw LocalSignerError.message(message.map { $0.replacingOccurrences(of: "Error: ", with: "") } ?? "Não foi possível preparar o PDF.")
        }
        guard let object = result as? [String: Any], let encoded = object["pdf"] as? String, let data = Data(base64Encoded: encoded),
              let range = (object["range"] as? [NSNumber])?.map(\.intValue), range.count == 4 else {
            throw LocalSignerError.message("Não foi possível preparar o PDF.")
        }
        return Prepared(pdf: data, range: range)
    }
}
