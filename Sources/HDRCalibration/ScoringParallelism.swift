import Foundation

/// CPU parallelism for scene scoring (branch `scoring-parallel`).
///
/// Only independent, pure computations run in parallel: one
/// `V2MetricsEvaluator.evaluateScene` call per job. Each job writes its result
/// into its own slot, and callers read the slots in job order, so every sum,
/// average and list is built in exactly the same order as the serial code.
/// Scores are therefore bit-identical with parallelism on or off.
///
/// Settings (read once per process, from the environment):
/// - `SDR2HDR_SCORING_PARALLEL=0` (or `off`, `false`, `no`) turns it off:
///   every job runs on the calling thread, as before.
/// - `SDR2HDR_SCORING_THREADS=N` caps the worker count (default
///   `defaultThreadCap`, never more than the active cores). 1 also turns it off.
public enum ScoringParallelism {
    /// Kept low on purpose: the Mac often runs other heavy processes.
    public static let defaultThreadCap = 4

    /// For tests and tools; nil uses the environment settings.
    nonisolated(unsafe) public static var threadCountOverride: Int?

    /// Worker count from the environment, computed once.
    public static let configuredThreadCount: Int = {
        let environment = ProcessInfo.processInfo.environment
        let cores = max(ProcessInfo.processInfo.activeProcessorCount, 1)
        if let flag = environment["SDR2HDR_SCORING_PARALLEL"]?.trimmingCharacters(in: .whitespaces).lowercased(),
           ["0", "off", "false", "no"].contains(flag) {
            return 1
        }
        if let text = environment["SDR2HDR_SCORING_THREADS"], let requested = Int(text.trimmingCharacters(in: .whitespaces)) {
            return max(1, min(requested, cores))
        }
        return max(1, min(defaultThreadCap, cores))
    }()

    public static var threadCount: Int {
        threadCountOverride.map { max(1, $0) } ?? configuredThreadCount
    }

    /// One line for logs: "scoring threads: 4" or "scoring threads: 1 (parallel off)".
    public static var summary: String {
        let count = threadCount
        return "scoring threads: \(count)" + (count == 1 ? " (parallel off)" : "")
    }

    /// `(0..<count).map(body)` with up to `threads` workers. Results are in
    /// index order whatever order the jobs finish in. `body` must be pure
    /// with respect to shared state (it may only read what it captures).
    static func map<T>(count: Int, threads: Int = threadCount, _ body: @escaping (Int) -> T) -> [T] {
        guard count > 0 else { return [] }
        let workers = min(max(threads, 1), count)
        if workers == 1 { return (0..<count).map(body) }
        let job = JobBox(body)
        let slots = ResultSlots<T>(count: count)
        let next = JobCounter()
        // `iterations` bounds the concurrency: at most `workers` threads,
        // the calling thread included, pull job indices until none remain.
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            while let index = next.take(below: count) {
                slots.store(job.run(index), at: index)
            }
        }
        return slots.collect()
    }
}

/// Holds a closure that only reads immutable inputs, for use from workers.
private final class JobBox<T>: @unchecked Sendable {
    let run: (Int) -> T
    init(_ run: @escaping (Int) -> T) { self.run = run }
}

/// One slot per job; each index is written by exactly one worker, and read
/// only after `concurrentPerform` returns.
private final class ResultSlots<T>: @unchecked Sendable {
    private let pointer: UnsafeMutablePointer<T?>
    private let count: Int

    init(count: Int) {
        self.count = count
        pointer = .allocate(capacity: count)
        pointer.initialize(repeating: nil, count: count)
    }

    deinit {
        pointer.deinitialize(count: count)
        pointer.deallocate()
    }

    func store(_ value: T, at index: Int) { pointer[index] = value }

    func collect() -> [T] {
        (0..<count).map { index in
            guard let value = pointer[index] else { preconditionFailure("scoring job \(index) produced no result") }
            return value
        }
    }
}

/// Hands out job indices 0, 1, 2, ... to workers.
private final class JobCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0

    func take(below limit: Int) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard next < limit else { return nil }
        defer { next += 1 }
        return next
    }
}
