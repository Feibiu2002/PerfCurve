import Foundation
import Metal
import QuartzCore
import Synchronization

/// Carries a Localizable key; the message is looked up in the app's language when shown.
private struct BenchmarkFailure: LocalizedError {
    let key: String
    init(_ key: String) { self.key = key }
    var errorDescription: String? { AppLanguage.current(key) }
}

private final class MatrixWorker: @unchecked Sendable {
    // This allocation is read and written only by this worker's queue.
    let matrix: OpaquePointer

    init(seed: UInt32) throws {
        guard let matrix = stress_matrix_create(seed) else {
            throw BenchmarkFailure("error.cpuBuffer")
        }
        self.matrix = matrix
    }

    deinit { stress_matrix_destroy(matrix) }
}

private final class MetalWorkload: @unchecked Sendable {
    private struct RenderTargets {
        let intermediate: MTLTexture
        let output: MTLTexture
    }

    // Encoding runs on a serial queue. Each pair of textures is reused after its frame completes.
    private let queue: MTLCommandQueue
    private let shadingPipeline: MTLRenderPipelineState
    private let resolvePipeline: MTLRenderPipelineState
    private let input: MTLTexture
    private let targets: [RenderTargets]

    var slots: Range<Int> { targets.indices }

    init(configuration: RunConfiguration) throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw BenchmarkFailure("error.metalDevice")
        }
        guard let queue = device.makeCommandQueue(),
              let shaderURL = Bundle.main.url(forResource: "StressShader", withExtension: "metal") else {
            throw BenchmarkFailure("error.shaderMissing")
        }
        let source = try String(contentsOf: shaderURL, encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        guard let vertex = library.makeFunction(name: "stress_vertex") else {
            throw BenchmarkFailure("error.shaderFunction")
        }
        self.queue = queue

        let pixelFormat = MTLPixelFormat.bgra8Unorm
        func makePipeline(fragment name: String, label: String) throws -> MTLRenderPipelineState {
            guard let fragment = library.makeFunction(name: name) else {
                throw BenchmarkFailure("error.shaderFunction")
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = label
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = pixelFormat
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        shadingPipeline = try makePipeline(fragment: "stress_fragment", label: "Texture and arithmetic pass")
        resolvePipeline = try makePipeline(fragment: "stress_resolve", label: "Full-resolution filter pass")

        let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: configuration.gpuWidth,
            height: configuration.gpuHeight, mipmapped: false
        )
        targetDescriptor.storageMode = .private
        func makeTarget(usage: MTLTextureUsage) throws -> MTLTexture {
            targetDescriptor.usage = usage
            guard let target = device.makeTexture(descriptor: targetDescriptor) else {
                throw BenchmarkFailure("error.gpuTexture")
            }
            return target
        }
        targets = try (0..<configuration.gpuInFlight).map { _ in
            try RenderTargets(
                intermediate: makeTarget(usage: [.renderTarget, .shaderRead]),
                output: makeTarget(usage: .renderTarget)
            )
        }

        let inputSide = 1_024
        let inputDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: inputSide, height: inputSide, mipmapped: false
        )
        inputDescriptor.storageMode = .shared
        inputDescriptor.usage = .shaderRead
        guard let input = device.makeTexture(descriptor: inputDescriptor) else {
            throw BenchmarkFailure("error.gpuInput")
        }
        self.input = input

        var seed: UInt32 = 0xA15
        let texels: [UInt8] = (0..<(inputSide * inputSide * 4)).map { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return UInt8(seed >> 24)
        }
        texels.withUnsafeBufferPointer { source in
            guard let bytes = source.baseAddress else { return }
            input.replace(
                region: MTLRegionMake2D(0, 0, inputSide, inputSide),
                mipmapLevel: 0, withBytes: bytes, bytesPerRow: inputSide * 4
            )
        }
    }

    func encode(slot: Int, framePhase: Float) throws -> MTLCommandBuffer {
        guard let buffer = queue.makeCommandBuffer() else {
            throw BenchmarkFailure("error.gpuCommand")
        }
        buffer.label = "Offscreen stress frame"
        let surfaces = targets[slot]
        try draw(
            in: buffer, pipeline: shadingPipeline, source: input,
            target: surfaces.intermediate, framePhase: framePhase
        )
        try draw(
            in: buffer, pipeline: resolvePipeline, source: surfaces.intermediate,
            target: surfaces.output, framePhase: framePhase
        )
        return buffer
    }

    private func draw(
        in buffer: MTLCommandBuffer, pipeline: MTLRenderPipelineState,
        source: MTLTexture, target: MTLTexture, framePhase: Float
    ) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw BenchmarkFailure("error.gpuCommand")
        }

        var phase = framePhase
        encoder.label = pipeline.label
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentBytes(&phase, length: MemoryLayout<Float>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}

final class BenchmarkRun: @unchecked Sendable {
    enum Event: Sendable {
        case started
        case sample([RunSample])
        case finished(RunReport?, error: String?)
    }

    private struct Totals: Sendable {
        var cpuBatches: UInt64 = 0
        var cpuChecksum: UInt32 = 0
        var gpuFrames: UInt64 = 0
        var timedGPUFrames: UInt64 = 0
        var gpuSeconds = 0.0
    }

    private struct StopRequest: Sendable {
        let reason: StopReason
        let error: String?
    }

    /// iOS refuses GPU work from an app in the background, so GPU slots wait here until it returns.
    private struct GPUPause {
        var paused = false
        var workload: MetalWorkload?
        var parkedSlots: [Int] = []
    }

    let configuration: RunConfiguration
    private let environment: RunEnvironment
    private let event: @Sendable (Event) -> Void
    private let controlQueue = DispatchQueue(label: "PerfCurve.session", qos: .userInitiated)
    private let cpuQueue = DispatchQueue(
        label: "PerfCurve.cpu", qos: .userInitiated, attributes: .concurrent
    )
    private let gpuQueue = DispatchQueue(label: "PerfCurve.gpu", qos: .userInitiated)
    private let workers = DispatchGroup()
    private let stopping = Atomic(false)
    private let stopRequest = Mutex<StopRequest?>(nil)
    private let gpuPause = Mutex(GPUPause())
    private let totals = Mutex(Totals())
    private let gpuActivity = Mutex(GPUActivityWindow())
    private let clock = ContinuousClock()

    // Only controlQueue touches the timer, journal, timestamps, and sample history.
    private var timer: DispatchSourceTimer?
    private var files: RunFiles?
    private var started: ContinuousClock.Instant?
    private var gpuStartedAt = 0.0
    private var previousCPUTicks: SystemCPUTicks?
    private var previousElapsed = 0.0
    private var previousTotals = Totals()
    private var recentSamples: [RunSample] = []
    private var stopSampled = false
    private var stopSampleError: String?
    private var telemetry: TelemetrySampler

    // Only gpuQueue advances the rendering sequence.
    private var submittedFrame = 0

    init(
        configuration: RunConfiguration, environment: RunEnvironment, readings: MainThreadReadings,
        event: @escaping @Sendable (Event) -> Void
    ) {
        self.configuration = configuration
        self.environment = environment
        self.event = event
        telemetry = TelemetrySampler(readings: readings)
    }

    func start() {
        controlQueue.async { self.prepare() }
    }

    func stop(_ reason: StopReason, error: String? = nil) {
        let isFirstRequest = stopRequest.withLock { pending -> Bool in
            guard pending == nil else { return false }
            pending = StopRequest(reason: reason, error: error)
            stopping.store(true, ordering: .releasing)
            return true
        }
        guard isFirstRequest else { return }
        // A parked GPU slot will not run again, so it leaves the group here. A slot checks the stop
        // flag before it parks, and the flag is already set, so none can park after this.
        let parked = gpuPause.withLock { state in
            defer { state.parkedSlots = [] }
            return state.parkedSlots.count
        }
        for _ in 0..<parked { workers.leave() }
        // Close the last interval now. Waiting for in-flight GPU frames to drain (up to a second on
        // slower GPUs) would otherwise add idle time to it and make the end of every chart dip.
        controlQueue.async { self.sampleAtStop() }
    }

    /// Holds back new GPU frames while the app is in the background. The CPU workload and the
    /// samples go on, so the GPU curve shows the pause.
    func pauseGPU() {
        gpuPause.withLock { $0.paused = true }
    }

    func resumeGPU() {
        let (workload, slots) = gpuPause.withLock { state in
            state.paused = false
            defer { state.parkedSlots = [] }
            return (state.workload, state.parkedSlots)
        }
        guard let workload else { return }
        for slot in slots {
            gpuQueue.async { self.submitGPU(workload, slot: slot) }
        }
    }

    private var isStopping: Bool { stopping.load(ordering: .acquiring) }

    private func prepare() {
        do {
            let cpuWorkers = try (0..<(configuration.cpuEnabled ? configuration.cpuWorkers : 0)).map {
                try MatrixWorker(seed: 500 &+ UInt32($0))
            }
            let metal = try configuration.gpuEnabled ? MetalWorkload(configuration: configuration) : nil
            guard !isStopping else {
                event(.finished(nil, error: nil))
                return
            }
            files = try RunFiles(configuration: configuration, environment: environment)
            previousCPUTicks = SystemCPUTicks.read()
            telemetry.reset()
            gpuStartedAt = CACurrentMediaTime()
            started = clock.now
            event(.started)

            for worker in cpuWorkers {
                workers.enter()
                cpuQueue.async { self.runCPU(worker) }
            }
            if let metal {
                gpuPause.withLock { $0.workload = metal }
                for slot in metal.slots {
                    workers.enter()
                    gpuQueue.async { self.submitGPU(metal, slot: slot) }
                }
            }
            workers.notify(queue: controlQueue) { self.finish() }

            let source = DispatchSource.makeTimerSource(queue: controlQueue)
            source.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(30))
            source.setEventHandler { [weak self] in self?.tick() }
            timer = source
            source.resume()

            controlQueue.asyncAfter(deadline: .now() + .seconds(configuration.durationSeconds)) { [weak self] in
                self?.stop(.completed)
            }
        } catch {
            event(.finished(nil, error: error.localizedDescription))
        }
    }

    private func runCPU(_ worker: MatrixWorker) {
        defer { workers.leave() }
        while !isStopping {
            let checksum = stress_matrix_run(worker.matrix)
            totals.withLock {
                $0.cpuBatches += 1
                $0.cpuChecksum = $0.cpuChecksum &+ checksum
            }
        }
    }

    private func submitGPU(_ workload: MetalWorkload, slot: Int) {
        guard !isStopping else {
            workers.leave()
            return
        }
        // In the background the slot waits for resumeGPU(), or for stop() to release it.
        let parked = gpuPause.withLock { state -> Bool in
            guard state.paused, !isStopping else { return false }
            state.parkedSlots.append(slot)
            return true
        }
        if parked { return }

        do {
            let phase = Float(submittedFrame) / 240
            submittedFrame = (submittedFrame + 1) % 240
            let buffer = try workload.encode(slot: slot, framePhase: phase)
            buffer.addCompletedHandler { buffer in
                if buffer.status == .completed {
                    let start = buffer.gpuStartTime
                    let end = buffer.gpuEndTime
                    let gpuTime = end - start
                    let hasGPUTiming = start > 0 && gpuTime > 0 && gpuTime.isFinite
                    if hasGPUTiming {
                        let completedAt = CACurrentMediaTime()
                        self.gpuActivity.withLock { $0.record(start: start, end: end, completedAt: completedAt) }
                    }
                    self.totals.withLock {
                        $0.gpuFrames += 1
                        if hasGPUTiming {
                            $0.timedGPUFrames += 1
                            $0.gpuSeconds += gpuTime
                        }
                    }
                } else if self.isBackgroundRefusal(buffer.error) {
                    // The frame was queued just before the app went to the background, or ran while
                    // it was there. Try again shortly: by then the slot either parks or may run again.
                    self.gpuQueue.asyncAfter(deadline: .now() + .milliseconds(100)) {
                        self.submitGPU(workload, slot: slot)
                    }
                    return
                } else {
                    self.stop(.failed, error: buffer.error?.localizedDescription ?? AppLanguage.current("error.gpuFailed"))
                }
                self.gpuQueue.async { self.submitGPU(workload, slot: slot) }
            }

            // Pair the last stop check with commit so an ended run cannot enqueue more work.
            let committed = stopRequest.withLock { pending in
                guard pending == nil else { return false }
                buffer.commit()
                return true
            }
            if !committed { workers.leave() }
        } catch {
            stop(.failed, error: error.localizedDescription)
            workers.leave()
        }
    }

    private func isBackgroundRefusal(_ error: (any Error)?) -> Bool {
        (error as? MTLCommandBufferError)?.code == .notPermitted || gpuPause.withLock { $0.paused }
    }

    private func tick() {
        guard !isStopping else { return }
        do {
            let latest = try sample()
            event(.sample(recentSamples))
            // Serious is where throttling shows, so only critical, the last level before the system
            // steps in, ends the run. The row just written shows the state that stopped it.
            if configuration.thermalProtection == true, let thermal = latest?.thermalState, thermal >= 3 {
                stop(.overheated)
            }
        } catch {
            stop(.failed, error: error.localizedDescription)
        }
    }

    @discardableResult
    private func sample() throws -> RunSample? {
        guard let started, let files else { return nil }
        let (reading, instant) = totals.withLock { ($0, clock.now) }
        let duration = started.duration(to: instant).components
        let elapsed = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        let interval = elapsed - previousElapsed
        guard interval >= 0.001 else { return nil }

        let currentCPUTicks = SystemCPUTicks.read()
        let cpuPercent = previousCPUTicks.flatMap { previous in currentCPUTicks?.percent(since: previous) }
        previousCPUTicks = currentCPUTicks
        let gpuReading = configuration.gpuEnabled ? gpuActivity.withLock {
            $0.reading(runStart: gpuStartedAt, now: CACurrentMediaTime())
        } : nil

        let timedFrames = reading.timedGPUFrames - previousTotals.timedGPUFrames
        let gpuMean = timedFrames > 0 ? 1_000 * (reading.gpuSeconds - previousTotals.gpuSeconds) / Double(timedFrames) : nil
        let sample = RunSample(
            elapsedSeconds: elapsed, intervalSeconds: interval,
            cpuBatches: configuration.cpuEnabled ? reading.cpuBatches - previousTotals.cpuBatches : nil,
            gpuFrames: configuration.gpuEnabled ? reading.gpuFrames - previousTotals.gpuFrames : nil,
            gpuMeanMilliseconds: gpuMean,
            cpuSystemPercent: cpuPercent,
            gpuActivePercent: gpuReading?.percent,
            gpuActiveThrough: gpuReading?.elapsedThrough,
            thermalState: ThermalLevel.current,
            telemetry: telemetry.read(interval: interval)
        )
        previousElapsed = elapsed
        previousTotals = reading
        try files.append(sample)

        recentSamples.append(sample)
        if recentSamples.count > 90 { recentSamples.removeFirst() }
        return sample
    }

    private func sampleAtStop() {
        guard !stopSampled else { return }
        stopSampled = true
        timer?.cancel()
        timer = nil
        do {
            try sample()
        } catch {
            stopSampleError = error.localizedDescription
        }
    }

    private func finish() {
        // Normally already done when the stop was requested; this covers any other way the workers end.
        sampleAtStop()
        guard let files else {
            event(.finished(nil, error: nil))
            return
        }

        var request = stopRequest.withLock { $0 } ?? StopRequest(reason: .completed, error: nil)
        if let stopSampleError {
            request = StopRequest(reason: .failed, error: stopSampleError)
        }
        // The checksum covers every finished batch, including those that completed after the stop.
        let checksum = totals.withLock { $0.cpuChecksum }

        do {
            let report = try files.finish(
                reason: request.reason, elapsed: previousElapsed,
                checksum: configuration.cpuEnabled ? checksum : nil, error: request.error
            )
            event(.finished(report, error: report.record.error))
        } catch {
            event(.finished(nil, error: error.localizedDescription))
        }
    }
}
