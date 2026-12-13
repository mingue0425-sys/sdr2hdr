import Foundation

/// Flat-area measures of the luma deblocking design
/// (`docs/superpowers/specs/2026-12-12-sdr-luma-deblocking-design.md`) on one
/// crop of one frame. The definitions follow `tools/deblock-reference/metrics.py`
/// on branch `deblock-reference`, so numbers from the Mac and from the CPU
/// reference can be compared:
///
/// - flat mask: the pixel's aligned 32×32 source block spans at most 1 code;
/// - flat residual: std of (value − 49×49 box mean) inside the flat mask
///   (banding at the plateau scale);
/// - grid steps: adjacent differences above a threshold, on grid lines
///   (frame coordinate ≡ 0 mod 32 or 16) against off them, inside the flat mask;
/// - temporal: mean |value(t) − value(t−1)| inside both frames' flat masks;
/// - max added step: the largest adjacent difference inside the flat mask over
///   pairs whose source codes are equal (a step the processing added).
///
/// Two measures go beyond the reference. Fine grain (std of value − 3×3 box
/// mean) inside the flat mask shows faint grain or dither that a deblock would
/// wipe, which the texture measures cannot see because such areas are flat.
/// Texture residual, texture grain and mean |Laplacian| inside the non-flat
/// mask are the safety measures for faces and crowds.
///
/// Values are whatever the caller measures: 8-bit source codes, or output luma
/// as 10-bit PQ codes. The crop must start on the 32-pixel grid so its blocks
/// are the codec's blocks.
public enum FlatAreaMetrics {
    public static let group = 32
    public static let rangeCodes: Float = 1
    public static let residualBox = 49
    public static let grainBox = 3
    public static let periods = [32, 16]

    /// Step counts on and off the grid lines of one period.
    public struct GridCount: Codable, Equatable, Sendable {
        public var onSteps = 0, onPairs = 0, offSteps = 0, offPairs = 0
        public init(onSteps: Int = 0, onPairs: Int = 0, offSteps: Int = 0, offPairs: Int = 0) {
            self.onSteps = onSteps; self.onPairs = onPairs; self.offSteps = offSteps; self.offPairs = offPairs
        }
        public var onShare: Double? { onPairs > 0 ? Double(onSteps) / Double(onPairs) : nil }
        public var offShare: Double? { offPairs > 0 ? Double(offSteps) / Double(offPairs) : nil }
        /// On-grid share over off-grid share; nil when there are no off-grid steps.
        public var ratio: Double? {
            guard let on = onShare, let off = offShare, off > 0 else { return nil }
            return on / off
        }
        static func + (a: GridCount, b: GridCount) -> GridCount {
            GridCount(onSteps: a.onSteps + b.onSteps, onPairs: a.onPairs + b.onPairs,
                      offSteps: a.offSteps + b.offSteps, offPairs: a.offPairs + b.offPairs)
        }
    }

    /// The measures of one frame. Optional values are nil when their mask is empty.
    public struct Frame: Codable, Equatable, Sendable {
        public var flatShare: Double
        public var threshold: Float
        public var flatResidual: Double?
        public var flatGrain: Double?
        public var textureResidual: Double?
        public var textureGrain: Double?
        public var textureLaplacian: Double?
        public var maxAddedStep: Double?
        /// Keyed by period ("32", "16").
        public var grid: [String: GridCount]
    }

    /// True where the pixel's aligned `group`×`group` block (origin at the crop's
    /// top-left, which must be on the frame's grid) spans at most `rangeCodes`.
    public static func flatMask(source: [Float], width: Int, height: Int,
                                group: Int = group, rangeCodes: Float = rangeCodes) -> [Bool] {
        precondition(source.count == width * height)
        var mask = [Bool](repeating: false, count: width * height)
        var by = 0
        while by < height {
            var bx = 0
            let y1 = min(by + group, height)
            while bx < width {
                let x1 = min(bx + group, width)
                var lo = Float.infinity, hi = -Float.infinity
                for y in by..<y1 {
                    let row = y * width
                    for x in bx..<x1 { let v = source[row + x]; lo = min(lo, v); hi = max(hi, v) }
                }
                if hi - lo <= rangeCodes {
                    for y in by..<y1 { for x in bx..<x1 { mask[y * width + x] = true } }
                }
                bx += group
            }
            by += group
        }
        return mask
    }

    /// Std of (value − size×size box mean, the window cut at the crop's edges) inside the mask.
    public static func boxResidualStd(values: [Float], width: Int, height: Int, mask: [Bool], size: Int) -> Double? {
        let r = size / 2
        var integral = [Double](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0..<height {
            var rowSum = 0.0
            for x in 0..<width {
                rowSum += Double(values[y * width + x])
                integral[(y + 1) * (width + 1) + x + 1] = integral[y * (width + 1) + x + 1] + rowSum
            }
        }
        var sum = 0.0, sumSquares = 0.0, count = 0
        for y in 0..<height {
            let y0 = max(y - r, 0), y1 = min(y + r + 1, height)
            for x in 0..<width where mask[y * width + x] {
                let x0 = max(x - r, 0), x1 = min(x + r + 1, width)
                let total = integral[y1 * (width + 1) + x1] - integral[y0 * (width + 1) + x1]
                    - integral[y1 * (width + 1) + x0] + integral[y0 * (width + 1) + x0]
                let d = Double(values[y * width + x]) - total / Double((y1 - y0) * (x1 - x0))
                sum += d; sumSquares += d * d; count += 1
            }
        }
        guard count > 0 else { return nil }
        let mean = sum / Double(count)
        return max(sumSquares / Double(count) - mean * mean, 0).squareRoot()
    }

    /// 0.5 × the median of the non-zero adjacent differences inside the mask:
    /// half of one source step as it appears in these values. nil without any.
    public static func stepThreshold(values: [Float], width: Int, height: Int, mask: [Bool]) -> Float? {
        var diffs: [Float] = []
        forEachPair(width: width, height: height, mask: mask) { a, b, _ in
            let d = abs(values[a] - values[b])
            if d > 1e-6 { diffs.append(d) }
        }
        guard !diffs.isEmpty else { return nil }
        diffs.sort()
        return 0.5 * diffs[diffs.count / 2]
    }

    /// Adjacent differences above `threshold` inside the mask, split by whether
    /// the boundary (between frame columns/rows c−1 and c) has c ≡ 0 mod `period`.
    public static func gridSteps(values: [Float], width: Int, height: Int, mask: [Bool], originX: Int, originY: Int,
                                 threshold: Float, period: Int) -> GridCount {
        var count = GridCount()
        forEachPair(width: width, height: height, mask: mask) { a, b, horizontal in
            let coordinate = horizontal ? originX + b % width : originY + b / width
            let step = abs(values[a] - values[b]) > threshold
            if coordinate % period == 0 {
                count.onPairs += 1; if step { count.onSteps += 1 }
            } else {
                count.offPairs += 1; if step { count.offSteps += 1 }
            }
        }
        return count
    }

    /// The largest adjacent difference inside the mask over pairs whose source codes are equal.
    public static func maxAddedStep(values: [Float], source: [Float], width: Int, height: Int, mask: [Bool]) -> Double? {
        var best: Float?
        forEachPair(width: width, height: height, mask: mask) { a, b, _ in
            if source[a] == source[b] { best = max(best ?? 0, abs(values[a] - values[b])) }
        }
        return best.map(Double.init)
    }

    /// Mean |4·v − four neighbours| over interior pixels inside the mask.
    public static func meanAbsLaplacian(values: [Float], width: Int, height: Int, mask: [Bool]) -> Double? {
        guard width > 2, height > 2 else { return nil }
        var sum = 0.0, count = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) where mask[y * width + x] {
                let i = y * width + x
                sum += Double(abs(4 * values[i] - values[i - 1] - values[i + 1] - values[i - width] - values[i + width]))
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : nil
    }

    /// Sum and count of |current − previous| over pixels flat in both frames.
    public static func temporalChange(previous: [Float], current: [Float], previousMask: [Bool], currentMask: [Bool])
        -> (sum: Double, count: Int) {
        var sum = 0.0, count = 0
        for i in current.indices where previousMask[i] && currentMask[i] {
            sum += Double(abs(current[i] - previous[i])); count += 1
        }
        return (sum, count)
    }

    /// Every measure of one frame. `threshold` is the grid-step threshold in
    /// the values' units; `source` (same crop, codes) enables max added step.
    public static func measure(values: [Float], source: [Float]?, width: Int, height: Int, originX: Int, originY: Int,
                               flat: [Bool], threshold: Float) -> Frame {
        let texture = flat.map { !$0 }
        var grid: [String: GridCount] = [:]
        for period in periods {
            grid[String(period)] = gridSteps(values: values, width: width, height: height, mask: flat,
                                             originX: originX, originY: originY, threshold: threshold, period: period)
        }
        return Frame(
            flatShare: Double(flat.lazy.filter { $0 }.count) / Double(max(flat.count, 1)),
            threshold: threshold,
            flatResidual: boxResidualStd(values: values, width: width, height: height, mask: flat, size: residualBox),
            flatGrain: boxResidualStd(values: values, width: width, height: height, mask: flat, size: grainBox),
            textureResidual: boxResidualStd(values: values, width: width, height: height, mask: texture, size: residualBox),
            textureGrain: boxResidualStd(values: values, width: width, height: height, mask: texture, size: grainBox),
            textureLaplacian: meanAbsLaplacian(values: values, width: width, height: height, mask: texture),
            maxAddedStep: source.flatMap { maxAddedStep(values: values, source: $0, width: width, height: height, mask: flat) },
            grid: grid
        )
    }

    /// Calls `body(a, b, horizontal)` for each horizontal pair (a = left) and
    /// vertical pair (a = above) whose two pixels are both in the mask.
    static func forEachPair(width: Int, height: Int, mask: [Bool], _ body: (Int, Int, Bool) -> Void) {
        for y in 0..<height {
            for x in 1..<max(width, 1) {
                let b = y * width + x
                if mask[b] && mask[b - 1] { body(b - 1, b, true) }
            }
        }
        for y in 1..<max(height, 1) {
            for x in 0..<width {
                let b = y * width + x
                if mask[b] && mask[b - width] { body(b - width, b, false) }
            }
        }
    }
}

/// Collects `FlatAreaMetrics.Frame`s and frame-to-frame change into one summary.
public struct FlatAreaAccumulator: Sendable {
    public struct Summary: Codable, Equatable, Sendable {
        public var frames: Int
        public var flatShare: Double?
        public var flatResidual: Double?
        public var flatGrain: Double?
        public var textureResidual: Double?
        public var textureGrain: Double?
        public var textureLaplacian: Double?
        /// Mean |value(t) − value(t−1)| inside both frames' flat masks.
        public var temporal: Double?
        public var maxAddedStep: Double?
        /// Keyed by period ("32", "16"); totals over all frames.
        public var grid: [String: GridSummary]
    }

    public struct GridSummary: Codable, Equatable, Sendable {
        public var onShare: Double?
        public var offShare: Double?
        public var ratio: Double?
        public var onSteps: Int
        public var onPairs: Int
    }

    private var frames: [FlatAreaMetrics.Frame] = []
    private var temporalSum = 0.0, temporalCount = 0
    private var previous: (values: [Float], mask: [Bool])?

    public init() {}

    public mutating func add(_ frame: FlatAreaMetrics.Frame, values: [Float], flat: [Bool]) {
        frames.append(frame)
        if let previous, previous.values.count == values.count {
            let change = FlatAreaMetrics.temporalChange(previous: previous.values, current: values,
                                                        previousMask: previous.mask, currentMask: flat)
            temporalSum += change.sum; temporalCount += change.count
        }
        previous = (values, flat)
    }

    public var perFrame: [FlatAreaMetrics.Frame] { frames }

    public var summary: Summary {
        func mean(_ key: (FlatAreaMetrics.Frame) -> Double?) -> Double? {
            let values = frames.compactMap(key)
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        var grid: [String: GridSummary] = [:]
        for period in FlatAreaMetrics.periods.map(String.init) {
            let total = frames.compactMap { $0.grid[period] }.reduce(FlatAreaMetrics.GridCount(), +)
            grid[period] = GridSummary(onShare: total.onShare, offShare: total.offShare, ratio: total.ratio,
                                       onSteps: total.onSteps, onPairs: total.onPairs)
        }
        return Summary(
            frames: frames.count,
            flatShare: mean { $0.flatShare },
            flatResidual: mean(\.flatResidual), flatGrain: mean(\.flatGrain),
            textureResidual: mean(\.textureResidual), textureGrain: mean(\.textureGrain),
            textureLaplacian: mean(\.textureLaplacian),
            temporal: temporalCount > 0 ? temporalSum / Double(temporalCount) : nil,
            maxAddedStep: frames.compactMap(\.maxAddedStep).max(),
            grid: grid
        )
    }
}
