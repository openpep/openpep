// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Observation
import SwiftUI

/// The app's wiki updates, one job per patient at a time. A job does not belong to the screen that
/// asked for it: leaving the screen keeps it running, and the screen shows its state when it comes
/// back. With "Atualizar a wiki em segundo plano" on, a saved final note, addendum, complementary
/// note or imported document also starts one. Closing the vault or turning text processing off
/// cancels the jobs; repeated requests for one patient become one more run after the current one.
/// Every committed wiki or review write in the open vault, and opening it, also rebuilds the
/// concept pages by code; that rebuild sends nothing anywhere.
@MainActor
@Observable
final class PatientWikiJobs {
    static let shared = PatientWikiJobs()

    enum Phase: Equatable, Sendable {
        case idle, queued, running
    }

    struct Status: Equatable, Sendable {
        var phase: Phase = .idle
        /// The last result or error, kept for the screen until the next run of this patient.
        var message: String?
        var failed = false
    }

    private(set) var statuses: [String: Status] = [:]
    /// Counts the concept rebuilds that changed wiki/conceitos/, for screens that show it.
    private(set) var conceptRevision = 0
    /// The last concept rebuild failure, cleared by the next success.
    private(set) var conceptIssue: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let requester: PatientWikiUpdater.TextRequester
    @ObservationIgnored private let coder: PatientWikiUpdater.Coder?
    @ObservationIgnored private var vault: (url: URL, authorization: URL)?
    @ObservationIgnored private var jobs: [String: Job] = [:]
    @ObservationIgnored private var holds: Set<String> = []
    @ObservationIgnored private var textEnabled: Bool
    @ObservationIgnored nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let rebuildConcepts: ConceptRebuilder
    @ObservationIgnored private var conceptTask: Task<Void, Never>?
    @ObservationIgnored private var conceptPending = false

    typealias ConceptRebuilder = @Sendable (URL) throws -> VaultConceptStore.Outcome

    private struct Job {
        var history: PatientHistoryContext
        var mode: PatientWikiUpdateMode?
        var requester: PatientWikiUpdater.TextRequester
        /// Started by a saved record, not by the professional at the screen.
        var background: Bool
        var task: Task<Void, Never>?
        /// Shown when the job ends cancelled; nil cancels without a message.
        var cancelMessage: String? = PatientWikiJobs.cancelled
    }

    nonisolated static let cancelled = "Geração cancelada. O resumo anterior foi mantido."

    /// `delay` gathers the writes of one save (a note and its documents) into one background run.
    init(defaults: UserDefaults = .standard, delay: Duration = .seconds(2),
         requester: @escaping PatientWikiUpdater.TextRequester = PatientWikiUpdater.configuredRequester,
         coder: PatientWikiUpdater.Coder? = PatientWikiUpdater.configuredCoder,
         rebuildConcepts: @escaping ConceptRebuilder = { try VaultConceptStore().rebuild(vaultURL: $0) }) {
        self.defaults = defaults
        self.delay = delay
        self.requester = requester
        self.coder = coder
        self.rebuildConcepts = rebuildConcepts
        textEnabled = defaults.bool(forKey: AITextSettings.enabledKey)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: PatientClinicalChange.notification, object: nil, queue: .main) {
            [weak self] notification in
            guard let url = notification.object as? URL else { return }
            // A record write starts a wiki update; the wiki's own writes and reviews change concepts.
            if PatientClinicalChange.isSourceWrite(notification) {
                MainActor.assumeIsolated { self?.sourceWritten(url) }
            } else {
                MainActor.assumeIsolated { self?.wikiWritten(url) }
            }
        })
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func status(for patientURL: URL) -> Status {
        statuses[Self.key(patientURL)] ?? Status()
    }

    func isBusy(_ patientURL: URL) -> Bool {
        status(for: patientURL).phase != .idle
    }

    /// The vault whose records may start background updates. Another vault, or none, cancels every job.
    func setVault(_ url: URL?, authorization: URL?) {
        guard let url, let authorization else {
            if vault != nil { vault = nil; cancelAll(message: nil) }
            return
        }
        let next = (url: url.standardizedFileURL, authorization: authorization)
        if let vault, vault.url == next.url, vault.authorization == next.authorization { return }
        if vault != nil { cancelAll(message: nil) }
        vault = next
        // Opening a vault builds missing or outdated concept pages; unchanged ones are not written.
        refreshConcepts()
    }

    /// Rebuilds the open vault's concept pages after a short wait, one rebuild at a time.
    func refreshConcepts() {
        guard vault != nil else { return }
        conceptPending = true
        guard conceptTask == nil else { return }
        conceptTask = Task { [weak self] in await self?.driveConcepts() }
    }

    private func driveConcepts() async {
        try? await Task.sleep(for: delay)
        while conceptPending, let vault {
            conceptPending = false
            let rebuild = rebuildConcepts
            do {
                let outcome = try await Task.detached {
                    let granted = vault.authorization.startAccessingSecurityScopedResource()
                    defer { if granted { vault.authorization.stopAccessingSecurityScopedResource() } }
                    return try rebuild(vault.url)
                }.value
                if case .published = outcome { conceptRevision += 1 }
                conceptIssue = nil
            } catch {
                // A conflict means a wiki changed meanwhile; its own notification asks again.
                conceptIssue = "As listas por condição não foram atualizadas. " + error.localizedDescription
            }
        }
        conceptTask = nil
    }

    /// Asks for an update of one patient. A request while a job runs becomes one more run after it.
    func enqueue(_ history: PatientHistoryContext, patientURL: URL, mode: PatientWikiUpdateMode,
                 requester: PatientWikiUpdater.TextRequester? = nil, background: Bool = false) {
        let key = Self.key(patientURL)
        if var job = jobs[key] {
            job.mode = job.mode.map { $0.merged(with: mode) } ?? mode
            job.history = history
            if let requester { job.requester = requester }
            job.background = job.background && background
            jobs[key] = job
            return
        }
        jobs[key] = Job(history: history, mode: mode, requester: requester ?? self.requester,
                        background: background)
        statuses[key, default: Status()].phase = .queued
        jobs[key]?.task = Task { [weak self] in await self?.drive(key, waitFirst: background) }
    }

    func cancel(_ patientURL: URL) {
        let key = Self.key(patientURL)
        jobs[key]?.task?.cancel()
    }

    /// While the professional edits the IPS of a patient, a background run waits instead of replacing the wiki.
    func hold(_ patientURL: URL, _ held: Bool) {
        if held { holds.insert(Self.key(patientURL)) } else { holds.remove(Self.key(patientURL)) }
    }

    private func drive(_ key: String, waitFirst: Bool) async {
        var wait = waitFirst
        while !Task.isCancelled, var job = jobs[key], let mode = job.mode {
            if wait {
                try? await Task.sleep(for: delay)
                wait = false
                continue
            }
            while jobs[key]?.background == true, holds.contains(key), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, let current = jobs[key] else { break }
            job = current
            if job.background, !AITextSettings.backgroundWikiEnabled(defaults) { break }
            jobs[key]?.mode = nil
            statuses[key] = Status(phase: .running, message: nil, failed: false)
            let updater = PatientWikiUpdater(requester: job.requester, coder: coder)
            do {
                let outcome = try await updater.run(job.history, mode: mode)
                statuses[key]?.message = outcome.message
            } catch is CancellationError {
                statuses[key]?.message = jobs[key]?.cancelMessage
            } catch {
                let failure = error as? PatientWikiUpdateFailure
                // A change during the run that is already queued again is retried, not reported.
                if failure?.conflict == true, jobs[key]?.mode != nil, !Task.isCancelled { continue }
                statuses[key]?.message = failure?.message ?? error.localizedDescription
                statuses[key]?.failed = true
            }
            if jobs[key]?.mode != nil, !Task.isCancelled {
                statuses[key]?.phase = .queued
                wait = jobs[key]?.background == true
            }
        }
        if Task.isCancelled, statuses[key]?.phase == .queued {
            statuses[key]?.message = jobs[key]?.cancelMessage
        }
        jobs[key] = nil
        statuses[key]?.phase = .idle
    }

    private func sourceWritten(_ patientURL: URL) {
        guard let vault, AITextSettings.backgroundWikiEnabled(defaults) else { return }
        let patient = patientURL.standardizedFileURL
        let patients = patient.deletingLastPathComponent()
        guard patients.lastPathComponent == "patients",
              patients.deletingLastPathComponent().standardizedFileURL == vault.url,
              OpenPEPIdentifier.isPatient(patient.lastPathComponent) else { return }
        let history = PatientHistoryContext(patientID: patient.lastPathComponent, patientName: "",
                                            vaultURL: vault.url, authorizationURL: vault.authorization)
        enqueue(history, patientURL: patient, mode: .automatic, background: true)
    }

    private func wikiWritten(_ patientURL: URL) {
        guard let vault else { return }
        let patients = patientURL.standardizedFileURL.deletingLastPathComponent()
        guard patients.lastPathComponent == "patients",
              patients.deletingLastPathComponent().standardizedFileURL == vault.url else { return }
        refreshConcepts()
    }

    private func settingsChanged() {
        let enabled = defaults.bool(forKey: AITextSettings.enabledKey)
        defer { textEnabled = enabled }
        if textEnabled && !enabled {
            cancelAll(message: "A IA de texto foi desativada; a atualização do resumo foi cancelada.")
        } else if !AITextSettings.backgroundWikiEnabled(defaults) {
            for (key, job) in jobs where job.background {
                jobs[key]?.cancelMessage = nil
                job.task?.cancel()
            }
        }
    }

    private func cancelAll(message: String?) {
        for (key, job) in jobs {
            jobs[key]?.cancelMessage = message
            job.task?.cancel()
        }
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.path }
}

extension EnvironmentValues {
    /// Tests give a screen its own jobs; the app uses the shared ones.
    @Entry var patientWikiJobs: PatientWikiJobs? = nil
}
