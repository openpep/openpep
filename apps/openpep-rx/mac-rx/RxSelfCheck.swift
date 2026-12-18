// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Headless mode for tests/mac-rx-app.test.js: `--self-check <data directory>` starts the embedded service
/// exactly as the app does, but on a free port, opens the launch address once, loads the first page,
/// confirms the address is not accepted twice, stops the service and prints one JSON line.
/// Only an empty synthetic data directory is used; no certificate, keychain or remote service is touched.
enum RxSelfCheck {
    static func run(dataDirectory: String) -> Never {
        let service = RxService()
        Task {
            do {
                let directory = URL(fileURLWithPath: dataDirectory, isDirectory: true)
                let launch = try await service.start(dataDirectory: directory, port: 0)
                let session = URLSession(configuration: .ephemeral)
                let (page, first) = try await session.data(from: launch)
                let (_, second) = try await session.data(from: launch)
                service.stop()
                let report: [String: Any] = [
                    "status": (first as? HTTPURLResponse)?.statusCode ?? 0,
                    "page": first.url?.path ?? "",
                    "title": String(data: page, encoding: .utf8)?.contains("| OpenPEP-Rx</title>") == true,
                    "reused": (second as? HTTPURLResponse)?.statusCode ?? 0,
                    "stopped": !service.isRunning,
                    "environment": RxService.environment(dataDirectory: directory, port: 0).keys.sorted(),
                ]
                print(String(data: try JSONSerialization.data(withJSONObject: report, options: .sortedKeys), encoding: .utf8)!)
                exit(0)
            } catch {
                service.stop()
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1)
            }
        }
        RunLoop.main.run()
        exit(1)
    }
}
