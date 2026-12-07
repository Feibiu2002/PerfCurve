import Darwin
import Foundation
import Metal
import UIKit

/// The hardware the app runs on, detected once per launch and saved with every run.
struct DeviceInfo: Codable, Sendable {
    enum Family: String, Codable, Sendable {
        case iPhone, iPad, mac, unknown
    }

    /// Hardware identifier such as "iPhone19,7". In the simulator, the simulated model's identifier.
    let modelIdentifier: String
    let modelName: String
    let family: Family
    let isSimulator: Bool
    /// Chip name reported by Metal, such as "A15" or "M4". Not recorded in the simulator.
    let chipName: String?
    let cpuCores: Int
    let performanceCores: Int?
    let efficiencyCores: Int?
    let memoryBytes: UInt64
    let systemVersion: String

    static let current = detect()

    var systemName: String {
        switch family {
        case .iPhone: "iOS"
        case .iPad: "iPadOS"
        case .mac: "macOS"
        case .unknown: "iOS"
        }
    }

    /// "iPhone 18 Pro Max (Simulator)" in the simulator, otherwise the model name.
    func displayName(_ t: AppLanguage) -> String {
        isSimulator ? t("device.simulator", modelName) : modelName
    }

    /// "iPhone 18 Pro Max  ·  A20 Pro  ·  iOS 27.2.1"
    func summary(_ t: AppLanguage) -> String {
        [displayName(t), chipName, "\(systemName) \(systemVersion)"]
            .compactMap { $0 }
            .joined(separator: "  ·  ")
    }

    /// "6-core CPU (2 performance + 4 efficiency)  ·  12 GB memory".
    /// Nil in the simulator, which reports the Mac's hardware.
    func hardwareSummary(_ t: AppLanguage) -> String? {
        guard !isSimulator else { return nil }
        let cpu = if let performanceCores, let efficiencyCores {
            t("device.cpuCoresSplit", cpuCores, performanceCores, efficiencyCores)
        } else {
            t("device.cpuCores", cpuCores)
        }
        let gigabytes = Int((Double(memoryBytes) / 1_073_741_824).rounded(.up))
        return "\(cpu)  ·  \(t("device.memory", gigabytes))"
    }

    private static func detect() -> DeviceInfo {
        let process = ProcessInfo.processInfo
        #if targetEnvironment(simulator)
        let isSimulator = true
        let identifier = process.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? machineIdentifier()
        let chipName: String? = nil  // Metal would report the Mac's GPU.
        #else
        let isSimulator = false
        let identifier = process.isiOSAppOnMac ? (sysctlString("hw.model") ?? "Mac") : machineIdentifier()
        let chipName = metalChipName()
        #endif

        let family: Family =
            if process.isiOSAppOnMac { .mac }
            else if identifier.hasPrefix("iPhone") { .iPhone }
            else if identifier.hasPrefix("iPad") { .iPad }
            else { .unknown }

        let twoCoreTypes = sysctlInt("hw.nperflevels") == 2
        let version = process.operatingSystemVersion
        let systemVersion = version.patchVersion > 0
            ? "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
            : "\(version.majorVersion).\(version.minorVersion)"

        return DeviceInfo(
            modelIdentifier: identifier,
            modelName: DeviceModels.names[identifier] ?? (family == .mac ? "Mac" : identifier),
            family: family,
            isSimulator: isSimulator,
            chipName: chipName,
            cpuCores: process.activeProcessorCount,
            performanceCores: twoCoreTypes ? sysctlInt("hw.perflevel0.physicalcpu") : nil,
            efficiencyCores: twoCoreTypes ? sysctlInt("hw.perflevel1.physicalcpu") : nil,
            memoryBytes: process.physicalMemory,
            systemVersion: systemVersion
        )
    }

    /// Metal names the GPU after its chip, for example "Apple A15 GPU".
    private static func metalChipName() -> String? {
        guard var name = MTLCreateSystemDefaultDevice()?.name else { return nil }
        if name.hasPrefix("Apple ") { name.removeFirst("Apple ".count) }
        if name.hasSuffix(" GPU") { name.removeLast(" GPU".count) }
        return name.isEmpty ? nil : name
    }

    private static func machineIdentifier() -> String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<Int32>.size else { return nil }
        return Int(value)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}

/// The screen the app runs on. The GPU workload renders at its native resolution.
struct DisplayInfo: Codable, Sendable {
    /// Native resolution in pixels, long side first, so the workload is the same in any orientation.
    let width: Int
    let height: Int
    let scale: Double
    let maximumFramesPerSecond: Int

    /// Used when no screen is available, such as before the first scene connects.
    static let fallback = DisplayInfo(width: 2_560, height: 1_440, scale: 2, maximumFramesPerSecond: 60)

    @MainActor
    static var current: DisplayInfo {
        let screen = UIApplication.shared.connectedScenes.lazy
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first
        guard let screen else { return fallback }
        let size = screen.nativeBounds.size
        let long = Int(max(size.width, size.height).rounded())
        let short = Int(min(size.width, size.height).rounded())
        guard long > 0, short > 0 else { return fallback }
        return DisplayInfo(
            width: long, height: short, scale: Double(screen.nativeScale),
            maximumFramesPerSecond: screen.maximumFramesPerSecond
        )
    }

    var megapixels: Double { Double(width * height) / 1_000_000 }
}

/// Conditions at the start of a run that change how hard the device can be pushed.
struct RunEnvironment: Codable, Sendable {
    let lowPowerMode: Bool
    let batteryState: String
    /// 0–1, nil when the system does not report it.
    let batteryLevel: Double?
    let thermalState: Int
    // Added in 3.0. Optional so that older run.json files still load.
    let display: DisplayInfo?

    @MainActor
    static func capture() -> RunEnvironment {
        let device = UIDevice.current
        let wasMonitoring = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        defer { device.isBatteryMonitoringEnabled = wasMonitoring }

        let state = switch device.batteryState {
        case .charging: "charging"
        case .full: "full"
        case .unplugged: "unplugged"
        default: "unknown"
        }
        let level = device.batteryLevel
        return RunEnvironment(
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            batteryState: state,
            batteryLevel: level >= 0 ? Double(level) : nil,
            thermalState: ThermalLevel.current,
            display: .current
        )
    }

    /// Settings worth pointing out before reading the results.
    func notes(_ t: AppLanguage) -> [String] {
        var notes: [String] = []
        if lowPowerMode { notes.append(t("environment.lowPowerMode")) }
        if batteryState == "charging" || batteryState == "full" { notes.append(t("environment.power")) }
        if thermalState >= 1 { notes.append(t("environment.warmStart", ThermalLevel.title(thermalState, t))) }
        return notes
    }
}

/// ProcessInfo.ThermalState as a number that can go in the CSV: 0 nominal … 3 critical.
enum ThermalLevel {
    static var current: Int {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        @unknown default: 3
        }
    }

    static func title(_ level: Int, _ t: AppLanguage) -> String {
        t("thermal.\(min(max(level, 0), 3))")
    }
}
