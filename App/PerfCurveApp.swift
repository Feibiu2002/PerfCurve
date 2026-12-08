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

    init() {
        // The model lives as long as the app, so the observers are never removed.
        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermalLevel = ThermalLevel.current }
        }
        // A run ends only when the app goes to the background, where it may not use the GPU. Popups
        // such as the AirPods card or Control Center only make the app inactive: it stays on screen
        // and keeps running. Notification Center covers the whole screen and does send the app to
        // the background. No queue, so the run stops before the system's background handling goes
        // on and no GPU work is committed after it.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.interrupt() }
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

    func interrupt() {
        guard let run else { return }
        if phase != .stopping {
            phase = .stopping
            run.stop(.inactive)
        }
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimer

        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save performance test") { [weak self] in
                self?.endBackgroundTask()
            }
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
