import SwiftUI
import UIKit

@main
struct PerfCurveApp: App {
    @State private var model = BenchmarkModel()

    var body: some Scene {
        WindowGroup {
            BenchmarkScreen(model: model)
                .preferredColorScheme(.dark)
        }
    }
}

@MainActor
@Observable
final class BenchmarkModel {
    enum Phase: String {
        case loading, ready, preparing, running, stopping

        var isBusy: Bool {
            switch self {
            case .loading, .ready: false
            case .preparing, .running, .stopping: true
            }
        }

        func title(_ t: AppLanguage) -> String { t("phase.\(rawValue)") }
    }

    private(set) var phase: Phase = .loading
    private(set) var samples: [RunSample] = []
    /// The run the report shows: the latest one unless another was picked from the history.
    private(set) var report: RunReport?
    /// A saved run drawn beside the report's, kept across new runs so it can serve as a baseline.
    private(set) var comparison: RunReport?
    /// Saved runs, newest first.
    private(set) var history: [RunEntry] = []
    /// The newest saved run. Set as soon as a run finishes, before the history is read again.
    private(set) var latestID: UUID?
    /// The current ThermalLevel, kept up to date so a run is not offered while the device is critical.
    private(set) var thermalLevel = ThermalLevel.current
    var message: String?
    var configuration: RunConfiguration? { run?.configuration }

    private var run: BenchmarkRun?
    private var session: UUID?
    @ObservationIgnored private var probe: DeviceProbe?
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var previousIdleTimer = false
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var backgroundDeadline: Task<Void, Never>?

    /// How long a run waits in the background before it ends: enough to dismiss the AirPods card,
    /// which sends the app there, and well within the time iOS gives a background task.
    private static let backgroundGrace = Duration.seconds(20)

    init() {
        // The model lives as long as the app, so the observers are never removed.
        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermalLevel = ThermalLevel.current }
        }
        // Control Center only makes the app inactive, which changes nothing. iOS refuses GPU work in
        // the background, and on iPadOS 27 the AirPods card sends the app there for a few seconds,
        // so the GPU pauses there and the run ends only if the app stays away. No queue, so the GPU
        // pauses before the system's background handling goes on.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.enterBackground() }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.enterForeground() }
        }
    }

    func restore() async {
        guard !restored else { return }
        restored = true
        do {
            let (entries, latest) = try await Task.detached(priority: .utility) {
                let entries = try RunFiles.entries()
                return (entries, try entries.first.map { try RunFiles.report($0) })
            }.value
            history = entries
            latestID = entries.first?.id
            report = latest
        } catch {
            message = error.localizedDescription
        }
        phase = .ready
    }

    // History actions read and delete run folders, so they wait while a run is writing one.

    func refreshHistory() async {
        guard phase == .ready else { return }
        do {
            history = try await Task.detached(priority: .userInitiated) { try RunFiles.entries() }.value
            latestID = history.first?.id
        } catch {
            message = error.localizedDescription
        }
    }

    func show(_ entry: RunEntry) async {
        guard phase == .ready, let loaded = await load(entry) else { return }
        report = loaded
        if comparison?.id == loaded.id { comparison = nil }
    }

    func compare(with entry: RunEntry) async {
        guard phase == .ready, entry.id != report?.id, let loaded = await load(entry) else { return }
        comparison = loaded
    }

    func clearComparison() {
        comparison = nil
    }

    func delete(_ entry: RunEntry) async {
        guard phase == .ready else { return }
        do {
            try await Task.detached(priority: .userInitiated) { try RunFiles.delete(entry) }.value
        } catch {
            message = error.localizedDescription
            return
        }
        history.removeAll { $0.id == entry.id }
        latestID = history.first?.id
        if comparison?.id == entry.id { comparison = nil }
        if report?.id == entry.id {
            report = nil
            if let latest = history.first { report = await load(latest) }
        }
    }

    private func load(_ entry: RunEntry) async -> RunReport? {
        do {
            return try await Task.detached(priority: .userInitiated) { try RunFiles.report(entry) }.value
        } catch {
            message = error.localizedDescription
            return nil
        }
    }

    func start(durationSeconds: Int, cpuEnabled: Bool, gpuEnabled: Bool, thermalProtection: Bool) {
        thermalLevel = ThermalLevel.current
        guard phase == .ready, durationSeconds > 0, cpuEnabled || gpuEnabled,
              !(thermalProtection && thermalLevel >= 3),
              UIApplication.shared.applicationState == .active else { return }

        let id = UUID()
        let environment = RunEnvironment.capture()
        let configuration = RunConfiguration(
            durationSeconds: durationSeconds, cpuEnabled: cpuEnabled, gpuEnabled: gpuEnabled,
            thermalProtection: thermalProtection, display: environment.display ?? .fallback
        )
        let nextProbe = DeviceProbe()
        nextProbe.start()
        probe = nextProbe
        let nextRun = BenchmarkRun(
            configuration: configuration, environment: environment, readings: nextProbe.readings
        ) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.receive(event, id: id)
            }
        }
        run = nextRun
        session = id
        samples = []
        phase = .preparing
        previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        nextRun.start()
    }

    func stop() {
        guard let run, phase == .running || phase == .preparing else { return }
        phase = .stopping
        run.stop(.stopped)
    }

    private func enterBackground() {
        guard let run else { return }
        // A run that is already stopping needs the time as well, to finish saving.
        beginBackgroundTask()
        guard phase == .preparing || phase == .running else { return }
        run.pauseGPU()
        let id = session
        backgroundDeadline?.cancel()
        backgroundDeadline = Task { [weak self] in
            try? await Task.sleep(for: Self.backgroundGrace)
            guard !Task.isCancelled, let self, self.session == id else { return }
            self.interrupt()
        }
    }

    private func enterForeground() {
        backgroundDeadline?.cancel()
        backgroundDeadline = nil
        guard let run, phase == .preparing || phase == .running else { return }
        run.resumeGPU()
        endBackgroundTask()
    }

    /// Ends a run the app left in the background. The background task keeps the app running
    /// until the run is saved.
    private func interrupt() {
        guard let run else { return }
        if phase != .stopping {
            phase = .stopping
            run.stop(.inactive)
        }
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
        beginBackgroundTask()
    }

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Performance test") { [weak self] in
            // Out of background time: end the run so it is saved as far as it got, then let the
            // app suspend. It finishes writing when the app runs again.
            self?.interrupt()
            self?.endBackgroundTask()
        }
    }

    private func receive(_ event: BenchmarkRun.Event, id: UUID) {
        guard id == session else { return }
        switch event {
        case .started:
            if phase == .preparing { phase = .running }
        case .sample(let samples):
            self.samples = samples
        case .finished(let report, let error):
            if let report {
                self.report = report
                latestID = report.id
            }
            if let error { message = error }
            // A run that protection just stopped should not be offered again until the device cools.
            thermalLevel = ThermalLevel.current
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
            probe?.stop()
            probe = nil
            backgroundDeadline?.cancel()
            backgroundDeadline = nil
            endBackgroundTask()
            run = nil
            session = nil
            phase = .ready
            Task { await refreshHistory() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask
        backgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }
}
