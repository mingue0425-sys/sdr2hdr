import Foundation
import HDRCore
import simd

struct V2FrameData {
    let reference: ReferenceFrame
    let generated: GeneratedFrame
    let sourceLuma: [Float]
    let confidence: Double
}

public enum PerceptualColorV2 {
    public static func ictcp(rgbNits: SIMD3<Float>) -> SIMD3<Double> {
        let rgb = SIMD3<Double>(
            max(Double(rgbNits.x), 0),
            max(Double(rgbNits.y), 0),
            max(Double(rgbNits.z), 0)
        )
        let l = (1688.0 * rgb.x + 2146.0 * rgb.y + 262.0 * rgb.z) / 4096.0
        let m = (683.0 * rgb.x + 2951.0 * rgb.y + 462.0 * rgb.z) / 4096.0
        let s = (99.0 * rgb.x + 309.0 * rgb.y + 3688.0 * rgb.z) / 4096.0
        let lp = Double(HDRColorMath.pqEncode(nits: Float(min(max(l, 0), 10_000))))
        let mp = Double(HDRColorMath.pqEncode(nits: Float(min(max(m, 0), 10_000))))
        let sp = Double(HDRColorMath.pqEncode(nits: Float(min(max(s, 0), 10_000))))
        let i = (2048.0 * lp + 2048.0 * mp) / 4096.0
        let ct = (6610.0 * lp - 13613.0 * mp + 7003.0 * sp) / 4096.0
        let cp = (17933.0 * lp - 17390.0 * mp - 543.0 * sp) / 4096.0
        return SIMD3(i, ct, cp)
    }

    public static func hueError(reference: SIMD3<Float>, generated: SIMD3<Float>) -> Double {
        hueError(referenceICtCp: ictcp(rgbNits: reference), generatedICtCp: ictcp(rgbNits: generated))
    }

    /// The same from ICtCp values already computed with `ictcp(rgbNits:)`.
    static func hueError(referenceICtCp ref: SIMD3<Double>, generatedICtCp gen: SIMD3<Double>) -> Double {
        let refHue = atan2(ref.z, ref.y)
        let genHue = atan2(gen.z, gen.y)
        var delta = abs(refHue - genHue)
        if delta > .pi { delta = 2 * .pi - delta }
        return delta / .pi
    }
}

enum V2MetricsEvaluator {
    /// Generic linear SDR source range used by the V6 development diagnostic.
    /// It starts above the observed scene-relative shadow anchors and ends
    /// below the calibrated V4 shoulder start, leaving margin on both sides.
    /// The range is signal-defined and contains no face/skin classification.
    static let diffuseMidtoneSourceRange: ClosedRange<Double> = 0.15...0.45

    /// Region key of the colour yardstick (`ColourYardstick`). Region keys
    /// are reported only, never weighted.
    static let colourDeltaEITPKey = "colour_de_itp"

    static func evaluateScene(
        pairID: String,
        scene: SceneRange,
        frames: [V2FrameData],
        configuration: CalibrationParameters,
        weights: V2ObjectiveWeights
    ) -> V2SceneEvaluation {
        let lumaPairs = pairedFiniteLuminance(frames)
        let pairedReference = lumaPairs.reference
        let pairedGenerated = lumaPairs.generated
        // Each array is sorted once; every percentile and region below reads the
        // sorted copy (the same values as sorting per call, so bit-identical).
        let sortedReference = sortedFinite(pairedReference)
        let sortedGenerated = sortedFinite(pairedGenerated)
        let refPercentiles = percentiles(sorted: sortedReference)
        let genPercentiles = percentiles(sorted: sortedGenerated)

        // [scoring-parallel] One log term per paired sample, computed once and
        // shared by the luminance error and all ten region errors (they each
        // recomputed it, ~3x the log calls). Same function on the same values,
        // summed in the same order, so bit-identical.
        let logTerms = logErrorTerms(pairedReference, pairedGenerated)
        let luminanceError = meanOfTerms(logTerms)
        let absoluteNitError = meanZip(pairedReference, pairedGenerated) { abs($0 - $1) / 1_000 }
        func bandError(lower: Double, upper: Double) -> Double {
            regionError(pairedReference, logTerms: logTerms, sortedReference: sortedReference, lower: lower, upper: upper)
        }
        let midtoneError = bandError(lower: 0.10, upper: 0.90)
        let diffuseWhiteError = bandError(lower: 0.75, upper: 0.95)
        let highlightError = bandError(lower: 0.90, upper: 1.0)
        let shadowError = bandError(lower: 0.0, upper: 0.10)
        let diffuseMidtone = diffuseMidtoneMetrics(frames)
        let regionErrors = [
            "p0_p1": bandError(lower: 0, upper: 0.01),
            "p1_p10": bandError(lower: 0.01, upper: 0.10),
            "p10_p50": bandError(lower: 0.10, upper: 0.50),
            "p50_p90": bandError(lower: 0.50, upper: 0.90),
            "p90_p99": bandError(lower: 0.90, upper: 0.99),
            "p99_p100": bandError(lower: 0.99, upper: 1.0),
            "diffuse_midtone": diffuseMidtone.error,
            "diffuse_midtone_signed": diffuseMidtone.signed,
            "diffuse_midtone_positive_overshoot": diffuseMidtone.positive,
            "diffuse_midtone_negative_undershoot": diffuseMidtone.negative,
            "diffuse_midtone_mae": diffuseMidtone.mae,
            "diffuse_midtone_overshoot": diffuseMidtone.overshoot,
            "diffuse_midtone_overshoot_p95": diffuseMidtone.overshootP95,
            "diffuse_midtone_sample_count": Double(diffuseMidtone.sampleCount)
        ]

        // Reuse the scene percentiles computed above.  In particular, do not
        // calculate a percentile from inside a per-pixel filter: that turns a
        // diagnostic-only observation into an accidental O(n^2 log n) path.
        let highlightThreshold = refPercentiles.p90
        let highlightPairs = zip(pairedReference, pairedGenerated).filter { $0.0 >= highlightThreshold }
        let highlightUnderReach = fraction(highlightPairs) { $0.1 < $0.0 * 0.80 }
        let highlightOvershoot = fraction(highlightPairs) { $0.1 > max($0.0 * 1.25, $0.0 + 20) }
        let specularReference = refPercentiles.p999
        let specularGenerated = genPercentiles.p999
        let specularUnder = max(specularReference - specularGenerated, 0) / max(specularReference, 1)
        let specularOver = max(specularGenerated - specularReference, 0) / max(specularReference, 1)
        let referenceSlope = max(refPercentiles.p99 - refPercentiles.p90, 1)
        let generatedSlope = max(genPercentiles.p99 - genPercentiles.p90, 0)
        let compressionError = abs(generatedSlope / referenceSlope - 1)
        let clipping = pairedGenerated.isEmpty ? 0 : Double(pairedGenerated.filter { $0 >= Double(configuration.effectiveOutputPeakNits) * 0.999 }.count) / Double(pairedGenerated.count)

        let shadowPairs = zip(pairedReference, pairedGenerated).filter { $0.0 <= refPercentiles.p10 }
        let blackCrush = fraction(shadowPairs) { $0.0 > 1 && $0.1 < min(0.5, $0.0 * 0.25) }
        let shadowLift = fraction(shadowPairs) { $0.1 > max($0.0 * 1.5, $0.0 + 2) }
        let referenceNearBlackRange = max(refPercentiles.p10 - refPercentiles.p1, 1)
        let generatedNearBlackRange = max(genPercentiles.p10 - genPercentiles.p1, 0)
        let nearBlackContrastLoss = max(1 - generatedNearBlackRange / referenceNearBlackRange, 0)
        let darkSlope = DarkSlope.regionValues(
            reference: pairedReference, generated: pairedGenerated, p1: refPercentiles.p1, p10: refPercentiles.p10
        )

        let color = colorMetrics(frames)
        let temporal = temporalMetrics(frames)
        let structure = structureError(frames)
        let invalidCount = invalidPairedPixelCount(frames)

        var contributions: [String: Double] = [
            "luminance": weights.luminance * finite(luminanceError),
            "absolute_nits": weights.absoluteNits * finite(absoluteNitError),
            "midtone": weights.midtone * finite(midtoneError),
            "diffuse_white": weights.diffuseWhite * finite(diffuseWhiteError),
            "highlight": weights.highlight * finite(highlightError),
            "shadow": weights.shadow * finite(shadowError),
            "chroma": weights.chroma * finite(color.chroma),
            "saturation": weights.saturation * finite(color.saturation),
            "hue": weights.hue * finite(color.hueMean * 0.65 + color.hueP95 * 0.35),
            "temporal": weights.temporal * finite(temporal.luminance * 0.45 + temporal.highlight * 0.35 + temporal.flicker * 0.20),
            "structure": weights.structure * finite(structure),
            "penalty_clipping": weights.clippingPenalty * clipping,
            "penalty_black_crush": weights.blackCrushPenalty * blackCrush,
            "penalty_saturation": weights.saturationPenalty * color.overSaturation,
            "penalty_invalid": weights.invalidPenalty * Double(invalidCount)
        ]
        contributions = contributions.mapValues(finite)
        // Summed in key order: Dictionary iteration order follows a per-run random
        // hash seed, so summing `values` directly let the last bit of the objective
        // change from run to run (and between parallel and serial scoring).
        let objective = contributions.keys.sorted().reduce(0) { $0 + contributions[$1]! }
        let breakdown = V2MetricBreakdown(
            objective: objective,
            luminanceError: finite(luminanceError),
            absoluteNitError: finite(absoluteNitError),
            midtoneError: finite(midtoneError),
            diffuseWhiteError: finite(diffuseWhiteError),
            highlightError: finite(highlightError),
            shadowError: finite(shadowError),
            chromaError: finite(color.chroma),
            saturationError: finite(color.saturation),
            hueMeanError: finite(color.hueMean),
            hueP95Error: finite(color.hueP95),
            highChromaHueError: finite(color.highChromaHue),
            skinLikeHueError: finite(color.skinHue),
            temporalLuminanceError: finite(temporal.luminance),
            highlightPumping: finite(temporal.highlight),
            temporalFlicker: finite(temporal.flicker),
            sceneCutOvershoot: 0,
            sceneCutRecovery: 0,
            structureError: finite(structure),
            clippingRatio: clipping,
            blackCrushRatio: blackCrush,
            shadowLiftRatio: shadowLift,
            nearBlackContrastLoss: finite(nearBlackContrastLoss),
            highlightUnderReachRatio: highlightUnderReach,
            highlightOvershootRatio: highlightOvershoot,
            highlightCompressionError: finite(compressionError),
            specularPeakUnderReach: finite(specularUnder),
            specularPeakOvershoot: finite(specularOver),
            referenceDiffuseWhiteNits: finite(percentile(sorted: sortedReference, 0.90)),
            generatedDiffuseWhiteNits: finite(percentile(sorted: sortedGenerated, 0.90)),
            overSaturationRatio: color.overSaturation,
            underSaturationRatio: color.underSaturation,
            invalidSampleCount: invalidCount,
            // Region diagnostics include a signed log residual. Clamping that
            // value to zero erases under-prediction without changing the score.
            luminanceRegionErrors: regionErrors.merging(darkSlope) { current, _ in current }
                .merging([colourDeltaEITPKey: color.colourDeltaEITP]) { current, _ in current }
                .mapValues { $0.isFinite ? $0 : 1 },
            weightedContributions: contributions
        )
        let confidence = frames.isEmpty ? 0 : frames.map(\.confidence).reduce(0, +) / Double(frames.count)
        return V2SceneEvaluation(
            pairID: pairID,
            sceneID: scene.id,
            tags: scene.tags,
            frameCount: frames.count,
            alignmentConfidence: confidence,
            referenceLuminance: refPercentiles,
            generatedLuminance: genPercentiles,
            metrics: breakdown,
            failures: failureTaxonomy(metrics: breakdown, confidence: confidence)
        )
    }

    static func aggregate(_ values: [V2MetricBreakdown]) -> V2MetricBreakdown {
        guard !values.isEmpty else { return zeroMetric(invalid: 1) }
        func average(_ key: (V2MetricBreakdown) -> Double) -> Double {
            values.map(key).reduce(0, +) / Double(values.count)
        }
        let contributionKeys = Set(values.flatMap { $0.weightedContributions.keys })
        let regionKeys = Set(values.flatMap { $0.luminanceRegionErrors.keys })
        return V2MetricBreakdown(
            objective: average(\.objective),
            luminanceError: average(\.luminanceError),
            absoluteNitError: average(\.absoluteNitError),
            midtoneError: average(\.midtoneError),
            diffuseWhiteError: average(\.diffuseWhiteError),
            highlightError: average(\.highlightError),
            shadowError: average(\.shadowError),
            chromaError: average(\.chromaError),
            saturationError: average(\.saturationError),
            hueMeanError: average(\.hueMeanError),
            hueP95Error: average(\.hueP95Error),
            highChromaHueError: average(\.highChromaHueError),
            skinLikeHueError: average(\.skinLikeHueError),
            temporalLuminanceError: average(\.temporalLuminanceError),
            highlightPumping: average(\.highlightPumping),
            temporalFlicker: average(\.temporalFlicker),
            sceneCutOvershoot: average(\.sceneCutOvershoot),
            sceneCutRecovery: average(\.sceneCutRecovery),
            structureError: average(\.structureError),
            clippingRatio: average(\.clippingRatio),
            blackCrushRatio: average(\.blackCrushRatio),
            shadowLiftRatio: average(\.shadowLiftRatio),
            nearBlackContrastLoss: average(\.nearBlackContrastLoss),
            highlightUnderReachRatio: average(\.highlightUnderReachRatio),
            highlightOvershootRatio: average(\.highlightOvershootRatio),
            highlightCompressionError: average(\.highlightCompressionError),
            specularPeakUnderReach: average(\.specularPeakUnderReach),
            specularPeakOvershoot: average(\.specularPeakOvershoot),
            referenceDiffuseWhiteNits: average(\.referenceDiffuseWhiteNits),
            generatedDiffuseWhiteNits: average(\.generatedDiffuseWhiteNits),
            overSaturationRatio: average(\.overSaturationRatio),
            underSaturationRatio: average(\.underSaturationRatio),
            invalidSampleCount: values.map(\.invalidSampleCount).reduce(0, +),
            luminanceRegionErrors: Dictionary(uniqueKeysWithValues: regionKeys.map { key in
                (key, values.map { $0.luminanceRegionErrors[key] ?? 0 }.reduce(0, +) / Double(values.count))
            }),
            weightedContributions: Dictionary(uniqueKeysWithValues: contributionKeys.map { key in
                (key, values.map { $0.weightedContributions[key] ?? 0 }.reduce(0, +) / Double(values.count))
            })
        )
    }

    static func alignmentStatistics(prepared: PreparedPair) -> V2AlignmentStatistics {
        let confidences = prepared.alignment.matches.map(\.confidence).sorted()
        let offsets = prepared.alignment.matches.map { $0.hdrTimeSeconds - $0.sdrTimeSeconds }
        let meanOffset = average(offsets)
        let variance = offsets.isEmpty ? 0 : offsets.map { ($0 - meanOffset) * ($0 - meanOffset) }.reduce(0, +) / Double(offsets.count)
        let sampled = prepared.sdrDecodedSampleCount
        return V2AlignmentStatistics(
            sampledFrames: sampled,
            matchedFrames: prepared.alignment.matches.count,
            rejectedFrames: prepared.alignment.rejectedFrames,
            matchRatio: sampled > 0 ? Double(prepared.alignment.matches.count) / Double(sampled) : 0,
            meanConfidence: average(confidences),
            medianConfidence: percentile(confidences, 0.50),
            p10Confidence: percentile(confidences, 0.10),
            p50Confidence: percentile(confidences, 0.50),
            p90Confidence: percentile(confidences, 0.90),
            estimatedTimeOffset: prepared.alignment.coarseOffsetSeconds,
            offsetVariance: variance
        )
    }

    static func categories(scenes: [V2SceneEvaluation]) -> [String] {
        guard !scenes.isEmpty else { return ["UNCLASSIFIED_CONTENT"] }
        var result = Set(scenes.flatMap(\.tags))
        let metrics = aggregate(scenes.map(\.metrics))
        if metrics.referenceDiffuseWhiteNits > 150 { result.insert("HIGH_KEY") }
        if metrics.referenceDiffuseWhiteNits < 60 { result.insert("LOW_KEY") }
        if metrics.chromaError > 0.08 || metrics.overSaturationRatio > 0.1 { result.insert("HIGH_SATURATION") }
        if metrics.highlightUnderReachRatio > 0.2 { result.insert("HIGHLIGHT_RICH") }
        if result.isEmpty { result.insert("UNCLASSIFIED_CONTENT") }
        return result.sorted()
    }

    static func percentiles(_ values: [Double]) -> V2Percentiles {
        percentiles(sorted: sortedFinite(values))
    }

    /// `percentiles(_:)` of values already passed through `sortedFinite`.
    static func percentiles(sorted: [Double]) -> V2Percentiles {
        V2Percentiles(
            p1: percentile(sorted: sorted, 0.01), p10: percentile(sorted: sorted, 0.10),
            p25: percentile(sorted: sorted, 0.25), p50: percentile(sorted: sorted, 0.50),
            p75: percentile(sorted: sorted, 0.75), p90: percentile(sorted: sorted, 0.90),
            p95: percentile(sorted: sorted, 0.95), p99: percentile(sorted: sorted, 0.99),
            p999: percentile(sorted: sorted, 0.999)
        )
    }

    static func failureTaxonomy(metrics: V2MetricBreakdown, confidence: Double) -> [String] {
        var result: [String] = []
        if metrics.highlightUnderReachRatio > 0.20 { result.append("HIGHLIGHT_UNDERREACH") }
        if metrics.highlightOvershootRatio > 0.10 { result.append("HIGHLIGHT_OVERSHOOT") }
        if metrics.generatedDiffuseWhiteNits < metrics.referenceDiffuseWhiteNits * 0.8 { result.append("DIFFUSE_WHITE_LOW") }
        if metrics.generatedDiffuseWhiteNits > metrics.referenceDiffuseWhiteNits * 1.2 { result.append("DIFFUSE_WHITE_HIGH") }
        if metrics.midtoneError > 0.25 { result.append("MIDTONE_LOW") }
        if metrics.blackCrushRatio > 0.05 { result.append("BLACK_CRUSH") }
        if metrics.shadowLiftRatio > 0.10 { result.append("SHADOW_LIFT") }
        if metrics.underSaturationRatio > 0.15 { result.append("SATURATION_LOW") }
        if metrics.overSaturationRatio > 0.15 { result.append("SATURATION_HIGH") }
        if metrics.hueP95Error > 0.10 { result.append("HUE_SHIFT") }
        if metrics.temporalFlicker > 0.08 { result.append("TEMPORAL_FLICKER") }
        if confidence < 0.60 { result.append("ALIGNMENT_UNCERTAIN") }
        if metrics.hueP95Error > 0.2 && metrics.luminanceError > 0.4 { result.append("REFERENCE_MISMATCH") }
        return result.isEmpty ? ["UNKNOWN"] : result
    }

    private static func colorMetrics(_ frames: [V2FrameData]) -> (
        chroma: Double, saturation: Double, hueMean: Double, hueP95: Double,
        highChromaHue: Double, skinHue: Double, overSaturation: Double, underSaturation: Double,
        colourDeltaEITP: Double
    ) {
        var chromaErrors: [Double] = []
        var colourErrors: [Double] = []
        var saturationErrors: [Double] = []
        var hueErrors: [Double] = []
        var highChroma: [Double] = []
        var skin: [Double] = []
        var over = 0
        var under = 0
        var count = 0
        for frame in frames {
            // Reference ICtCp is the same for every preset; prepared frames
            // carry it (`ReferenceFrame.withColour()`). Same values either way.
            let cached = frame.reference.colour.flatMap {
                $0.perceptual.count == frame.reference.rgbNits.count ? $0 : nil
            }
            for (index, (reference, generated)) in zip(frame.reference.rgbNits, frame.generated.rgbNits).enumerated() {
                guard reference.x.isFinite, reference.y.isFinite, reference.z.isFinite,
                      generated.x.isFinite, generated.y.isFinite, generated.z.isFinite else {
                    continue
                }
                let ref = cached?.perceptual[index] ?? PerceptualColorV2.ictcp(rgbNits: reference)
                let gen = PerceptualColorV2.ictcp(rgbNits: generated)
                let refChroma = hypot(ref.y, ref.z)
                let genChroma = hypot(gen.y, gen.z)
                let refSaturation = refChroma / max(ref.x, 0.01)
                let genSaturation = genChroma / max(gen.x, 0.01)
                chromaErrors.append(abs(genChroma - refChroma))
                saturationErrors.append(abs(genSaturation - refSaturation))
                if let cached {
                    colourErrors.append(ColourYardstick.deltaEITPColour(
                        referenceICtCp: cached.exact[index], generated: SIMD3<Double>(generated)
                    ))
                } else {
                    colourErrors.append(ColourYardstick.deltaEITPColour(reference: reference, generated: generated))
                }
                if refChroma > 0.01 && genChroma > 0.005 {
                    let hue = PerceptualColorV2.hueError(referenceICtCp: ref, generatedICtCp: gen)
                    hueErrors.append(hue)
                    if refChroma > 0.08 { highChroma.append(hue) }
                    if isSkinLike(reference) { skin.append(hue) }
                }
                if genSaturation > refSaturation * 1.25 + 0.01 { over += 1 }
                if genSaturation < refSaturation * 0.75 - 0.01 { under += 1 }
                count += 1
            }
        }
        return (
            average(chromaErrors), average(saturationErrors), average(hueErrors), percentile(hueErrors, 0.95),
            average(highChroma), average(skin), count > 0 ? Double(over) / Double(count) : 0,
            count > 0 ? Double(under) / Double(count) : 0, average(colourErrors)
        )
    }

    static func temporalMetrics(_ frames: [V2FrameData]) -> (luminance: Double, highlight: Double, flicker: Double) {
        let sorted = frames.sorted { $0.generated.timestampSeconds < $1.generated.timestampSeconds }
        guard sorted.count > 1 else { return (0, 0, 0) }
        let framePairs = sorted.compactMap { frame -> (reference: [Double], generated: [Double])? in
            let pairs = pairedFiniteLuminance([frame])
            guard !pairs.reference.isEmpty else { return nil }
            return (pairs.reference, pairs.generated)
        }
        guard framePairs.count > 1 else { return (0, 0, 0) }
        let referenceMeans = framePairs.map { average($0.reference) }
        let generatedMeans = framePairs.map { average($0.generated) }
        let referenceHighlights = framePairs.map { percentile($0.reference, 0.95) }
        let generatedHighlights = framePairs.map { percentile($0.generated, 0.95) }
        let luma = deltaError(referenceMeans, generatedMeans)
        let highlight = deltaError(referenceHighlights, generatedHighlights)
        var second: [Double] = []
        if sorted.count > 2 {
            for index in 2..<sorted.count {
                let ref = logRatio(referenceMeans[index], referenceMeans[index - 1]) - logRatio(referenceMeans[index - 1], referenceMeans[index - 2])
                let gen = logRatio(generatedMeans[index], generatedMeans[index - 1]) - logRatio(generatedMeans[index - 1], generatedMeans[index - 2])
                second.append(abs(ref - gen))
            }
        }
        return (luma, highlight, average(second))
    }

    private static func structureError(_ frames: [V2FrameData]) -> Double {
        let errors = frames.compactMap { frame -> Double? in
            let count = min(frame.sourceLuma.count, frame.generated.lumaNits.count)
            var source: [Double] = []
            var generated: [Double] = []
            for index in 0..<count {
                let lhs = Double(frame.sourceLuma[index])
                let rhs = Double(frame.generated.lumaNits[index])
                guard lhs.isFinite, rhs.isFinite else { continue }
                source.append(lhs)
                generated.append(rhs)
            }
            guard let correlation = correlation(source, generated) else { return nil }
            return 1 - correlation
        }
        return average(errors)
    }

    /// Builds paired luminance vectors without independently compacting either
    /// side.  Removing invalid values from each array separately changes pixel
    /// correspondence and can compare two different pixels.
    private static func pairedFiniteLuminance(_ frames: [V2FrameData]) -> (
        reference: [Double], generated: [Double], invalid: Int
    ) {
        var reference: [Double] = []
        var generated: [Double] = []
        var invalid = 0
        for frame in frames {
            let count = max(frame.reference.lumaNits.count, frame.generated.lumaNits.count)
            for index in 0..<count {
                guard index < frame.reference.lumaNits.count,
                      index < frame.generated.lumaNits.count else {
                    invalid += 1
                    continue
                }
                let lhs = Double(frame.reference.lumaNits[index])
                let rhs = Double(frame.generated.lumaNits[index])
                guard lhs.isFinite, rhs.isFinite else {
                    invalid += 1
                    continue
                }
                reference.append(lhs)
                generated.append(rhs)
            }
        }
        return (reference, generated, invalid)
    }

    private static func invalidPairedPixelCount(_ frames: [V2FrameData]) -> Int {
        frames.reduce(0) { total, frame in
            let count = max(
                max(frame.reference.lumaNits.count, frame.generated.lumaNits.count),
                max(frame.reference.rgbNits.count, frame.generated.rgbNits.count)
            )
            let invalid = (0..<count).reduce(0) { count, index in
                guard index < frame.reference.lumaNits.count,
                      index < frame.generated.lumaNits.count,
                      index < frame.reference.rgbNits.count,
                      index < frame.generated.rgbNits.count else {
                    return count + 1
                }
                let referenceLuma = frame.reference.lumaNits[index]
                let generatedLuma = frame.generated.lumaNits[index]
                let reference = frame.reference.rgbNits[index]
                let generated = frame.generated.rgbNits[index]
                let vectorFinite = reference.x.isFinite && reference.y.isFinite && reference.z.isFinite &&
                    generated.x.isFinite && generated.y.isFinite && generated.z.isFinite
                return count + (referenceLuma.isFinite && generatedLuma.isFinite && vectorFinite ? 0 : 1)
            }
            return total + invalid
        }
    }

    private static func isSkinLike(_ rgb: SIMD3<Float>) -> Bool {
        let maxValue = max(rgb.x, max(rgb.y, rgb.z))
        guard maxValue > 1 else { return false }
        let normalized = rgb / maxValue
        return normalized.x > normalized.y && normalized.y > normalized.z && normalized.x - normalized.z > 0.12
    }

    private static func diffuseMidtoneMetrics(_ frames: [V2FrameData]) -> (
        error: Double,
        signed: Double,
        positive: Double,
        negative: Double,
        mae: Double,
        overshoot: Double,
        overshootP95: Double,
        sampleCount: Int
    ) {
        var absoluteErrors: [Double] = []
        var signedErrors: [Double] = []
        var positiveOvershoots: [Double] = []
        var negativeUndershoots: [Double] = []
        for frame in frames {
            let count = min(frame.sourceLuma.count, frame.reference.lumaNits.count, frame.generated.lumaNits.count)
            guard count > 0 else { continue }
            for index in 0..<count {
                let source = Double(frame.sourceLuma[index])
                let reference = Double(frame.reference.lumaNits[index])
                let generated = Double(frame.generated.lumaNits[index])
                guard source.isFinite, diffuseMidtoneSourceRange.contains(source),
                      reference.isFinite, generated.isFinite else { continue }
                let signedError = log((generated + 1) / (reference + 1))
                guard signedError.isFinite else { continue }
                absoluteErrors.append(abs(signedError))
                signedErrors.append(signedError)
                positiveOvershoots.append(max(signedError, 0))
                negativeUndershoots.append(max(-signedError, 0))
            }
        }
        guard !absoluteErrors.isEmpty else { return (1, 0, 0, 0, 1, 0, 0, 0) }
        let error = absoluteErrors.reduce(0, +) / Double(absoluteErrors.count)
        let signed = signedErrors.reduce(0, +) / Double(signedErrors.count)
        let positive = positiveOvershoots.reduce(0, +) / Double(positiveOvershoots.count)
        let negative = negativeUndershoots.reduce(0, +) / Double(negativeUndershoots.count)
        let overshoot = positiveOvershoots.reduce(0, +) / Double(positiveOvershoots.count)
        return (
            error,
            signed,
            positive,
            negative,
            error,
            overshoot,
            percentile(positiveOvershoots, 0.95),
            absoluteErrors.count
        )
    }

    /// `sortedReference` is `sortedFinite(reference)`; `logTerms` is
    /// `logErrorTerms(reference, generated)` of the paired arrays.
    ///
    /// The mean log error of the pairs whose reference lies in the
    /// [lower, upper] percentile band. Formerly the band's pairs were filtered
    /// and passed to `logError` (the mean of the same terms); this sums their
    /// precomputed terms in the same (index) order and divides by the same
    /// count, so the result is the same.
    private static func regionError(
        _ reference: [Double], logTerms: [Double], sortedReference: [Double], lower: Double, upper: Double
    ) -> Double {
        guard !reference.isEmpty, !logTerms.isEmpty else { return 1 }
        let low = percentile(sorted: sortedReference, lower)
        let high = percentile(sorted: sortedReference, upper)
        var sum: Double = 0
        var count = 0
        for index in 0..<min(reference.count, logTerms.count) where reference[index] >= low && reference[index] <= high {
            sum += logTerms[index]
            count += 1
        }
        return count > 0 ? sum / Double(count) : 1
    }

    /// The per-pair log error terms, |log((generated + 1) / (reference + 1))|,
    /// formerly computed inside `logError` (now removed) for each region.
    private static func logErrorTerms(_ lhs: [Double], _ rhs: [Double]) -> [Double] {
        (0..<min(lhs.count, rhs.count)).map { logErrorTerm(reference: lhs[$0], generated: rhs[$0]) }
    }

    @inline(__always)
    private static func logErrorTerm(reference: Double, generated: Double) -> Double {
        abs(log((generated + 1) / (reference + 1)))
    }

    /// `meanZip`'s mean of precomputed terms (1 when there are none).
    private static func meanOfTerms(_ terms: [Double]) -> Double {
        guard !terms.isEmpty else { return 1 }
        return terms.reduce(0, +) / Double(terms.count)
    }

    private static func deltaError(_ reference: [Double], _ generated: [Double]) -> Double {
        guard reference.count > 1, generated.count > 1 else { return 0 }
        var values: [Double] = []
        for index in 1..<min(reference.count, generated.count) {
            values.append(abs(logRatio(reference[index], reference[index - 1]) - logRatio(generated[index], generated[index - 1])))
        }
        return average(values)
    }

    private static func logRatio(_ lhs: Double, _ rhs: Double) -> Double {
        log((max(lhs, 0) + 1) / (max(rhs, 0) + 1))
    }

    private static func meanZip(_ lhs: [Double], _ rhs: [Double], transform: (Double, Double) -> Double) -> Double {
        let count = min(lhs.count, rhs.count)
        guard count > 0 else { return 1 }
        return (0..<count).map { transform(lhs[$0], rhs[$0]) }.reduce(0, +) / Double(count)
    }

    private static func fraction(_ pairs: [(Double, Double)], predicate: ((Double, Double)) -> Bool) -> Double {
        guard !pairs.isEmpty else { return 0 }
        return Double(pairs.filter(predicate).count) / Double(pairs.count)
    }

    private static func correlation(_ lhs: [Double], _ rhs: [Double]) -> Double? {
        guard lhs.count == rhs.count, lhs.count > 1 else { return nil }
        let lm = average(lhs), rm = average(rhs)
        var numerator = 0.0, lv = 0.0, rv = 0.0
        for index in lhs.indices {
            let l = lhs[index] - lm, r = rhs[index] - rm
            numerator += l * r; lv += l * l; rv += r * r
        }
        let denominator = sqrt(lv * rv)
        return denominator > 1e-12 ? max(-1, min(1, numerator / denominator)) : nil
    }

    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        CalibrationStatistics.percentileNearestRank(values, fraction)
    }

    /// The finite values in ascending order, the input of `percentile(sorted:_:)`.
    static func sortedFinite(_ values: [Double]) -> [Double] {
        CalibrationStatistics.sortedFinite(values)
    }

    /// `percentile(_:_:)` of values already passed through `sortedFinite`.
    static func percentile(sorted: [Double], _ fraction: Double) -> Double {
        CalibrationStatistics.percentileNearestRank(sorted: sorted, fraction)
    }

    private static func average(_ values: [Double]) -> Double {
        CalibrationStatistics.finiteMean(values)
    }

    private static func finite(_ value: Double) -> Double {
        value.isFinite ? max(value, 0) : 1
    }

    private static func zeroMetric(invalid: Int) -> V2MetricBreakdown {
        V2MetricBreakdown(
            objective: invalid > 0 ? 10 : 0, luminanceError: 0, absoluteNitError: 0, midtoneError: 0,
            diffuseWhiteError: 0, highlightError: 0, shadowError: 0, chromaError: 0, saturationError: 0,
            hueMeanError: 0, hueP95Error: 0, highChromaHueError: 0, skinLikeHueError: 0,
            temporalLuminanceError: 0, highlightPumping: 0, temporalFlicker: 0, sceneCutOvershoot: 0,
            sceneCutRecovery: 0, structureError: 0, clippingRatio: 0, blackCrushRatio: 0, shadowLiftRatio: 0,
            nearBlackContrastLoss: 0, highlightUnderReachRatio: 0, highlightOvershootRatio: 0,
            highlightCompressionError: 0, specularPeakUnderReach: 0, specularPeakOvershoot: 0,
            referenceDiffuseWhiteNits: 0, generatedDiffuseWhiteNits: 0, overSaturationRatio: 0,
            underSaturationRatio: 0, invalidSampleCount: invalid, luminanceRegionErrors: [:], weightedContributions: [:]
        )
    }
}

public enum V2MetricTestProbe {
    public static func compare(reference: [SIMD3<Float>], generated: [SIMD3<Float>]) -> V2MetricBreakdown {
        compareSequence(reference: [reference], generated: [generated])
    }

    public static func compareSequence(reference: [[SIMD3<Float>]], generated: [[SIMD3<Float>]]) -> V2MetricBreakdown {
        let count = min(reference.count, generated.count)
        let frames = (0..<count).map { index -> V2FrameData in
            let referenceFrame = ReferenceFrame(timestampSeconds: Double(index), width: reference[index].count, height: 1, rgbNits: reference[index])
            let generatedFrame = GeneratedFrame(timestampSeconds: Double(index), width: generated[index].count, height: 1, rgbNits: generated[index])
            return V2FrameData(reference: referenceFrame, generated: generatedFrame, sourceLuma: referenceFrame.lumaNits, confidence: 1)
        }
        let scene = SceneRange(id: "test", startSample: 0, endSample: 0, tags: [])
        let parameters = CalibrationParameters(configuration: .hdr)
        return V2MetricsEvaluator.evaluateScene(pairID: "test", scene: scene, frames: frames, configuration: parameters, weights: V2ObjectiveWeights()).metrics
    }
}
