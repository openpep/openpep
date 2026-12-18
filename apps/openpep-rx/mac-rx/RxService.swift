// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Runs the OpenPEP-Rx local service (`local/server.mjs`) with the Node.js embedded in the app.
/// The child gets a fresh environment: nothing from the user's shell or a `.env` file reaches it,
/// so web pairing, SNCR settings and document portals stay off until the user turns them on in the app.
final class RxService: @unchecked Sendable {
    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let text) = self { text } else { nil } }
    }

    /// The port the SNCR return address is registered with; a fixed port keeps that address stable.
    static let port = 4197

    static func dataDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OpenPEP-Rx", isDirectory: true)
    }

    static func environment(dataDirectory: URL, port: Int) -> [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "LANG": "pt_BR.UTF-8",
         "OPENPEP_RX_DATA_DIR": dataDirectory.path, "PORT": String(port), "OPENPEP_RX_EXIT_WITH_PARENT": "1"]
    }

    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock()
    private var stdout = "", stderr = ""
    private var waiting: CheckedContinuation<URL, Error>?
    private var stopping = false
    /// Called, off the main thread, when the service stops after a successful start without being asked to.
    var onStop: (@Sendable (String) -> Void)?

    /// Starts the service and returns its single-use launch address (`/abrir?chave=…`).
    func start(bundle: Bundle = .main, dataDirectory: URL = RxService.dataDirectory(), port: Int = RxService.port) async throws -> URL {
        let node = bundle.bundleURL.appendingPathComponent("Contents/Helpers/node")
        guard let resources = bundle.resourceURL?.appendingPathComponent("rx", isDirectory: true),
              FileManager.default.isExecutableFile(atPath: node.path) else {
            throw Failure.message("Esta instalação do OpenPEP-Rx está incompleta. Instale o aplicativo novamente.")
        }
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        process.executableURL = node
        process.arguments = [resources.appendingPathComponent("local/server.mjs").path]
        process.currentDirectoryURL = dataDirectory
        process.environment = Self.environment(dataDirectory: dataDirectory, port: port)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in self?.received(handle.availableData, error: false) }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in self?.received(handle.availableData, error: true) }
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            let failure = startFailure()
            let (started, stopping) = lock.withLock { (waiting == nil, self.stopping) }
            if started { if !stopping { onStop?(failure.errorDescription ?? "") } } else { finish(.failure(failure)) }
        }
        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiting = continuation }
            do { try process.run() } catch {
                finish(.failure(Failure.message("Não foi possível iniciar o serviço local do OpenPEP-Rx.")))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [weak self] in
                self?.finish(.failure(Failure.message("O serviço local do OpenPEP-Rx não respondeu em 30 segundos. Feche e abra o aplicativo novamente.")))
            }
        }
    }

    /// Stops the service; it also stops by itself when this process ends, because its stdin closes.
    func stop() {
        lock.withLock { stopping = true }
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    }

    var isRunning: Bool { process.isRunning }

    private func received(_ data: Data, error: Bool) {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
        let address: URL? = lock.withLock {
            if error { stderr += text; return nil }
            stdout += text
            guard let range = stdout.range(of: #"http://127\.0\.0\.1:\d{1,5}/abrir\?chave=[a-f0-9]{64}"#, options: .regularExpression) else { return nil }
            return URL(string: String(stdout[range]))
        }
        if let address { finish(.success(address)) }
    }

    private func finish(_ result: Result<URL, Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<URL, Error>? in defer { waiting = nil }; return waiting }
        continuation?.resume(with: result)
    }

    /// Turns the service's own error output into a message for the window.
    private func startFailure() -> Failure {
        let text = lock.withLock { stderr }
        if text.contains("EADDRINUSE") {
            return .message("A porta \(Self.port) já está em uso, provavelmente pelo OpenPEP-Rx aberto pelo terminal. Feche-o e abra o aplicativo novamente.")
        }
        if text.contains("já está em uso por outro serviço OpenPEP-Rx") {
            return .message("O OpenPEP-Rx já está aberto com estes dados. Use a janela existente.")
        }
        let detail = text.split(separator: "\n").compactMap { line -> String? in
            guard let range = line.range(of: "Error: ") else { return nil }
            return String(line[range.upperBound...])
        }.first
        return .message("O serviço local do OpenPEP-Rx parou." + (detail.map { " " + $0 } ?? ""))
    }
}
