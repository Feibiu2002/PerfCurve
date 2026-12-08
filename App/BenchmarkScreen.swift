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
    @AppStorage("thermalProtection") private var thermalProtection = true
    @State private var duration = TestDuration.twenty
    @State private var customMinutes = ""
    @State private var showingHistory = false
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
        GeometryReader { proxy in
            if Self.isSideBySide(proxy) {
                sideBySide(proxy.size)
            } else {
                stacked
            }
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
        .sheet(isPresented: $showingHistory) {
            HistorySheet(model: model)
                .environment(\.language, language)
                .environment(\.locale, language.locale)
                .preferredColorScheme(.dark)
        }
    }

    /// The run on screen while one is being prepared, running or stopping.
    private var activeConfiguration: RunConfiguration? {
        model.phase.isBusy ? model.configuration : nil
    }

    /// Wide windows put the controls beside the curves rather than above them, so the charts are
    /// in view without scrolling. It goes by the window's shape, safe areas and keyboard included,
    /// rather than the device's orientation: iPad split view and Stage Manager windows get the
    /// layout that fits them, and bringing up the keyboard does not switch layouts.
    private static func isSideBySide(_ proxy: GeometryProxy) -> Bool {
        let insets = proxy.safeAreaInsets
        let width = proxy.size.width + insets.leading + insets.trailing
        let height = proxy.size.height + insets.top + insets.bottom
        return width > height && width >= 640
    }

    /// Portrait: one column, with the report or the live charts below the controls.
    private var stacked: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header()
                if let configuration = activeConfiguration {
                    VStack(alignment: .leading, spacing: 18) {
                        runningStatus(configuration)
                        stopButton
                        runningCharts(configuration)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 18) {
                        setupOptions
                        startButton
                    }
                    if let report = model.report { reportView(report) }
                }
                footer
            }
            .frame(maxWidth: 908)
            .padding(.horizontal, sideMargin)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
    }

    /// Landscape: the controls or the live readings in a sidebar whose Start or Stop button stays
    /// in reach, and the report or the live charts beside it. Each column scrolls on its own.
    private func sideBySide(_ size: CGSize) -> some View {
        let configuration = activeConfiguration
        let sidebarWidth = min(410, max(300, size.width * 0.4))
        // Taller plots fill the height a running test's two cards and curve leave free.
        let plotHeight = min(300, max(CurveChart.standardPlotHeight, (size.height - 270) / 2))

        return HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // A phone on its side has little height to spare for the title.
                    header(compact: size.height < 500)
                    if let configuration {
                        runningStatus(configuration)
                    } else {
                        setupOptions
                    }
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Group {
                    if configuration != nil { stopButton } else { startButton }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background {
                    DashboardColors.background
                        .overlay(alignment: .top) { Rectangle().fill(DashboardColors.border).frame(height: 1) }
                        .ignoresSafeArea(edges: .bottom)
                }
            }
            .frame(width: sidebarWidth)

            Rectangle()
                .fill(DashboardColors.border)
                .frame(width: 1)
                .ignoresSafeArea(edges: .vertical)

            Group {
                if configuration != nil || model.report != nil {
                    ScrollView {
                        Group {
                            if let configuration {
                                runningCharts(configuration)
                            } else if let report = model.report {
                                reportView(report)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                    }
                } else {
                    noReport
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.chartPlotHeight, plotHeight)
        }
    }

    /// Fills the report column before the first test, or while the saved tests load.
    @ViewBuilder
    private var noReport: some View {
        if model.phase == .loading {
            ProgressView(model.phase.title(t))
                .foregroundStyle(DashboardColors.muted)
        } else {
            ContentUnavailableView {
                Label(t("history.empty"), systemImage: "chart.xyaxis.line")
            } description: {
                Text(t("report.emptyDetail"))
            }
            .foregroundStyle(DashboardColors.muted)
            .accessibilityIdentifier("no-report")
        }
    }

    private var footer: some View {
        Text(t("footer.version", AppVersion.display, RunConfiguration.currentWorkloadVersion))
            .font(.footnote.monospacedDigit())
            .foregroundStyle(DashboardColors.muted)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("app-version")
    }

    private func header(compact: Bool = false) -> some View {
        let device = DeviceInfo.current
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 12) {
                Text(t("app.name"))
                    .font(.system(compact ? .title : .largeTitle, weight: .bold))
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

    private var setupOptions: some View {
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

            protectionToggle
        }
    }

    private var startButton: some View {
        Button {
            guard let minutes else { return }
            editingDuration = false
            model.start(
                durationSeconds: minutes * 60, cpuEnabled: cpuEnabled, gpuEnabled: gpuEnabled,
                thermalProtection: thermalProtection
            )
        } label: {
            Label(t("setup.start"), systemImage: "play.fill")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 37)
                .foregroundStyle(DashboardColors.background)
        }
        .buttonStyle(.borderedProminent)
        .disabled(model.phase != .ready || minutes == nil || (!cpuEnabled && !gpuEnabled) || tooHotToStart)
        .accessibilityIdentifier("start-test")
    }

    private var tooHotToStart: Bool { thermalProtection && model.thermalLevel >= 3 }

    private var protectionToggle: some View {
        Toggle(isOn: $thermalProtection) {
            VStack(alignment: .leading, spacing: 6) {
                Label(t("protection.title"), systemImage: "thermometer.high")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Text(t("protection.detail"))
                    .font(.subheadline)
                    .foregroundStyle(DashboardColors.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if tooHotToStart {
                    Text(t("protection.tooHot"))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("too-hot-to-start")
                }
            }
        }
        .tint(.orange)
        .accessibilityIdentifier("thermal-protection")
        .dashboardPanel(tint: tooHotToStart ? Color.red.opacity(0.5) : DashboardColors.border)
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

    /// The clock, progress and latest readings of the run in progress.
    private func runningStatus(_ configuration: RunConfiguration) -> some View {
        let latest = model.samples.last
        let elapsed = latest?.elapsedSeconds ?? 0
        let total = Double(configuration.durationSeconds)

        return VStack(alignment: .leading, spacing: 10) {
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
            Label(
                t(configuration.thermalProtection == true ? "running.protectionOn" : "running.protectionOff"),
                systemImage: "thermometer.high"
            )
            .font(.footnote)
            .foregroundStyle(DashboardColors.muted)
            .accessibilityIdentifier("running-protection")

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
    }

    private var stopButton: some View {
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
    }

    /// Live throughput of each enabled workload, then the selectable curve.
    private func runningCharts(_ configuration: RunConfiguration) -> some View {
        let latest = model.samples.last
        return VStack(alignment: .leading, spacing: 18) {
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
                    Text(t(report.id == model.latestID ? "report.title" : "report.titleSaved"))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    let record = report.record
                    Text(runSummary(record, t))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(DashboardColors.muted)
                    Text(runContext(record, t))
                        .font(.footnote)
                        .foregroundStyle(DashboardColors.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("run-context")
                }
                Spacer()
                HStack(spacing: 8) {
                    Button {
                        showingHistory = true
                    } label: {
                        Label(t("history.title"), systemImage: "clock.arrow.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("history-button")
                    ShareLink(items: report.files) {
                        Label(t("report.export"), systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("export-report")
                }
                // Two titled buttons leave too little room for the run's details on an iPhone.
                .labelStyle(AdaptiveLabelStyle(iconOnly: horizontalSizeClass == .compact))
            }
            if let comparison = model.comparison {
                comparisonPanel(report, comparison)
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
                    metricCard(metric, report: report, comparison: model.comparison)
                }
            }
            CurveCard(samples: report.chartSamples, comparison: model.comparison?.chartSamples)
        }
        .accessibilityIdentifier("run-report")
    }

    private func metricCard(_ metric: RunMetric, report: RunReport, comparison: RunReport?) -> some View {
        let configuration = report.record.configuration
        let statistics = report.throughput(for: metric)
        // A comparison run with the same workload is measured over the same period as this one:
        // the last five minutes when both runs have them, otherwise the whole run.
        let other = comparison.flatMap { run in
            metric.sharesWorkload(configuration, run.record.configuration) ? run.throughput(for: metric) : nil
        }
        let useEnd = statistics?.end != nil && (other == nil || other?.end != nil)
        let value = useEnd ? statistics?.end : statistics?.typical
        let otherValue = useEnd ? other?.end : other?.typical

        var comparisonText: String?
        var comparisonSamples: [RunSample]?
        if let comparison, other != nil {
            let otherConfiguration = comparison.record.configuration
            if metric.isComparable(configuration, otherConfiguration) {
                comparisonText = comparisonLine(key: "compare.value", value: value, other: otherValue)
                comparisonSamples = comparison.chartSamples
            } else if metric == .gpu {
                // Different resolutions: frames differ in size, pixels per second do not.
                comparisonText = comparisonLine(
                    key: "compare.pixels",
                    value: value.map { $0 * Double(configuration.gpuPixelsPerFrame) / 1_000_000 },
                    other: otherValue.map { $0 * Double(otherConfiguration.gpuPixelsPerFrame) / 1_000_000 }
                )
            }
        }

        return MetricCard(
            metric: metric, samples: report.chartSamples,
            value: value,
            gpuMilliseconds: nil,
            retention: statistics?.retention,
            period: t(useEnd ? "report.periodEnd" : "report.periodAll"),
            detail: metric == .gpu ? gpuDetail(configuration, framesPerSecond: value) : nil,
            comparison: comparisonText,
            comparisonSamples: comparisonSamples
        )
    }

    /// "Comparison 1,300 (+12%)": the comparison run's value and how this run differs from it.
    private func comparisonLine(key: String, value: Double?, other: Double?) -> String? {
        guard let value, let other, other > 0 else { return nil }
        let change = ((value - other) / other * 1_000).rounded() / 10
        let signed = change > 0 ? "+\(number(change))%" : change < 0 ? "−\(number(-change))%" : "0%"
        return t(key, number(other), signed)
    }

    private func comparisonPanel(_ report: RunReport, _ comparison: RunReport) -> some View {
        let mine = report.record.configuration
        let theirs = comparison.record.configuration
        let note: String? =
            if mine.workloadVersion != theirs.workloadVersion { t("compare.workloadDiffers") }
            else if RunMetric.gpu.sharesWorkload(mine, theirs) && !RunMetric.gpu.isComparable(mine, theirs) {
                t("compare.resolutionDiffers")
            } else { nil }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(t("compare.title"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    model.clearComparison()
                } label: {
                    Label(t("compare.remove"), systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .foregroundStyle(DashboardColors.muted)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("clear-comparison")
            }
            Text(runSummary(comparison.record, t))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(DashboardColors.muted)
            Text(runContext(comparison.record, t))
                .font(.footnote)
                .foregroundStyle(DashboardColors.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                Label { Text(t("compare.this")) } icon: { LegendSwatch(dashed: false) }
                Label { Text(t("compare.other")) } icon: { LegendSwatch(dashed: true) }
            }
            .font(.caption)
            .foregroundStyle(DashboardColors.muted)
            .accessibilityHidden(true)
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dashboardPanel(tint: DashboardColors.gpu.opacity(0.38))
        .accessibilityIdentifier("comparison-panel")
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
}

/// "Completed  ·  20:00  ·  Workload v4". A record without a stop reason never finished.
private func runSummary(_ record: RunRecord, _ t: AppLanguage) -> String {
    let reason = record.stopReason?.title(t) ?? StopReason.interrupted.title(t)
    return t("report.summary", reason, timeLabel(record.elapsedSeconds ?? 0), record.configuration.workloadVersion)
}

/// "Dec 8, 1:59 AM  ·  iPhone 18 Pro Max  ·  v3.0.0 (5)  ·  On power". Records from 1.x carry only
/// the hardware identifier.
private func runContext(_ record: RunRecord, _ t: AppLanguage, date: Bool = true, notes: Bool = true) -> String {
    let started = date ? [record.startedAt.formatted(.dateTime.month().day().hour().minute().locale(t.locale))] : []
    let device = record.device?.displayName(t) ?? DeviceModels.names[record.deviceModel] ?? record.deviceModel
    let version = record.appBuild.map { "v\(record.appVersion) (\($0))" } ?? "v\(record.appVersion)"
    var conditions = notes ? record.environment?.notes(t) ?? [] : []
    // Only an explicit "off": records from before 3.2 had no protection to turn off.
    if notes && record.configuration.thermalProtection == false {
        conditions.append(t("environment.protectionOff"))
    }
    return (started + [device, version] + conditions).joined(separator: "  ·  ")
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
    var comparison: String?
    var comparisonSamples: [RunSample]?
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
            if let comparison {
                Text(comparison)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DashboardColors.muted)
                    .accessibilityIdentifier("\(metric.rawValue)-comparison")
            }
            CurveChart(
                samples: samples, unit: metric.unit(t), color: metric.color, comparison: comparisonSamples
            ) { metric.throughput($0) }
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
    /// Another run's samples, drawn dashed behind this run's.
    var comparison: [RunSample]?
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
                CurveChart(
                    samples: samples, unit: series.unit(t), color: series.color, range: series.range,
                    comparison: comparison
                ) {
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
    /// Another run's samples, drawn as a fainter dashed line on the same scales.
    var comparison: [RunSample]? = nil
    let value: (RunSample) -> Double?
    @Environment(\.language) private var t
    @Environment(\.chartPlotHeight) private var plotHeight

    nonisolated static let standardPlotHeight: CGFloat = 115

    private struct Point {
        let seconds: Double
        let reading: Double
        /// Separates the two runs: without a series of its own, each line takes the first line's style.
        let run: Int
    }

    var body: some View {
        if samples.count >= 2 {
            let points = plotted(samples, run: 0)
            let otherPoints = comparison.map { plotted($0, run: 1) } ?? []
            let time = Self.timeDomain([samples, comparison ?? []])
            let xTicks = [time.lowerBound, (time.lowerBound + time.upperBound) / 2, time.upperBound]
            let yDomain = range ?? Self.automaticRange((points + otherPoints).map(\.reading))
            let yTicks = Self.ticks(yDomain)

            // Swift Charts draws only the line and the grid. Its axis labels kept every earlier drawing
            // of the chart alive, about 10 MB a minute in a run that redraws once a second, so the
            // labels are plain Text beside and below the plot.
            HStack(alignment: .top, spacing: 6) {
                ValueAxisLabels(ticks: yTicks, domain: yDomain, height: plotHeight)
                VStack(spacing: 4) {
                    Chart {
                        if !otherPoints.isEmpty {
                            LinePlot(
                                otherPoints, x: .value(t("chart.elapsed"), \.seconds), y: .value(unit, \.reading),
                                series: .value("run", \.run)
                            )
                            .foregroundStyle(color.opacity(0.5))
                            .lineStyle(Self.comparisonStroke)
                        }
                        // One vectorized plot for the whole line rather than a LineMark per sample.
                        LinePlot(
                            points, x: .value(t("chart.elapsed"), \.seconds), y: .value(unit, \.reading),
                            series: .value("run", \.run)
                        )
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                    .chartXScale(domain: time)
                    .chartYScale(domain: yDomain)
                    .chartXAxis { AxisMarks(values: xTicks) { _ in AxisGridLine() } }
                    .chartYAxis { AxisMarks(values: yTicks) { _ in AxisGridLine() } }
                    .frame(height: plotHeight)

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

    static let comparisonStroke = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: [5, 4])

    private func plotted(_ samples: [RunSample], run: Int) -> [Point] {
        samples.compactMap { sample in
            value(sample).map { Point(seconds: sample.elapsedSeconds, reading: $0, run: run) }
        }
    }

    /// From the start of the earliest first sample to the latest last one, so the lines fill the
    /// chart's width and two runs of different lengths share one time scale.
    private static func timeDomain(_ runs: [[RunSample]]) -> ClosedRange<Double> {
        let filled = runs.filter { !$0.isEmpty }
        let start = filled.compactMap { $0.first.map { max(0, $0.elapsedSeconds - $0.intervalSeconds) } }.min() ?? 0
        let end = filled.compactMap { $0.last?.elapsedSeconds }.max() ?? 0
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

/// A short line in the comparison legend: solid for this run, dashed for the comparison.
private struct LegendSwatch: View {
    let dashed: Bool

    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 5))
            path.addLine(to: CGPoint(x: 22, y: 5))
        }
        .stroke(
            DashboardColors.muted,
            style: dashed ? CurveChart.comparisonStroke : StrokeStyle(lineWidth: 2, lineCap: .round)
        )
        .frame(width: 22, height: 10)
    }
}

/// Shows only the icon when space is short; VoiceOver still reads the title.
private struct AdaptiveLabelStyle: LabelStyle {
    let iconOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            Label(configuration).labelStyle(.iconOnly)
        } else {
            Label(configuration).labelStyle(.titleAndIcon)
        }
    }
}

/// Every saved run: open one in the report, pick one to compare with, or delete one.
private struct HistorySheet: View {
    let model: BenchmarkModel
    @Environment(\.language) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var pendingDelete: RunEntry?

    var body: some View {
        NavigationStack {
            Group {
                if model.history.isEmpty {
                    ContentUnavailableView(t("history.empty"), systemImage: "clock")
                } else {
                    List {
                        ForEach(model.history) { entry in
                            row(entry)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(t("history.delete"), systemImage: "trash", role: .destructive) {
                                        pendingDelete = entry
                                    }
                                }
                                .contextMenu {
                                    Button(t("history.delete"), systemImage: "trash", role: .destructive) {
                                        pendingDelete = entry
                                    }
                                }
                        }
                    }
                    .accessibilityIdentifier("history-list")
                }
            }
            .navigationTitle(t("history.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("common.done")) { dismiss() }
                        .accessibilityIdentifier("history-done")
                }
            }
            .alert(
                t("history.deleteTitle"),
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                presenting: pendingDelete
            ) { entry in
                Button(t("history.delete"), role: .destructive) {
                    Task { await model.delete(entry) }
                }
                .accessibilityIdentifier("confirm-delete")
                Button(t("common.cancel"), role: .cancel) {}
            } message: { _ in
                Text(t("history.deleteMessage"))
            }
        }
        .task { await model.refreshHistory() }
    }

    private func row(_ entry: RunEntry) -> some View {
        let isShown = entry.id == model.report?.id
        let isCompared = entry.id == model.comparison?.id
        return HStack(spacing: 12) {
            Button {
                Task {
                    await model.show(entry)
                    dismiss()
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(entry.record.startedAt.formatted(
                            .dateTime.year().month().day().hour().minute().locale(t.locale)
                        ))
                        .font(.headline)
                        if isShown { badge(t("history.showing"), color: DashboardColors.cpu) }
                        if isCompared { badge(t("history.comparing"), color: DashboardColors.gpu) }
                    }
                    Text(runSummary(entry.record, t))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(DashboardColors.muted)
                    Text(runContext(entry.record, t, date: false, notes: false))
                        .font(.footnote)
                        .foregroundStyle(DashboardColors.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("history-row")

            Button {
                Task {
                    if isCompared {
                        model.clearComparison()
                    } else {
                        await model.compare(with: entry)
                    }
                    dismiss()
                }
            } label: {
                if isCompared {
                    Label(t("compare.remove"), systemImage: "xmark").labelStyle(.iconOnly)
                } else {
                    Text(t("history.compare"))
                }
            }
            .buttonStyle(.bordered)
            .disabled(isShown)
            .accessibilityIdentifier("history-compare")
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.16), in: .capsule)
    }
}

private extension RunMetric {
    var color: Color { self == .cpu ? DashboardColors.cpu : DashboardColors.gpu }
}

extension EnvironmentValues {
    /// How tall a chart's plot is. The side-by-side layout raises it to fill the screen's height.
    @Entry var chartPlotHeight: CGFloat = CurveChart.standardPlotHeight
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
