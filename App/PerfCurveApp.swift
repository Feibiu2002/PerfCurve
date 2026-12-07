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
    private(set) var report: RunReport?
    var message: String?
    var configuration: RunConfiguration? { run?.configuration }

    private var run: BenchmarkRun?
    private var session: UUID?
    @ObservationIgnored private var probe: DeviceProbe?
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var previousIdleTimer = false
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    func restore() async {
        guard !restored else { return }
        restored = true
        do {
            report = try await Task.detached(priority: .utility) { try RunFiles.latest() }.value
        } catch {
            message = error.localizedDescription
        }
        phase = .ready
    }

    func start(durationSeconds: Int, cpuEnabled: Bool, gpuEnabled: Bool) {
        guard phase == .ready, durationSeconds > 0, cpuEnabled || gpuEnabled,
              UIApplication.shared.applicationState == .active else { return }

        let id = UUID()
        let environment = RunEnvironment.capture()
        let configuration = RunConfiguration(
            durationSeconds: durationSeconds, cpuEnabled: cpuEnabled, gpuEnabled: gpuEnabled,
            display: environment.display ?? .fallback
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
            if let report { self.report = report }
            if let error { message = error }
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
            probe?.stop()
            probe = nil
            endBackgroundTask()
            run = nil
            session = nil
            phase = .ready
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask
        backgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }
}
