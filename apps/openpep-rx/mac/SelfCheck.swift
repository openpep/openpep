// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Security

/// Headless modes for tests/mac-app.test.js, which compares them with the Node helper:
///   --check-prepare <in.pdf> <out.pdf> <options.json>   prepares the PDF as the app does
///   --check-icp <case.json>                             prints true or false for a chain
/// Only synthetic files are passed; no keychain, token or network is used.
enum SelfCheck {
    static func run(_ arguments: [String]) -> Never {
        switch (arguments[1], arguments.count) {
        case ("--check-prepare", 5):
            Task { @MainActor in
                do {
                    let preparer = PDFPreparer(resources: Bundle.main.resourceURL!)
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
        case ("--check-icp", 3):
            struct Case: Decodable { let leaf: Data; let extra: [Data]; let roots: [Data]; let intermediates: [Data]; let date: Date }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: arguments[2])), let input = try? decoder.decode(Case.self, from: data) else { exit(1) }
            let certificates = { (list: [Data]) in list.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) } }
            let anchors = ICPBrasil.Anchors(roots: certificates(input.roots), intermediates: certificates(input.intermediates))
            print(ICPBrasil.chains(input.leaf, extra: input.extra, anchors: anchors, at: input.date))
            exit(0)
        default:
            exit(64)
        }
    }
}
