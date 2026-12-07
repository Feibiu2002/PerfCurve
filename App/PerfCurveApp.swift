import Charts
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
    enum Phase {
        case loading, ready, preparing, running, stopping

        var isBusy: Bool {
            switch self {
            case .loading, .ready: false
            case .preparing, .running, .stopping: true
            }
        }

        var title: String {
            switch self {
            case .loading: "正在读取记录"
            case .ready: "准备就绪"
            case .preparing: "正在准备负载"
            case .running: "测试进行中"
            case .stopping: "正在保存结果"
            }
        }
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
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save stress test") { [weak self] in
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

private enum TestDuration: String, CaseIterable, Identifiable {
    case twenty = "20 分钟"
    case sixty = "60 分钟"
    case custom = "自定义"

    var id: Self { self }
}

private enum DashboardColors {
    static let background = Color(red: 0.035, green: 0.048, blue: 0.087)
    static let panel = Color(red: 0.083, green: 0.105, blue: 0.166)
    static let border = Color.white.opacity(0.11)
    static let muted = Color(red: 0.64, green: 0.69, blue: 0.78)
    static let cpu = Color(red: 0.40, green: 0.91, blue: 0.77)
    static let gpu = Color(red: 0.58, green: 0.70, blue: 1.00)
}

private struct BenchmarkScreen: View {
    let model: BenchmarkModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var cpuEnabled = true
    @State private var gpuEnabled = true
    @State private var duration = TestDuration.twenty
    @State private var customMinutes = ""
    @FocusState private var editingDuration: Bool

    private let columns = [GridItem(.adaptive(minimum: 310), spacing: 14, alignment: .top)]

    /// iPhones in portrait (and narrow iPad windows) get tighter margins so cards keep their width.
    private var sideMargin: CGFloat { horizontalSizeClass == .compact ? 16 : 26 }

    private var minutes: Int? {
        switch duration {
        case .twenty: return 20
        case .sixty: return 60
        case .custom:
            guard let value = Int(customMinutes), (1...1_440).contains(value) else { return nil }
            return value
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if let configuration = model.configuration, model.phase.isBusy {
                    running(configuration)
                } else {
                    controls
                    if let report = model.report { reportView(report) }
                }
                Text("版本 \(AppVersion.display)  ·  负载 v\(RunConfiguration.currentWorkloadVersion)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(DashboardColors.muted)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("app-version")
            }
            .frame(maxWidth: 908)
            .padding(.horizontal, sideMargin)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background {
            DashboardColors.background
                .overlay(alignment: .topTrailing) {
                    RadialGradient(
                        colors: [DashboardColors.gpu.opacity(0.15), .clear],
                        center: .topTrailing, startRadius: 0, endRadius: 580
                    )
                }
                .ignoresSafeArea()
        }
        .tint(DashboardColors.cpu)
        .task { await model.restore() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.interrupt() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            model.interrupt()
        }
        .alert("测试记录", isPresented: Binding(
            get: { model.message != nil },
            set: { if !$0 { model.message = nil } }
        )) {
            Button("好", role: .cancel) { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }

    private var header: some View {
        let device = DeviceInfo.current
        return VStack(alignment: .leading, spacing: 7) {
            Text("性能曲线")
                .font(.system(.largeTitle, weight: .bold))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Text(device.summary)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DashboardColors.muted)
                .accessibilityIdentifier("device-summary")
            if let hardware = device.hardwareSummary {
                Text(hardware)
                    .font(.footnote)
                    .foregroundStyle(DashboardColors.muted)
                    .accessibilityIdentifier("device-hardware")
            }
        }
        .padding(.top, 8)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("测试负载")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 14) {
                loadToggle(
                    .cpu, icon: "cpu",
                    detail: "\(RunConfiguration.currentCPUWorkers) 线程 · NEON 浮点运算", enabled: $cpuEnabled
                )
                let display = DisplayInfo.current
                loadToggle(
                    .gpu, icon: "square.3.layers.3d",
                    detail: "\(String(display.width)) × \(String(display.height)) · 原生分辨率",
                    enabled: $gpuEnabled
                )
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("测试时长")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Picker("测试时长", selection: $duration) {
                    ForEach(TestDuration.allCases) { option in Text(option.rawValue).tag(option) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("test-duration")

                if duration == .custom {
                    HStack(spacing: 10) {
                        TextField("分钟（1–1440）", text: $customMinutes)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .focused($editingDuration)
                            .accessibilityIdentifier("custom-minutes")
                        // The iPhone number pad has no return key, so offer a way to put it away.
                        if editingDuration {
                            Button("完成") { editingDuration = false }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("dismiss-keyboard")
                        }
                    }
                }
            }
            .dashboardPanel()

            Button {
                guard let minutes else { return }
                editingDuration = false
                model.start(durationSeconds: minutes * 60, cpuEnabled: cpuEnabled, gpuEnabled: gpuEnabled)
            } label: {
                Label("开始测试", systemImage: "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 37)
                    .foregroundStyle(DashboardColors.background)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.phase != .ready || minutes == nil || (!cpuEnabled && !gpuEnabled))
            .accessibilityIdentifier("start-test")
        }
    }

    private func loadToggle(_ metric: RunMetric, icon: String, detail: String, enabled: Binding<Bool>) -> some View {
        Toggle(isOn: enabled) {
            VStack(alignment: .leading, spacing: 8) {
                Label(metric.title, systemImage: icon)
                    .font(.title3.bold())
                    .foregroundStyle(metric.color)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(DashboardColors.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(metric.color)
        .accessibilityIdentifier("\(metric.rawValue)-enabled")
        .dashboardPanel(tint: enabled.wrappedValue ? metric.color.opacity(0.38) : DashboardColors.border)
    }

    private func running(_ configuration: RunConfiguration) -> some View {
        let latest = model.samples.last
        let elapsed = latest?.elapsedSeconds ?? 0
        let total = Double(configuration.durationSeconds)

        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text(model.phase.title)
                    .font(.headline)
                    .foregroundStyle(DashboardColors.cpu)
                    .accessibilityIdentifier("test-phase")
                Text(timeLabel(elapsed))
                    .font(.system(size: 48, weight: .semibold, design: .monospaced))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .accessibilityLabel("已运行 \(timeLabel(elapsed))")
                ProgressView(value: min(elapsed, total), total: total)
                    .accessibilityLabel("测试进度")
                Text("目标 \(timeLabel(total))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(DashboardColors.muted)

                Divider().padding(.vertical, 3)
                LazyVGrid(columns: columns, spacing: 12) {
                    UtilizationReading(
                        title: "整机 CPU 占用率", percent: latest?.cpuSystemPercent, color: DashboardColors.cpu
                    )
                    if configuration.gpuEnabled {
                        UtilizationReading(
                            title: "本次 GPU 活跃率", percent: latest?.gpuActivePercent, color: DashboardColors.gpu
                        )
                        .accessibilityHint("根据本次压测的 Metal 命令执行时间估算")
                    }
                    ValueReading.thermal(title: "设备温度状态", level: latest?.thermalState)
                    let device = latest?.telemetry
                    UtilizationReading(
                        title: "本 App CPU 占用率", percent: device?.appCPUPercent, color: DashboardColors.cpu
                    )
                    ValueReading(
                        title: "界面帧率",
                        value: device?.uiFramesPerSecond.map { "\(number($0)) / \(maximumFPS) fps" }
                    )
                    ValueReading(title: "电量", value: device.flatMap(batteryText))
                    ValueReading(title: "App 内存", value: device?.appMemoryMB.map(memoryText))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dashboardPanel()

            Button(role: .destructive) {
                model.stop()
            } label: {
                Label("停止测试", systemImage: "stop.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 37)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(model.phase == .stopping)
            .accessibilityIdentifier("stop-test")

            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(RunMetric.allCases.filter { $0.isEnabled(in: configuration) }) { metric in
                    MetricCard(
                        metric: metric, samples: model.samples,
                        value: latest.flatMap { metric.throughput($0) },
                        gpuMilliseconds: metric == .gpu ? latest?.gpuMeanMilliseconds : nil
                    )
                }
            }
            CurveCard(samples: model.samples)
        }
    }

    private var maximumFPS: Int { DisplayInfo.current.maximumFramesPerSecond }

    private func reportView(_ report: RunReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("最近一次测试")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    let record = report.record
                    let reason = record.stopReason?.title ?? "已保存"
                    let duration = timeLabel(record.elapsedSeconds ?? 0)
                    Text("\(reason)  ·  \(duration)  ·  负载 v\(record.configuration.workloadVersion)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(DashboardColors.muted)
                    Text(recordContext(record))
                        .font(.footnote)
                        .foregroundStyle(DashboardColors.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("run-context")
                }
                Spacer()
                ShareLink(items: report.files) {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("export-report")
            }
            if report.medianCPUUsage != nil || report.medianGPUActivity != nil || report.peakThermalState != nil {
                LazyVGrid(columns: columns, spacing: 12) {
                    if let cpu = report.medianCPUUsage {
                        UtilizationReading(title: "整机 CPU 占用率中位数", percent: cpu, color: DashboardColors.cpu)
                    }
                    if let gpu = report.medianGPUActivity {
                        UtilizationReading(title: "本次 GPU 活跃率中位数", percent: gpu, color: DashboardColors.gpu)
                    }
                    if let thermal = report.peakThermalState {
                        ValueReading.thermal(title: "最高温度状态", level: thermal)
                    }
                }
                .dashboardPanel()
            }
            if let device = report.device {
                deviceSummary(device)
            }
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(RunMetric.allCases.filter { $0.isEnabled(in: report.record.configuration) }) { metric in
                    let statistics = report.throughput(for: metric)
                    let value = statistics?.end ?? statistics?.typical
                    MetricCard(
                        metric: metric, samples: report.chartSamples,
                        value: value,
                        gpuMilliseconds: nil,
                        retention: statistics?.retention,
                        period: statistics?.end == nil ? "全程中位数" : "末五分钟中位数",
                        detail: metric == .gpu ? gpuDetail(report.record.configuration, framesPerSecond: value) : nil
                    )
                }
            }
            CurveCard(samples: report.chartSamples)
        }
        .accessibilityIdentifier("run-report")
    }

    private func deviceSummary(_ device: DeviceSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("设备数据")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 12) {
                if let cpu = device.medianAppCPU {
                    UtilizationReading(title: "本 App CPU 占用率中位数", percent: cpu, color: DashboardColors.cpu)
                }
                if let fps = device.medianUIFramesPerSecond {
                    ValueReading(title: "界面帧率中位数", value: "\(number(fps)) fps")
                }
                if let memory = device.peakAppMemoryMB {
                    ValueReading(title: "App 内存峰值", value: memoryText(memory))
                }
                if let available = device.lowestAvailableMemoryMB {
                    ValueReading(title: "可用内存最低", value: memoryText(available))
                }
                if let start = device.batteryStart, let end = device.batteryEnd {
                    ValueReading(title: "电量", value: batteryChange(start: start, end: end))
                }
                if let drain = device.batteryDrainPerHour {
                    ValueReading(title: "耗电速度", value: "约 \(number(drain))% / 小时")
                }
                if let brightness = device.medianBrightness {
                    ValueReading(title: "屏幕亮度", value: "\(number(brightness))%")
                }
            }
            let changes = [
                device.powerChanged ? "测试中接入或断开了电源" : nil,
                device.lowPowerModeChanged ? "测试中切换了低电量模式" : nil
            ].compactMap { $0 }
            if !changes.isEmpty {
                Text(changes.joined(separator: "  ·  "))
                    .font(.footnote)
                    .foregroundStyle(.yellow)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dashboardPanel()
        .accessibilityIdentifier("device-summary-panel")
    }

    /// "2868 × 1320  ·  约 34.1 百万像素/秒". Pixel throughput compares GPUs across screen sizes.
    private func gpuDetail(_ configuration: RunConfiguration, framesPerSecond: Double?) -> String {
        let size = "\(String(configuration.gpuWidth)) × \(String(configuration.gpuHeight))"
        guard let framesPerSecond else { return size }
        let megapixels = framesPerSecond * Double(configuration.gpuPixelsPerFrame) / 1_000_000
        return "\(size)  ·  约 \(number(megapixels)) 百万像素/秒"
    }

    /// "iPhone 18 Pro Max  ·  v2.0 (4)  ·  连接电源". Records from 1.x carry only the hardware identifier.
    private func recordContext(_ record: RunRecord) -> String {
        let device = record.device.map { $0.isSimulator ? "\($0.modelName)（模拟器）" : $0.modelName }
            ?? DeviceModels.names[record.deviceModel] ?? record.deviceModel
        let version = record.appBuild.map { "v\(record.appVersion) (\($0))" } ?? "v\(record.appVersion)"
        return ([device, version] + (record.environment?.notes ?? [])).joined(separator: "  ·  ")
    }
}

private struct ValueReading: View {
    let title: String
    let value: String?
    var color: Color = .white

    static func thermal(title: String, level: Int?) -> ValueReading {
        let color: Color = switch level {
        case nil: DashboardColors.muted
        case 0?: DashboardColors.cpu
        case 1?: .yellow
        case 2?: .orange
        default: .red
        }
        return ValueReading(title: title, value: level.map(ThermalLevel.title), color: color)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(DashboardColors.muted)
            Spacer(minLength: 4)
            Text(value ?? "—")
                .font(.headline.monospacedDigit())
                .foregroundStyle(value == nil ? DashboardColors.muted : color)
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }
}

private struct UtilizationReading: View {
    let title: String
    let percent: Double?
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(DashboardColors.muted)
                Spacer(minLength: 4)
                Text(percent.map { "\(number($0))%" } ?? "—")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(color)
                    .contentTransition(.numericText())
            }
            ProgressView(value: percent ?? 0, total: 100)
                .tint(color)
                .opacity(percent == nil ? 0 : 1)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MetricCard: View {
    let metric: RunMetric
    let samples: [RunSample]
    let value: Double?
    let gpuMilliseconds: Double?
    var retention: Double?
    var period: String?
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(metric.title)
                .font(.headline)
                .foregroundStyle(metric.color)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(value.map { number($0) } ?? "—")
                    .font(.system(.title2, design: .monospaced).weight(.semibold))
                    .contentTransition(.numericText())
                Text(metric.unit)
                    .font(.caption)
                    .foregroundStyle(DashboardColors.muted)
                if let gpuMilliseconds {
                    Spacer(minLength: 5)
                    Text("\(number(gpuMilliseconds)) 毫秒/帧")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(DashboardColors.muted)
                }
            }
            if let period {
                Text(period)
                    .font(.caption)
                    .foregroundStyle(DashboardColors.muted)
            }
            if let detail {
                Text(detail)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DashboardColors.muted)
            }
            if let retention {
                Text("末段保持率 \(number(retention))%")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(metric.color)
            }
            CurveChart(samples: samples, unit: metric.unit, color: metric.color) { metric.throughput($0) }
                .accessibilityLabel("\(metric.title) 吞吐曲线")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dashboardPanel()
    }
}

/// A recorded series that the curve card can plot.
private enum CurveSeries: String, CaseIterable, Identifiable {
    case systemCPU, appCPU, gpuActive, uiFPS, thermal, battery, appMemory, availableMemory, brightness

    var id: Self { self }

    var title: String {
        switch self {
        case .systemCPU: "整机 CPU 占用率"
        case .appCPU: "本 App CPU 占用率"
        case .gpuActive: "GPU 活跃率"
        case .uiFPS: "界面帧率"
        case .thermal: "温度状态"
        case .battery: "电量"
        case .appMemory: "App 内存"
        case .availableMemory: "可用内存"
        case .brightness: "屏幕亮度"
        }
    }

    var unit: String {
        switch self {
        case .systemCPU, .appCPU, .gpuActive, .battery, .brightness: "%"
        case .uiFPS: "fps"
        case .thermal: "级"
        case .appMemory, .availableMemory: "MB"
        }
    }

    var color: Color {
        switch self {
        case .systemCPU, .appCPU: DashboardColors.cpu
        case .gpuActive, .uiFPS: DashboardColors.gpu
        case .thermal: .orange
        case .battery: .green
        case .appMemory, .availableMemory: .purple
        case .brightness: .yellow
        }
    }

    /// Fixed ranges keep percentages and the thermal scale from zooming in on noise.
    var range: ClosedRange<Double>? {
        switch self {
        case .systemCPU, .appCPU, .gpuActive, .battery, .brightness: 0...100
        case .thermal: 0...3
        case .uiFPS, .appMemory, .availableMemory: nil
        }
    }

    func value(_ sample: RunSample) -> Double? {
        switch self {
        case .systemCPU: sample.cpuSystemPercent
        case .appCPU: sample.telemetry?.appCPUPercent
        case .gpuActive: sample.gpuActivePercent
        case .uiFPS: sample.telemetry?.uiFramesPerSecond
        case .thermal: sample.thermalState.map(Double.init)
        case .battery: sample.telemetry?.batteryPercent
        case .appMemory: sample.telemetry?.appMemoryMB
        case .availableMemory: sample.telemetry?.availableMemoryMB
        case .brightness: sample.telemetry?.brightnessPercent
        }
    }
}

/// Plots any recorded series; the menu lists only the series this run has values for.
private struct CurveCard: View {
    let samples: [RunSample]
    @State private var selection = CurveSeries.uiFPS

    private var available: [CurveSeries] {
        CurveSeries.allCases.filter { series in samples.contains { series.value($0) != nil } }
    }

    var body: some View {
        let options = available
        if let series = options.contains(selection) ? selection : options.first {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("性能曲线")
                        .font(.headline)
                    Spacer()
                    Picker("曲线", selection: $selection) {
                        ForEach(options) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .tint(series.color)
                    .accessibilityIdentifier("curve-series")
                }
                CurveChart(samples: samples, unit: series.unit, color: series.color, range: series.range) {
                    series.value($0)
                }
                .accessibilityLabel("\(series.title) 曲线")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dashboardPanel()
            .onAppear { selection = series }
        }
    }
}

private struct CurveChart: View {
    let samples: [RunSample]
    let unit: String
    let color: Color
    var range: ClosedRange<Double>?
    let value: (RunSample) -> Double?

    /// From the start of the first sample to the last one, so the line fills the chart's width.
    private var timeDomain: ClosedRange<Double> {
        let start = samples.first.map { max(0, $0.elapsedSeconds - $0.intervalSeconds) } ?? 0
        let end = samples.last?.elapsedSeconds ?? 0
        return start...max(end, start + 1)
    }

    var body: some View {
        if samples.count >= 2 {
            Chart(samples) { sample in
                if let reading = value(sample) {
                    LineMark(
                        x: .value("经过时间", sample.elapsedSeconds),
                        y: .value(unit, reading)
                    )
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    if let seconds = value.as(Double.self) {
                        AxisValueLabel { Text(timeLabel(seconds)).monospacedDigit() }
                    }
                }
            }
            .chartXScale(domain: timeDomain)
            .chartYScale(domain: range ?? automaticRange)
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
            .frame(height: 115)
            .padding(.top, 3)
        }
    }

    /// Starts at zero like the fixed ranges, with headroom above the highest reading.
    private var automaticRange: ClosedRange<Double> {
        let highest = samples.compactMap(value).max() ?? 1
        return 0...max(1, highest * 1.15)
    }
}

private extension RunMetric {
    var color: Color { self == .cpu ? DashboardColors.cpu : DashboardColors.gpu }
}

private extension View {
    func dashboardPanel(tint: Color = DashboardColors.border) -> some View {
        padding(15)
            .background(DashboardColors.panel, in: .rect(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(tint, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

/// "850 MB" or "1.2 GB".
private func memoryText(_ megabytes: Double) -> String {
    megabytes >= 1_024 ? "\(number(megabytes / 1_024)) GB" : "\(Int(megabytes.rounded())) MB"
}

/// "86%" or "86% · 充电中".
private func batteryText(_ telemetry: Telemetry) -> String? {
    guard let percent = telemetry.batteryPercent else { return nil }
    return telemetry.isCharging ? "\(number(percent))%  ·  充电中" : "\(number(percent))%"
}

/// "100% → 92%（−8）".
private func batteryChange(start: Double, end: Double) -> String {
    let change = end - start
    guard abs(change) >= 0.5 else { return "\(number(end))%（无变化）" }
    let sign = change < 0 ? "−" : "+"
    return "\(number(start))% → \(number(end))%（\(sign)\(number(abs(change)))）"
}

private func number(_ reading: Double) -> String {
    reading.formatted(.number.precision(.fractionLength(0...1)))
}

private func timeLabel(_ elapsed: Double) -> String {
    let seconds = max(0, Int(elapsed))
    if seconds >= 3_600 {
        return String(format: "%02d:%02d:%02d", seconds / 3_600, (seconds / 60) % 60, seconds % 60)
    }
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
}
