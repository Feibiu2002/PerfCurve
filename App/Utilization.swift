import Darwin

struct SystemCPUTicks {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    static func read() -> Self? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        var info = host_cpu_load_info_data_t()
        let wordCount = MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(wordCount)
        let result = withUnsafeMutablePointer(to: &info) { infoPointer in
            infoPointer.withMemoryRebound(to: integer_t.self, capacity: wordCount) { words in
                host_statistics(host, HOST_CPU_LOAD_INFO, words, &count)
            }
        }
        guard result == KERN_SUCCESS, count == mach_msg_type_number_t(wordCount) else { return nil }
        let (user, system, idle, nice) = info.cpu_ticks
        return Self(user: user, system: system, idle: idle, nice: nice)
    }

    func percent(since previous: Self) -> Double? {
        let busy = UInt64(user &- previous.user)
            + UInt64(system &- previous.system)
            + UInt64(nice &- previous.nice)
        let total = busy + UInt64(idle &- previous.idle)
        guard total > 0 else { return nil }
        return 100 * Double(busy) / Double(total)
    }
}

struct GPUActivityWindow: Sendable {
    struct Reading: Sendable {
        let percent: Double
        let elapsedThrough: Double
    }

    private static let duration = 1.0
    private static let delay = 1.0
    private var intervals: [Range<Double>] = []

    mutating func record(start: Double, end: Double, completedAt: Double) {
        guard start.isFinite, end.isFinite, start > 0, end > start,
              end <= completedAt + 0.05 else { return }
        intervals.append(start..<end)
    }

    mutating func reading(runStart: Double, now: Double) -> Reading? {
        // Metal exposes the timestamps on completion. Use a past window so queued work can finish.
        let end = now - Self.delay
        let start = end - Self.duration
        guard start >= runStart else { return nil }
        intervals.removeAll { $0.upperBound <= start }
        guard let finishedThrough = intervals.lazy.map(\.upperBound).max(),
              finishedThrough >= end else { return nil }

        // Three buffers can execute concurrently. Measure the union of their clipped intervals.
        var covered = 0.0
        var coveredThrough = start
        for interval in intervals.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let begin = max(coveredThrough, interval.lowerBound)
            let finish = min(end, interval.upperBound)
            if finish > begin {
                covered += finish - begin
                coveredThrough = finish
            }
        }
        return Reading(percent: min(100, 100 * covered / Self.duration), elapsedThrough: end - runStart)
    }
}
