import Foundation

/// Rolling medians of the overlay's latency (capture display time to
/// presentation) and GPU time over the last `capacity` presented frames.
public struct OverlayMetrics {
    public let capacity: Int
    private var latencies: [TimeInterval] = []
    private var gpuTimes: [TimeInterval] = []

    public init(capacity: Int = 120) {
        self.capacity = max(capacity, 1)
    }

    public mutating func record(latency: TimeInterval, gpuTime: TimeInterval) {
        latencies.append(latency)
        gpuTimes.append(gpuTime)
        if latencies.count > capacity { latencies.removeFirst(latencies.count - capacity) }
        if gpuTimes.count > capacity { gpuTimes.removeFirst(gpuTimes.count - capacity) }
    }

    public var medianLatency: TimeInterval? { Self.median(latencies) }
    public var medianGPUTime: TimeInterval? { Self.median(gpuTimes) }
    public var count: Int { latencies.count }

    private static func median(_ values: [TimeInterval]) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}
