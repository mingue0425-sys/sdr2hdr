// CeilingDecomposition.swift  (not compiled yet: written on Linux; syntax-checked only)
//
// Answers "how far could ANY per-pixel tone curve get on this data, and how
// much is left for spatial or temporal context?" before more knob searching.
//
// It fits the best possible SDR-luma -> HDR-luma lookup (the conditional
// mean of the reference in each SDR bin) on Tune samples and measures it on
// Validation samples, so the numbers are honest out-of-sample bounds.
// Frozen (Test) samples are refused: the Test-once rule stays intact.
//
// Inputs are the same 32x18 grid samples V2Metrics already scores:
// V2FrameData.sourceLuma, .reference.lumaNits and .generated.lumaNits.
//
// Report, each as mean squared log error (same log((g+1)/(r+1)) basis as V2):
//   current            the engine as configured
//   bestGlobalCurve    best single 1-D curve for the whole split (64 bins)
//   bestFrameCurve     best curve allowed to change with frame brightness
//   bestLocalCurve     best curve allowed to use the 3x3 grid neighbourhood
// current - bestGlobalCurve  = room a better curve/LUT alone could still take
// bestGlobalCurve - bestLocalCurve = room only spatial context can take
// bestLocalCurve                 = what is left: alignment, encode noise and
//                                  creative grading a single SDR frame can't
//                                  predict (an estimate of the real floor)

import Foundation

public struct CeilingSample: Sendable {
    public let sdrLuma: Float          // V2FrameData.sourceLuma[i], 0...1 signal
    public let referenceNits: Float    // V2FrameData.reference.lumaNits[i]
    public let generatedNits: Float    // V2FrameData.generated.lumaNits[i]
    public let frameMeanSDR: Float     // mean of sourceLuma over the frame
    public let localMeanSDR: Float     // mean of the 3x3 grid neighbourhood
    public let weight: Float           // V2FrameData.confidence

    public init(sdrLuma: Float, referenceNits: Float, generatedNits: Float,
                frameMeanSDR: Float, localMeanSDR: Float, weight: Float) {
        self.sdrLuma = sdrLuma
        self.referenceNits = referenceNits
        self.generatedNits = generatedNits
        self.frameMeanSDR = frameMeanSDR
        self.localMeanSDR = localMeanSDR
        self.weight = weight
    }
}

public struct CeilingReport: Codable, Sendable {
    public let fitSamples: Int
    public let evaluationSamples: Int
    public let current: Double
    public let bestGlobalCurve: Double
    public let bestFrameCurve: Double
    public let bestLocalCurve: Double
    /// Same four numbers restricted to SDR luma above 0.85, where the
    /// shoulder and clipped highlights live.
    public let highlightCurrent: Double
    public let highlightBestGlobalCurve: Double
    public let highlightBestLocalCurve: Double
}

public enum CeilingDecompositionError: Error {
    case frozenSplitRefused
    case notEnoughSamples
}

public enum CeilingDecomposition {
    static let lumaBins = 64
    static let contextBins = 8

    static func samples(from frames: [V2FrameData], gridWidth: Int, gridHeight: Int) -> [CeilingSample] {
        var result: [CeilingSample] = []
        for frame in frames {
            let source = frame.sourceLuma
            let count = min(source.count, frame.reference.lumaNits.count, frame.generated.lumaNits.count)
            guard count == gridWidth * gridHeight, count > 0 else { continue }
            let frameMean = source.reduce(0, +) / Float(count)
            for y in 0..<gridHeight {
                for x in 0..<gridWidth {
                    var sum: Float = 0
                    var n: Float = 0
                    for dy in -1...1 {
                        for dx in -1...1 {
                            let nx = x + dx, ny = y + dy
                            guard nx >= 0, ny >= 0, nx < gridWidth, ny < gridHeight else { continue }
                            sum += source[ny * gridWidth + nx]
                            n += 1
                        }
                    }
                    let i = y * gridWidth + x
                    result.append(CeilingSample(
                        sdrLuma: source[i],
                        referenceNits: frame.reference.lumaNits[i],
                        generatedNits: frame.generated.lumaNits[i],
                        frameMeanSDR: frameMean,
                        localMeanSDR: sum / max(n, 1),
                        weight: Float(frame.confidence)
                    ))
                }
            }
        }
        return result
    }

    /// `fitSplit` must be .tune and `evaluationSplit` .validation (or both
    /// .tune for an in-sample look). Frozen data is never accepted.
    public static func run(
        fit: [CeilingSample], fitSplit: DatasetSplit,
        evaluate: [CeilingSample], evaluationSplit: DatasetSplit
    ) throws -> CeilingReport {
        guard fitSplit != .frozen, evaluationSplit != .frozen else {
            throw CeilingDecompositionError.frozenSplitRefused
        }
        guard fit.count >= 1000, !evaluate.isEmpty else { throw CeilingDecompositionError.notEnoughSamples }

        let global = Table(key: { s in CeilingDecomposition.bin(s.sdrLuma, CeilingDecomposition.lumaBins) }, fit: fit)
        let frame = Table(key: { s in
            CeilingDecomposition.bin(s.sdrLuma, CeilingDecomposition.lumaBins) * CeilingDecomposition.contextBins
                + CeilingDecomposition.bin(s.frameMeanSDR, CeilingDecomposition.contextBins)
        }, fit: fit)
        // Local context: the SDR value relative to its neighbourhood tells
        // a small specular from a large bright surface at the same level.
        let local = Table(key: { s in
            CeilingDecomposition.bin(s.sdrLuma, CeilingDecomposition.lumaBins) * CeilingDecomposition.contextBins
                + CeilingDecomposition.bin(0.5 + 2 * (s.sdrLuma - s.localMeanSDR), CeilingDecomposition.contextBins)
        }, fit: fit)

        func score(_ subset: [CeilingSample], _ predict: (CeilingSample) -> Double) -> Double {
            var sum = 0.0, weights = 0.0
            for s in subset {
                let w = Double(max(s.weight, 0))
                let e = predict(s) - CeilingDecomposition.logLuma(s.referenceNits)
                sum += w * e * e
                weights += w
            }
            return weights > 0 ? sum / weights : 0
        }
        let current: (CeilingSample) -> Double = { CeilingDecomposition.logLuma($0.generatedNits) }
        // Fall back to the coarser table, then to the engine, for bins the
        // fit split never saw, so empty bins don't look like free wins.
        let globalPredict: (CeilingSample) -> Double = { global.predict($0) ?? current($0) }
        let framePredict: (CeilingSample) -> Double = { frame.predict($0) ?? globalPredict($0) }
        let localPredict: (CeilingSample) -> Double = { local.predict($0) ?? globalPredict($0) }

        let highlights = evaluate.filter { $0.sdrLuma > 0.85 }
        return CeilingReport(
            fitSamples: fit.count,
            evaluationSamples: evaluate.count,
            current: score(evaluate, current),
            bestGlobalCurve: score(evaluate, globalPredict),
            bestFrameCurve: score(evaluate, framePredict),
            bestLocalCurve: score(evaluate, localPredict),
            highlightCurrent: score(highlights, current),
            highlightBestGlobalCurve: score(highlights, globalPredict),
            highlightBestLocalCurve: score(highlights, localPredict)
        )
    }

    static func logLuma(_ nits: Float) -> Double { log(Double(max(nits, 0)) + 1) }

    static func bin(_ value: Float, _ count: Int) -> Int {
        min(max(Int((value.isFinite ? value : 0) * Float(count)), 0), count - 1)
    }

    /// Weighted mean of log reference luminance per key; keys with fewer
    /// than `minimumCount` samples are treated as unseen.
    struct Table {
        let means: [Int: Double]
        let key: (CeilingSample) -> Int
        init(key: @escaping (CeilingSample) -> Int, fit: [CeilingSample], minimumCount: Int = 20) {
            var sums: [Int: (Double, Double, Int)] = [:]
            for s in fit {
                let k = key(s)
                let w = Double(max(s.weight, 0))
                let old = sums[k] ?? (0, 0, 0)
                sums[k] = (old.0 + w * CeilingDecomposition.logLuma(s.referenceNits), old.1 + w, old.2 + 1)
            }
            var means: [Int: Double] = [:]
            for (k, v) in sums where v.2 >= minimumCount && v.1 > 0 { means[k] = v.0 / v.1 }
            self.means = means
            self.key = key
        }
        func predict(_ s: CeilingSample) -> Double? { means[key(s)] }
    }
}
