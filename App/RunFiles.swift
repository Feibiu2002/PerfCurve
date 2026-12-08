import Darwin
import Foundation

enum AppVersion {
    static let marketing = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    /// "2.0 (4)"
    static var display: String { "\(marketing) (\(build))" }
}

struct RunConfiguration: Codable, Sendable {
    /// Bump whenever the work done per batch or frame changes, so results from different versions are not compared.
    /// v3: one CPU worker per core. v4: GPU frames at the screen's native resolution instead of 2560 × 1440.
    static let currentWorkloadVersion = 4
    /// One worker per core keeps every core busy, from 6-core iPhones to 10-core iPads.
    static var currentCPUWorkers: Int { max(1, DeviceInfo.current.cpuCores) }

    let durationSeconds: Int
    let cpuEnabled: Bool
    let gpuEnabled: Bool
    let cpuWorkers: Int
    let cpuMatrixSide: Int
    let gpuWidth: Int
    let gpuHeight: Int
    let gpuInFlight: Int
    let workloadVersion: Int
    /// Stop when the system reports a critical thermal state. Added in 3.2; nil in older records,
    /// which had no such stop.
    let thermalProtection: Bool?

    init(durationSeconds: Int, cpuEnabled: Bool, gpuEnabled: Bool, thermalProtection: Bool, display: DisplayInfo) {
        self.durationSeconds = durationSeconds
        self.cpuEnabled = cpuEnabled
        self.gpuEnabled = gpuEnabled
        self.thermalProtection = thermalProtection
        cpuWorkers = Self.currentCPUWorkers
        cpuMatrixSide = Int(stress_matrix_side)
        gpuWidth = display.width
        gpuHeight = display.height
        gpuInFlight = 3
        workloadVersion = Self.currentWorkloadVersion
    }

    /// Pixels drawn per GPU frame in each of its two passes. Throughput × this compares devices
    /// whose screens differ.
    var gpuPixelsPerFrame: Int { gpuWidth * gpuHeight }
}

enum StopReason: String, Codable, Sendable {
    /// `inactive`: the app stayed in the background for 20 seconds, or iOS ended its background
    /// time. Before 3.3 a run ended this way as soon as a popup such as Control Center or the
    /// AirPods card covered the app.
    /// `overheated`: thermal protection stopped the run at the critical thermal state.
    case completed, stopped, inactive, interrupted, failed, overheated

    func title(_ t: AppLanguage) -> String {
        t("stopReason.\(rawValue)")
    }
}

struct RunRecord: Codable, Sendable {
    let id: UUID
    let configuration: RunConfiguration
    /// Hardware identifier. Kept beside `device` so records from version 1.x still decode.
    let deviceModel: String
    let systemVersion: String
    let appVersion: String
    // Added in 2.0. Optional so that older run.json files still load.
    let appBuild: String?
    let device: DeviceInfo?
    let environment: RunEnvironment?
    let startedAt: Date
    var endedAt: Date?
    var elapsedSeconds: Double?
    var stopReason: StopReason?
    var cpuChecksum: UInt32?
    var error: String?
}

struct RunSample: Identifiable, Sendable {
    var id: Double { elapsedSeconds }
    let elapsedSeconds: Double
    let intervalSeconds: Double
    let cpuBatches: UInt64?
    let gpuFrames: UInt64?
    let gpuMeanMilliseconds: Double?
    let cpuSystemPercent: Double?
    let gpuActivePercent: Double?
    let gpuActiveThrough: Double?
    /// ThermalLevel at the end of the interval: 0 normal … 3 critical.
    let thermalState: Int?
    /// Battery, memory, screen and UI readings. Nil in rows written before 3.0.
    let telemetry: Telemetry?

    static let header = "elapsed_s,interval_s,cpu_batches,gpu_frames,gpu_mean_ms,cpu_system_pct,gpu_test_active_pct,gpu_active_window_end_s,thermal_state,"
        + Telemetry.csvHeader + "\n"

    var csvLine: String {
        let columns = [
            Self.decimal(elapsedSeconds),
            Self.decimal(intervalSeconds),
            cpuBatches.map { String($0) } ?? "",
            gpuFrames.map { String($0) } ?? "",
            gpuMeanMilliseconds.map(Self.decimal) ?? "",
            cpuSystemPercent.map(Self.decimal) ?? "",
            gpuActivePercent.map(Self.decimal) ?? "",
            gpuActiveThrough.map(Self.decimal) ?? "",
            thermalState.map { String($0) } ?? ""
        ] + (telemetry ?? Telemetry()).csvColumns
        return columns.joined(separator: ",") + "\n"
    }

    init(
        elapsedSeconds: Double, intervalSeconds: Double, cpuBatches: UInt64?,
        gpuFrames: UInt64?, gpuMeanMilliseconds: Double?, cpuSystemPercent: Double? = nil,
        gpuActivePercent: Double? = nil, gpuActiveThrough: Double? = nil, thermalState: Int? = nil,
        telemetry: Telemetry? = nil
    ) {
        self.elapsedSeconds = elapsedSeconds
        self.intervalSeconds = intervalSeconds
        self.cpuBatches = cpuBatches
        self.gpuFrames = gpuFrames
        self.gpuMeanMilliseconds = gpuMeanMilliseconds
        self.cpuSystemPercent = cpuSystemPercent
        self.gpuActivePercent = gpuActivePercent
        self.gpuActiveThrough = gpuActiveThrough
        self.thermalState = thermalState
        self.telemetry = telemetry
    }

    /// Reads rows written by every version: 5 columns (1.0), 8 (1.1–1.2), 9 (2.0) and 17 (3.0).
    init?(csvLine: Substring) {
        let fields = csvLine.split(separator: ",", omittingEmptySubsequences: false)
        guard [5, 8, 9, 9 + Telemetry.csvColumnCount].contains(fields.count),
              let elapsed = Double(fields[0]), elapsed.isFinite,
              let interval = Double(fields[1]), interval.isFinite, interval > 0 else { return nil }
        let hasUsage = fields.count >= 8
        let hasThermal = fields.count >= 9
        self.init(
            elapsedSeconds: elapsed,
            intervalSeconds: interval,
            cpuBatches: UInt64(fields[2]),
            gpuFrames: UInt64(fields[3]),
            gpuMeanMilliseconds: Double(fields[4]),
            cpuSystemPercent: hasUsage ? Self.parsePercent(fields[5]) : nil,
            gpuActivePercent: hasUsage ? Self.parsePercent(fields[6]) : nil,
            gpuActiveThrough: hasUsage ? Double(fields[7]) : nil,
            thermalState: hasThermal ? Int(fields[8]).flatMap { (0...3).contains($0) ? $0 : nil } : nil,
            telemetry: fields.count > 9 ? Telemetry(csvColumns: fields[9...]) : nil
        )
    }

    private static func parsePercent(_ field: Substring) -> Double? {
        guard let value = Double(field), (0...100).contains(value) else { return nil }
        return value
    }

    private static func decimal(_ value: Double) -> String {
        String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

enum RunMetric: String, Identifiable, CaseIterable, Sendable {
    case cpu, gpu

    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    func unit(_ t: AppLanguage) -> String { t("unit.\(rawValue)") }

    func isEnabled(in configuration: RunConfiguration) -> Bool {
        self == .cpu ? configuration.cpuEnabled : configuration.gpuEnabled
    }

    /// The last sample of a run can cover only a few milliseconds, where whole batches and frames
    /// make the rate meaningless (usually 0). Such samples stay in the CSV but have no rate.
    static let minimumRateInterval = 0.5

    func throughput(_ sample: RunSample) -> Double? {
        guard sample.intervalSeconds >= Self.minimumRateInterval else { return nil }
        let count = self == .cpu ? sample.cpuBatches : sample.gpuFrames
        return count.map { Double($0) / sample.intervalSeconds }
    }

    /// Both runs ran this load with the same workload version, so their work per batch or per
    /// pixel matches.
    func sharesWorkload(_ first: RunConfiguration, _ second: RunConfiguration) -> Bool {
        isEnabled(in: first) && isEnabled(in: second) && first.workloadVersion == second.workloadVersion
    }

    /// Batches or frames per second from the two runs can be compared directly. GPU frames also
    /// need the same resolution; across resolutions, compare megapixels per second instead.
    func isComparable(_ first: RunConfiguration, _ second: RunConfiguration) -> Bool {
        sharesWorkload(first, second)
            && (self == .cpu || (first.gpuWidth == second.gpuWidth && first.gpuHeight == second.gpuHeight))
    }
}

struct RunReport: Identifiable, Sendable {
    struct Throughput: Sendable {
        let typical: Double?
        let initial: Double?
        let end: Double?

        var retention: Double? {
            guard let initial, let end, initial > 0 else { return nil }
            return 100 * end / initial
        }
    }

    var id: UUID { record.id }
    let record: RunRecord
    let chartSamples: [RunSample]
    let cpu: Throughput?
    let gpu: Throughput?
    let medianCPUUsage: Double?
    let medianGPUActivity: Double?
    let peakThermalState: Int?
    let device: DeviceSummary?
    let files: [URL]

    init(record: RunRecord, samples: [RunSample], files: [URL]) {
        self.record = record
        self.files = files
        // Keep the full samples in CSV and limit the number of points that Charts lays out.
        let step = max(1, (samples.count + 599) / 600)
        var points = stride(from: 0, to: samples.count, by: step).map { samples[$0] }
        if let last = samples.last, last.id != points.last?.id { points.append(last) }
        chartSamples = points
        cpu = Self.statistics(.cpu, record: record, samples: samples)
        gpu = Self.statistics(.gpu, record: record, samples: samples)
        medianCPUUsage = Self.median(samples.compactMap(\.cpuSystemPercent))
        medianGPUActivity = Self.median(samples.compactMap(\.gpuActivePercent))
        peakThermalState = samples.compactMap(\.thermalState).max()
        device = DeviceSummary(samples: samples)
    }

    func throughput(for metric: RunMetric) -> Throughput? {
        metric == .cpu ? cpu : gpu
    }

    private static func statistics(
        _ metric: RunMetric, record: RunRecord, samples: [RunSample]
    ) -> Throughput? {
        guard metric.isEnabled(in: record.configuration) else { return nil }
        let typical = median(samples.compactMap { metric.throughput($0) })
        guard let duration = samples.last?.elapsedSeconds, duration >= 360 else {
            return Throughput(typical: typical, initial: nil, end: nil)
        }

        var initial: [Double] = []
        var end: [Double] = []
        for sample in samples {
            guard let throughput = metric.throughput(sample) else { continue }
            let midpoint = sample.elapsedSeconds - sample.intervalSeconds / 2
            if midpoint < 60 {
                initial.append(throughput)
            } else if midpoint >= duration - 300 {
                end.append(throughput)
            }
        }
        return Throughput(typical: typical, initial: median(initial), end: median(end))
    }

    fileprivate static func median(_ readings: [Double]) -> Double? {
        guard !readings.isEmpty else { return nil }
        let sorted = readings.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}

/// What the device readings did over a run. Nil for runs recorded before 3.0.
struct DeviceSummary: Sendable {
    let medianUIFramesPerSecond: Double?
    let medianAppCPU: Double?
    let peakAppMemoryMB: Double?
    let lowestAvailableMemoryMB: Double?
    let medianBrightness: Double?
    let batteryStart: Double?
    let batteryEnd: Double?
    /// Percentage points per hour. Only for runs of 10 minutes or more on battery power.
    let batteryDrainPerHour: Double?
    /// Power was connected or disconnected during the run.
    let powerChanged: Bool
    /// Low Power Mode was turned on or off during the run.
    let lowPowerModeChanged: Bool

    init?(samples: [RunSample]) {
        let readings = samples.compactMap(\.telemetry)
        guard !readings.isEmpty else { return nil }
        medianUIFramesPerSecond = RunReport.median(readings.compactMap(\.uiFramesPerSecond))
        medianAppCPU = RunReport.median(readings.compactMap(\.appCPUPercent))
        peakAppMemoryMB = readings.compactMap(\.appMemoryMB).max()
        lowestAvailableMemoryMB = readings.compactMap(\.availableMemoryMB).min()
        medianBrightness = RunReport.median(readings.compactMap(\.brightnessPercent))

        let battery = readings.compactMap(\.batteryPercent)
        batteryStart = battery.first
        batteryEnd = battery.last
        let charging = readings.compactMap { $0.batteryState == nil || $0.batteryState == "unknown" ? nil : $0.isCharging }
        powerChanged = Set(charging).count > 1
        lowPowerModeChanged = Set(readings.compactMap(\.lowPowerMode)).count > 1

        let duration = samples.last?.elapsedSeconds ?? 0
        if let start = battery.first, let end = battery.last, duration >= 600,
           !charging.contains(true) {
            batteryDrainPerHour = (start - end) / (duration / 3_600)
        } else {
            batteryDrainPerHour = nil
        }
    }
}

/// A saved run as the history lists it, before its samples are read.
struct RunEntry: Identifiable, Sendable {
    var id: UUID { record.id }
    let record: RunRecord
    let folder: URL
}

// One run owns one file handle. All mutations happen on the run's serial queue.
final class RunFiles {
    private let folder: URL
    private let handle: FileHandle
    private var pending = Data()
    private var pendingRows = 0

    private var recordURL: URL { folder.appending(path: "run.json") }
    private var sampleURL: URL { folder.appending(path: "samples.csv") }
    private(set) var record: RunRecord

    init(configuration: RunConfiguration, environment: RunEnvironment) throws {
        let device = DeviceInfo.current
        record = RunRecord(
            id: UUID(), configuration: configuration, deviceModel: device.modelIdentifier,
            systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            appVersion: AppVersion.marketing, appBuild: AppVersion.build,
            device: device, environment: environment,
            startedAt: .now
        )
        let root = try Self.root()
        folder = root.appending(path: record.id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let csv = folder.appending(path: "samples.csv")
        try Data(RunSample.header.utf8).write(to: csv, options: .atomic)
        handle = try FileHandle(forWritingTo: csv)
        try handle.seekToEnd()
        try Self.write(record, to: recordURL)
    }

    func append(_ sample: RunSample) throws {
        pending.append(contentsOf: sample.csvLine.utf8)
        pendingRows += 1
        if pendingRows >= 5 { try flush() }
    }

    func finish(reason: StopReason, elapsed: Double, checksum: UInt32?, error: String?) throws -> RunReport {
        var finalReason = reason
        var finalError = error
        do {
            try flush()
            try handle.synchronize()
        } catch {
            finalReason = .failed
            finalError = error.localizedDescription
        }
        try? handle.close()

        record.stopReason = finalReason
        record.elapsedSeconds = elapsed
        record.cpuChecksum = checksum
        record.endedAt = .now
        record.error = finalError
        try Self.write(record, to: recordURL)
        return try Self.report(record: record, recordURL: recordURL, sampleURL: sampleURL)
    }

    /// Every saved run, newest first. Reads only each run's run.json, so listing stays quick.
    /// Call only while no run is in progress: an unfinished record reads as interrupted.
    static func entries() throws -> [RunEntry] {
        let folders = try FileManager.default.contentsOfDirectory(
            at: root(), includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )
        return folders.compactMap { folder -> RunEntry? in
            guard let data = try? Data(contentsOf: folder.appending(path: "run.json")),
                  let record = try? decoder().decode(RunRecord.self, from: data) else { return nil }
            return RunEntry(record: record, folder: folder)
        }
        .sorted { $0.record.startedAt > $1.record.startedAt }
    }

    /// Loads a saved run's samples. A run that never finished, because the app was closed or
    /// crashed, is marked as interrupted at its last complete sample.
    static func report(_ entry: RunEntry) throws -> RunReport {
        var record = entry.record
        let recordURL = entry.folder.appending(path: "run.json")
        let sampleURL = entry.folder.appending(path: "samples.csv")
        if record.stopReason == nil { try discardPartialRow(at: sampleURL) }
        let samples = try readSamples(at: sampleURL)

        if record.stopReason == nil {
            let elapsed = samples.last?.elapsedSeconds ?? 0
            record.stopReason = .interrupted
            record.elapsedSeconds = elapsed
            record.endedAt = record.startedAt.addingTimeInterval(elapsed)
            try write(record, to: recordURL)
        }
        return RunReport(record: record, samples: samples, files: [sampleURL, recordURL])
    }

    /// Permanently removes a saved run's folder.
    static func delete(_ entry: RunEntry) throws {
        try FileManager.default.removeItem(at: entry.folder)
    }

    private func flush() throws {
        guard !pending.isEmpty else { return }
        let start = try handle.offset()
        do {
            try handle.write(contentsOf: pending)
        } catch {
            try? handle.truncate(atOffset: start)
            try? handle.seek(toOffset: start)
            throw error
        }
        pending.removeAll(keepingCapacity: true)
        pendingRows = 0
    }

    private static func root() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let root = support.appending(path: "StressTestRuns", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func write(_ record: RunRecord, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: url, options: .atomic)
    }

    private static func report(record: RunRecord, recordURL: URL, sampleURL: URL) throws -> RunReport {
        let samples = try readSamples(at: sampleURL)
        return RunReport(record: record, samples: samples, files: [sampleURL, recordURL])
    }

    private static func discardPartialRow(at url: URL) throws {
        let data = try Data(contentsOf: url)
        guard data.last != 0x0A else { return }
        let intact = data.lastIndex(of: 0x0A).map { data.prefix(through: $0) } ?? Data(RunSample.header.utf8)
        try intact.write(to: url, options: .atomic)
    }

    private static func readSamples(at url: URL) throws -> [RunSample] {
        let contents = try String(contentsOf: url, encoding: .utf8)
        let lines = contents.split(separator: "\n")
        let completeLines = contents.hasSuffix("\n") ? lines[...] : lines.dropLast()
        var samples: [RunSample] = []
        for line in completeLines.dropFirst() {
            if let sample = RunSample(csvLine: line),
               sample.elapsedSeconds > (samples.last?.elapsedSeconds ?? 0) {
                samples.append(sample)
            }
        }
        return samples
    }
}
