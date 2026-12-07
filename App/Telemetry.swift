import Darwin
import Foundation
import os
import QuartzCore
import Synchronization
import UIKit

/// Device readings from public iOS APIs, recorded with every sample.
///
/// iOS does not let apps read battery temperature, current or power draw, CPU or GPU clock speeds,
/// chip temperatures, or how busy the GPU is overall. The closest public signals are the thermal
/// state, battery level, this app's own CPU time, and the Metal timings the workload records.
struct Telemetry: Sendable {
    /// This app's CPU time as a share of all cores, 0–100.
    var appCPUPercent: Double?
    /// This app's memory footprint, the figure iOS uses to decide when to terminate it.
    var appMemoryMB: Double?
    /// How much more memory this app could use before iOS terminates it.
    var availableMemoryMB: Double?
    /// 0–100. iOS may report it in steps of 1 % or 5 %.
    var batteryPercent: Double?
    /// "charging", "full", "unplugged" or "unknown".
    var batteryState: String?
    var lowPowerMode: Bool?
    /// Screen brightness setting, 0–100.
    var brightnessPercent: Double?
    /// Frames the app's main thread delivered in the interval, per second.
    var uiFramesPerSecond: Double?

    static let csvHeader = "app_cpu_pct,app_memory_mb,available_memory_mb,battery_pct,battery_state,low_power_mode,brightness_pct,ui_fps"
    static let csvColumnCount = 8

    var csvColumns: [String] {
        [
            appCPUPercent.map(Self.decimal) ?? "",
            appMemoryMB.map(Self.decimal) ?? "",
            availableMemoryMB.map(Self.decimal) ?? "",
            batteryPercent.map(Self.decimal) ?? "",
            batteryState ?? "",
            lowPowerMode.map { $0 ? "1" : "0" } ?? "",
            brightnessPercent.map(Self.decimal) ?? "",
            uiFramesPerSecond.map(Self.decimal) ?? ""
        ]
    }

    init(
        appCPUPercent: Double? = nil, appMemoryMB: Double? = nil, availableMemoryMB: Double? = nil,
        batteryPercent: Double? = nil, batteryState: String? = nil, lowPowerMode: Bool? = nil,
        brightnessPercent: Double? = nil, uiFramesPerSecond: Double? = nil
    ) {
        self.appCPUPercent = appCPUPercent
        self.appMemoryMB = appMemoryMB
        self.availableMemoryMB = availableMemoryMB
        self.batteryPercent = batteryPercent
        self.batteryState = batteryState
        self.lowPowerMode = lowPowerMode
        self.brightnessPercent = brightnessPercent
        self.uiFramesPerSecond = uiFramesPerSecond
    }

    init(csvColumns fields: ArraySlice<Substring>) {
        let values = Array(fields)
        func number(_ index: Int) -> Double? {
            guard index < values.count, let value = Double(values[index]), value.isFinite, value >= 0 else { return nil }
            return value
        }
        let state = values.count > 4 && !values[4].isEmpty ? String(values[4]) : nil
        self.init(
            appCPUPercent: number(0).map { min($0, 100) },
            appMemoryMB: number(1),
            availableMemoryMB: number(2),
            batteryPercent: number(3).map { min($0, 100) },
            batteryState: state,
            lowPowerMode: values.count > 5 ? (values[5] == "1" ? true : values[5] == "0" ? false : nil) : nil,
            brightnessPercent: number(6).map { min($0, 100) },
            uiFramesPerSecond: number(7)
        )
    }

    var isCharging: Bool { batteryState == "charging" || batteryState == "full" }

    private static func decimal(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

/// Readings that only the main thread can take, shared with the run's sampling queue.
final class MainThreadReadings: Sendable {
    struct Values: Sendable {
        var batteryPercent: Double?
        var batteryState = "unknown"
        var brightnessPercent: Double?
    }

    let values = Mutex(Values())
    /// Display link callbacks since the sampling queue last read it.
    let frames = Atomic(0)
}

/// Counts the frames the main thread delivers and keeps battery and brightness readings current
/// while a run is in progress.
@MainActor
final class DeviceProbe: NSObject {
    let readings = MainThreadReadings()
    private var displayLink: CADisplayLink?
    private var lastRefresh: CFTimeInterval = 0
    private var wasMonitoringBattery = false
    private weak var screen: UIScreen?

    func start() {
        guard displayLink == nil else { return }
        let device = UIDevice.current
        wasMonitoringBattery = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        screen = UIApplication.shared.connectedScenes.lazy
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first
        refresh()

        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        let maximum = Float(screen?.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: maximum, maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        UIDevice.current.isBatteryMonitoringEnabled = wasMonitoringBattery
    }

    @objc private func frame(_ link: CADisplayLink) {
        readings.frames.add(1, ordering: .relaxed)
        if link.timestamp - lastRefresh >= 1 {
            lastRefresh = link.timestamp
            refresh()
        }
    }

    private func refresh() {
        let device = UIDevice.current
        let level = device.batteryLevel
        let state = switch device.batteryState {
        case .charging: "charging"
        case .full: "full"
        case .unplugged: "unplugged"
        default: "unknown"
        }
        let brightness = screen.map { Double($0.brightness) * 100 }
        readings.values.withLock {
            $0.batteryPercent = level >= 0 ? Double(level) * 100 : nil
            $0.batteryState = state
            $0.brightnessPercent = brightness
        }
    }
}

/// Reads telemetry for one sample. Used only on the run's sampling queue.
struct TelemetrySampler {
    private let readings: MainThreadReadings
    private var previousCPUSeconds: Double?

    init(readings: MainThreadReadings) {
        self.readings = readings
    }

    /// Call when the run starts so the first sample covers only the run.
    mutating func reset() {
        previousCPUSeconds = Self.processCPUSeconds()
        readings.frames.store(0, ordering: .relaxed)
    }

    mutating func read(interval: Double) -> Telemetry {
        let cpuSeconds = Self.processCPUSeconds()
        defer { previousCPUSeconds = cpuSeconds }
        let frames = readings.frames.exchange(0, ordering: .relaxed)
        let main = readings.values.withLock { $0 }
        // Rates over a few milliseconds, as at the end of a run, are noise.
        let hasRate = interval >= RunMetric.minimumRateInterval

        var appCPU: Double?
        if hasRate, let cpuSeconds, let previousCPUSeconds {
            let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
            appCPU = min(100, max(0, 100 * (cpuSeconds - previousCPUSeconds) / (interval * cores)))
        }
        return Telemetry(
            appCPUPercent: appCPU,
            appMemoryMB: Self.memoryFootprint().map { Double($0) / 1_048_576 },
            availableMemoryMB: Self.availableMemory().map { Double($0) / 1_048_576 },
            batteryPercent: main.batteryPercent,
            batteryState: main.batteryState,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            brightnessPercent: main.brightnessPercent,
            uiFramesPerSecond: hasRate ? Double(frames) / interval : nil
        )
    }

    private static func processCPUSeconds() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private static func memoryFootprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { words in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), words, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }

    private static func availableMemory() -> Int? {
        let available = os_proc_available_memory()
        return available > 0 ? available : nil
    }
}
