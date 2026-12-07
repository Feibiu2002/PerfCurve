import Charts
import SwiftUI
import UIKit

private enum TestDuration: String, CaseIterable, Identifiable {
    case twenty, sixty, custom

    var id: Self { self }

    func title(_ t: AppLanguage) -> String { t("duration.\(rawValue)") }
}

private enum DashboardColors {
    static let background = Color(red: 0.035, green: 0.048, blue: 0.087)
    static let panel = Color(red: 0.083, green: 0.105, blue: 0.166)
    static let border = Color.white.opacity(0.11)
    static let muted = Color(red: 0.64, green: 0.69, blue: 0.78)
    static let cpu = Color(red: 0.40, green: 0.91, blue: 0.77)
    static let gpu = Color(red: 0.58, green: 0.70, blue: 1.00)
}

struct BenchmarkScreen: View {
    let model: BenchmarkModel
    @AppStorage(AppLanguage.storageKey) private var language = AppLanguage.standard
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var cpuEnabled = true
    @State private var gpuEnabled = true
    @State private var duration = TestDuration.twenty
    @State private var customMinutes = ""
    @FocusState private var editingDuration: Bool

    private let columns = [GridItem(.adaptive(minimum: 310), spacing: 14, alignment: .top)]

    private var t: AppLanguage { language }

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
                Text(t("footer.version", AppVersion.display, RunConfiguration.currentWorkloadVersion))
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
        .environment(\.language, language)
        .environment(\.locale, language.locale)
        .task { await model.restore() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.interrupt() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            model.interrupt()
        }
        .alert(t("alert.title"), isPresented: Binding(
            get: { model.message != nil },
            set: { if !$0 { model.message = nil } }
        )) {
            Button(t("common.ok"), role: .cancel) { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }

    private var header: some View {
        let device = DeviceInfo.current
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 12) {
                Text(t("app.name"))
                    .font(.system(.largeTitle, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                languageMenu
            }
            Text(device.summary(t))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DashboardColors.muted)
                .accessibilityIdentifier("device-summary")
            if let hardware = device.hardwareSummary(t) {
                Text(hardware)
                    .font(.footnote)
                    .foregroundStyle(DashboardColors.muted)
                    .accessibilityIdentifier("device-hardware")
            }
        }
        .padding(.top, 8)
    }

    private var languageMenu: some View {
        Menu {
            Picker(t("language.title"), selection: $language) {
                ForEach(AppLanguage.allCases) { option in
                    Text(option.nativeName).tag(option)
                }
            }
        } label: {
            Label(language.nativeName, systemImage: "globe")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(DashboardColors.panel, in: .capsule)
                .overlay { Capsule().strokeBorder(DashboardColors.border) }
        }
        .accessibilityLabel(t("language.title"))
        .accessibilityValue(language.nativeName)
        .accessibilityIdentifier("language-menu")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(t("setup.workload"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 14) {
                loadToggle(
                    .cpu, icon: "cpu",
                    detail: t("setup.cpuDetail", RunConfiguration.currentCPUWorkers), enabled: $cpuEnabled
                )
                let display = DisplayInfo.current
                loadToggle(
                    .gpu, icon: "square.3.layers.3d",
                    detail: t("setup.gpuDetail", String(display.width), String(display.height)),
                    enabled: $gpuEnabled
                )
            }

            VStack(alignment: .leading, spacing: 12) {
                Text(t("duration.title"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Picker(t("duration.title"), selection: $duration) {
                    ForEach(TestDuration.allCases) { option in Text(option.title(t)).tag(option) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("test-duration")

                if duration == .custom {
                    HStack(spacing: 10) {
                        TextField(t("duration.placeholder"), text: $customMinutes)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .focused($editingDuration)
                            .accessibilityIdentifier("custom-minutes")
                        // The iPhone number pad has no return key, so offer a way to put it away.
                        if editingDuration {
                            Button(t("common.done")) { editingDuration = false }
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
                Label(t("setup.start"), systemImage: "play.fill")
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
                Text(model.phase.title(t))
                    .font(.headline)
                    .foregroundStyle(DashboardColors.cpu)
                    .accessibilityIdentifier("test-phase")
                Text(timeLabel(elapsed))
                    .font(.system(size: 48, weight: .semibold, design: .monospaced))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .accessibilityLabel(t("running.elapsed", timeLabel(elapsed)))
                ProgressView(value: min(elapsed, total), total: total)
                    .accessibilityLabel(t("running.progress"))
                Text(t("running.target", timeLabel(total)))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(DashboardColors.muted)

                Divider().padding(.vertical, 3)
                LazyVGrid(columns: columns, spacing: 12) {
                    UtilizationReading(
                        title: t("reading.systemCPU"), percent: latest?.cpuSystemPercent, color: DashboardColors.cpu
                    )
                    if configuration.gpuEnabled {
                        UtilizationReading(
                            title: t("reading.gpuActive"), percent: latest?.gpuActivePercent, color: DashboardColors.gpu
                        )
                        .accessibilityHint(t("reading.gpuActiveHint"))
                    }
                    ValueReading.thermal(title: t("reading.thermal"), level: latest?.thermalState, t)
                    let device = latest?.telemetry
                    UtilizationReading(
                        title: t("reading.appCPU"), percent: device?.appCPUPercent, color: DashboardColors.cpu
                    )
                    ValueReading(
                        title: t("reading.uiFPS"),
                        value: device?.uiFramesPerSecond.map { t("reading.uiFPSValue", number($0), maximumFPS) }
                    )
                    ValueReading(title: t("reading.battery"), value: device.flatMap { batteryText($0, t) })
                    ValueReading(title: t("reading.appMemory"), value: device?.appMemoryMB.map(memoryText))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dashboardPanel()

            Button(role: .destructive) {
                model.stop()
            } label: {
                Label(t("running.stop"), systemImage: "stop.fill")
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
                    Text(t("report.title"))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    let record = report.record
                    let reason = record.stopReason?.title(t) ?? t("report.saved")
                    let duration = timeLabel(record.elapsedSeconds ?? 0)
                    Text(t("report.summary", reason, duration, record.configuration.workloadVersion))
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
                    Label(t("report.export"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("export-report")
            }
            if report.medianCPUUsage != nil || report.medianGPUActivity != nil || report.peakThermalState != nil {
                LazyVGrid(columns: columns, spacing: 12) {
                    if let cpu = report.medianCPUUsage {
                        UtilizationReading(title: t("report.medianSystemCPU"), percent: cpu, color: DashboardColors.cpu)
                    }
                    if let gpu = report.medianGPUActivity {
                        UtilizationReading(title: t("report.medianGPUActive"), percent: gpu, color: DashboardColors.gpu)
                    }
                    if let thermal = report.peakThermalState {
                        ValueReading.thermal(title: t("report.peakThermal"), level: thermal, t)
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
                        period: t(statistics?.end == nil ? "report.periodAll" : "report.periodEnd"),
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
            Text(t("device.title"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 12) {
                if let cpu = device.medianAppCPU {
                    UtilizationReading(title: t("device.medianAppCPU"), percent: cpu, color: DashboardColors.cpu)
                }
                if let fps = device.medianUIFramesPerSecond {
                    ValueReading(title: t("device.medianUIFPS"), value: "\(number(fps)) fps")
                }
                if let memory = device.peakAppMemoryMB {
                    ValueReading(title: t("device.peakAppMemory"), value: memoryText(memory))
                }
                if let available = device.lowestAvailableMemoryMB {
                    ValueReading(title: t("device.lowestAvailableMemory"), value: memoryText(available))
                }
                if let start = device.batteryStart, let end = device.batteryEnd {
                    ValueReading(title: t("reading.battery"), value: batteryChange(start: start, end: end, t))
                }
                if let drain = device.batteryDrainPerHour {
                    ValueReading(title: t("device.batteryDrain"), value: t("device.batteryDrainValue", number(drain)))
                }
                if let brightness = device.medianBrightness {
                    ValueReading(title: t("device.brightness"), value: "\(number(brightness))%")
                }
            }
            let changes = [
                device.powerChanged ? t("device.powerChanged") : nil,
                device.lowPowerModeChanged ? t("device.lowPowerModeChanged") : nil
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

    /// "2868 × 1320  ·  ≈ 34.1 megapixels/s". Pixel throughput compares GPUs across screen sizes.
    private func gpuDetail(_ configuration: RunConfiguration, framesPerSecond: Double?) -> String {
        let size = "\(String(configuration.gpuWidth)) × \(String(configuration.gpuHeight))"
        guard let framesPerSecond else { return size }
        let megapixels = framesPerSecond * Double(configuration.gpuPixelsPerFrame) / 1_000_000
        return t("report.gpuPixels", size, number(megapixels))
    }

    /// "iPhone 18 Pro Max  ·  v3.0.0 (5)  ·  On power". Records from 1.x carry only the hardware identifier.
    private func recordContext(_ record: RunRecord) -> String {
        let device = record.device?.displayName(t) ?? DeviceModels.names[record.deviceModel] ?? record.deviceModel
        let version = record.appBuild.map { "v\(record.appVersion) (\($0))" } ?? "v\(record.appVersion)"
        return ([device, version] + (record.environment?.notes(t) ?? [])).joined(separator: "  ·  ")
    }
}

private struct ValueReading: View {
    let title: String
    let value: String?
    var color: Color = .white

    static func thermal(title: String, level: Int?, _ t: AppLanguage) -> ValueReading {
        let color: Color = switch level {
        case nil: DashboardColors.muted
        case 0?: DashboardColors.cpu
        case 1?: .yellow
        case 2?: .orange
        default: .red
        }
        return ValueReading(title: title, value: level.map { ThermalLevel.title($0, t) }, color: color)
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
    @Environment(\.language) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(metric.title)
                .font(.headline)
                .foregroundStyle(metric.color)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(value.map { number($0) } ?? "—")
                    .font(.system(.title2, design: .monospaced).weight(.semibold))
                    .contentTransition(.numericText())
                Text(metric.unit(t))
                    .font(.caption)
                    .foregroundStyle(DashboardColors.muted)
                if let gpuMilliseconds {
                    Spacer(minLength: 5)
                    Text(t("unit.msPerFrame", number(gpuMilliseconds)))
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
                Text(t("report.retention", number(retention)))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(metric.color)
            }
            CurveChart(samples: samples, unit: metric.unit(t), color: metric.color) { metric.throughput($0) }
                .accessibilityLabel(t("chart.throughput", metric.title))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dashboardPanel()
    }
}

/// A recorded series that the curve card can plot.
private enum CurveSeries: String, CaseIterable, Identifiable {
    case systemCPU, appCPU, gpuActive, uiFPS, thermal, battery, appMemory, availableMemory, brightness

    var id: Self { self }

    func title(_ t: AppLanguage) -> String { t("series.\(rawValue)") }

    func unit(_ t: AppLanguage) -> String {
        switch self {
        case .systemCPU, .appCPU, .gpuActive, .battery, .brightness: "%"
        case .uiFPS: "fps"
        case .thermal: t("unit.thermalLevel")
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
    @Environment(\.language) private var t
    @State private var selection = CurveSeries.uiFPS

    private var available: [CurveSeries] {
        CurveSeries.allCases.filter { series in samples.contains { series.value($0) != nil } }
    }

    var body: some View {
        let options = available
        if let series = options.contains(selection) ? selection : options.first {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(t("chart.curves"))
                        .font(.headline)
                    Spacer()
                    Picker(t("chart.series"), selection: $selection) {
                        ForEach(options) { Text($0.title(t)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .tint(series.color)
                    .accessibilityIdentifier("curve-series")
                }
                CurveChart(samples: samples, unit: series.unit(t), color: series.color, range: series.range) {
                    series.value($0)
                }
                .accessibilityLabel(t("chart.curve", series.title(t)))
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
    @Environment(\.language) private var t

    private static let plotHeight: CGFloat = 115

    private struct Point {
        let seconds: Double
        let reading: Double
    }

    var body: some View {
        if samples.count >= 2 {
            let points = samples.compactMap { sample in
                value(sample).map { Point(seconds: sample.elapsedSeconds, reading: $0) }
            }
            let time = timeDomain
            let xTicks = [time.lowerBound, (time.lowerBound + time.upperBound) / 2, time.upperBound]
            let yDomain = range ?? Self.automaticRange(points.map(\.reading))
            let yTicks = Self.ticks(yDomain)

            // Swift Charts draws only the line and the grid. Its axis labels kept every earlier drawing
            // of the chart alive, about 10 MB a minute in a run that redraws once a second, so the
            // labels are plain Text beside and below the plot.
            HStack(alignment: .top, spacing: 6) {
                ValueAxisLabels(ticks: yTicks, domain: yDomain, height: Self.plotHeight)
                VStack(spacing: 4) {
                    Chart {
                        // One vectorized plot for the whole line rather than a LineMark per sample.
                        LinePlot(points, x: .value(t("chart.elapsed"), \.seconds), y: .value(unit, \.reading))
                            .foregroundStyle(color)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                    .chartXScale(domain: time)
                    .chartYScale(domain: yDomain)
                    .chartXAxis { AxisMarks(values: xTicks) { _ in AxisGridLine() } }
                    .chartYAxis { AxisMarks(values: yTicks) { _ in AxisGridLine() } }
                    .frame(height: Self.plotHeight)

                    ZStack {
                        Text(timeLabel(xTicks[0])).frame(maxWidth: .infinity, alignment: .leading)
                        Text(timeLabel(xTicks[1]))
                        Text(timeLabel(xTicks[2])).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(DashboardColors.muted)
                }
            }
            .padding(.top, 3)
        }
    }

    /// From the start of the first sample to the last one, so the line fills the chart's width.
    private var timeDomain: ClosedRange<Double> {
        let start = samples.first.map { max(0, $0.elapsedSeconds - $0.intervalSeconds) } ?? 0
        let end = samples.last?.elapsedSeconds ?? 0
        return start...max(end, start + 1)
    }

    /// Starts at zero like the fixed ranges and ends at a round number above the highest reading.
    private static func automaticRange(_ readings: [Double]) -> ClosedRange<Double> {
        let highest = readings.max() ?? 1
        return 0...roundedUp(max(1, highest * 1.1))
    }

    /// Rounds up to 1, 2, 3, 4, 5, 6 or 8 times a power of ten, so that half of it is a short label too.
    private static func roundedUp(_ value: Double) -> Double {
        let magnitude = pow(10, floor(log10(value)))
        let factor = [1, 2, 3, 4, 5, 6, 8].first { $0 * magnitude >= value } ?? 10
        return factor * magnitude
    }

    /// Every step of a small whole-number scale such as the thermal state's 0–3; otherwise the
    /// bottom, middle and top of the range.
    private static func ticks(_ domain: ClosedRange<Double>) -> [Double] {
        let span = domain.upperBound - domain.lowerBound
        if span <= 3, span == span.rounded() {
            return Array(stride(from: domain.lowerBound, through: domain.upperBound, by: 1))
        }
        return [domain.lowerBound, domain.lowerBound + span / 2, domain.upperBound]
    }
}

/// The value labels left of a chart, each level with its grid line but kept within the plot's height.
private struct ValueAxisLabels: View {
    let ticks: [Double]
    let domain: ClosedRange<Double>
    let height: CGFloat
    @ScaledMetric(relativeTo: .caption2) private var lineHeight: CGFloat = 13

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // Sizes the column to the widest label.
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(ticks, id: \.self) { Text(number($0)) }
            }
            .hidden()
            ForEach(ticks, id: \.self) { tick in
                Text(number(tick)).offset(y: offset(tick))
            }
        }
        .frame(height: height, alignment: .top)
        .font(.caption2.monospacedDigit())
        .foregroundStyle(DashboardColors.muted)
        .accessibilityHidden(true)
    }

    private func offset(_ tick: Double) -> CGFloat {
        let span = domain.upperBound - domain.lowerBound
        let fraction = span > 0 ? (tick - domain.lowerBound) / span : 0
        let center = height * (1 - CGFloat(fraction))
        return min(max(0, center - lineHeight / 2), height - lineHeight)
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

/// "86%" or "86%  ·  charging".
private func batteryText(_ telemetry: Telemetry, _ t: AppLanguage) -> String? {
    guard let percent = telemetry.batteryPercent else { return nil }
    return telemetry.isCharging ? t("battery.charging", number(percent)) : "\(number(percent))%"
}

/// "100% → 92% (−8)".
private func batteryChange(start: Double, end: Double, _ t: AppLanguage) -> String {
    let change = end - start
    guard abs(change) >= 0.5 else { return t("battery.unchanged", number(end)) }
    let delta = (change < 0 ? "−" : "+") + number(abs(change))
    return t("battery.change", number(start), number(end), delta)
}

private func number(_ reading: Double) -> String {
    reading.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en")))
}

private func timeLabel(_ elapsed: Double) -> String {
    let seconds = max(0, Int(elapsed))
    if seconds >= 3_600 {
        return String(format: "%02d:%02d:%02d", seconds / 3_600, (seconds / 60) % 60, seconds % 60)
    }
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
}
