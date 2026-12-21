import Foundation
import simd

/// Small scalar implementation used by mathematical and GPU correctness
/// tests. It is intentionally not used by HDRProcessor's realtime path.
public enum HDRReference {
    public static func toneExpand(
        _ luminance: Float,
        configuration: HDRConfiguration,
        temporalAdaptation: Float = 1,
        sceneStatistics: HDRSceneStatistics? = nil
    ) -> Float {
        let peakRatio = configuration.peakNits / configuration.paperWhiteNits
        let y = min(max(luminance, 0), 1)
        let shoulderStart = 0.68 - 0.20 * configuration.contrastStrength
        let t = smoothstep(shoulderStart, 1, y)
        let shoulder = t * t * (3 - 2 * t)
        let strength = min(max(configuration.highlightStrength * temporalAdaptation, 0), 1)
        if configuration.toneCurveRevision == .legacyV2 {
            let shadowGate = smoothstep(0.035, 0.48, y)
            let protection = 1 - configuration.shadowProtection * (1 - shadowGate)
            let expansion = (peakRatio - 1) * strength * shoulder * y * protection
            return min(max(y + expansion, y), peakRatio)
        }
        if configuration.toneCurveRevision == .sceneRelativeV4 {
            let statistics = sceneStatistics ?? .neutral
            let shadowFloor = statistics.shadowFloor
            let shadowTop = statistics.shadowTop
            let shadowWeight = 1 - smoothstep(shadowFloor, shadowTop, y)

            // A small broad expansion gives shadowProtection a real, isolated
            // control axis. It is zero at black, grows through the
            // scene-relative shadow band, and is independent of the
            // highlight shoulder. The shoulder itself remains unchanged.
            let lowMidTransition = smoothstep(shadowFloor, shadowTop, y)
            let lowMidExpansion = (peakRatio - 1) * strength * 0.08 * lowMidTransition * y
            let shoulderExpansion = (peakRatio - 1) * strength * shoulder * y
            let protection = 1 - 0.90 * configuration.shadowProtection * shadowWeight
            let expanded = y + (lowMidExpansion + shoulderExpansion) * protection
            return min(max(expanded, y), peakRatio)
        }
        if configuration.toneCurveRevision == .sceneRelativeV6Candidate {
            return HDRV6ToneCurveMath.toneExpand(
                y,
                configuration: configuration,
                temporalAdaptation: temporalAdaptation,
                sceneStatistics: sceneStatistics
            )
        }
        if configuration.toneCurveRevision == .sceneAdaptiveV62Candidate {
            return HDRV62ToneCurveMath.toneExpand(
                y,
                configuration: configuration,
                temporalAdaptation: temporalAdaptation,
                sceneStatistics: sceneStatistics
            )
        }

        let shadowPresence = smoothstep(0.002, 0.025, y) * (1 - smoothstep(0.12, 0.48, y))
        let shadowAttenuation = 0.18 * configuration.shadowProtection * shadowPresence
        let protectedBase = y * (1 - shadowAttenuation)
        let expansion = (peakRatio - 1) * strength * shoulder * y
        return min(max(protectedBase + expansion, 0), peakRatio)
    }

    public static func process(
        signalRGB: SIMD3<Float>,
        configuration: HDRConfiguration,
        transferFunction: HDRTransferFunction = .bt709,
        inputPrimaries: HDRInputPrimaries = .bt709,
        temporalAdaptation: Float = 1,
        sceneStatistics: HDRSceneStatistics? = nil,
        skinRegion: SIMD2<Float>? = nil,
        highlightArea: Float = 0,
        broadSurface: Float = 0
    ) -> SIMD4<Float> {
        let signal = SIMD3<Float>(
            min(max(signalRGB.x, 0), 1),
            min(max(signalRGB.y, 0), 1),
            min(max(signalRGB.z, 0), 1)
        )
        let decode = transferFunction.interpreted(by: configuration.sdrTransferInterpretation)
        var linear = SIMD3<Float>(
            HDRColorMath.inverseTransfer(signal.x, function: decode),
            HDRColorMath.inverseTransfer(signal.y, function: decode),
            HDRColorMath.inverseTransfer(signal.z, function: decode)
        )
        if decode == .youtubeHLGInverseLuminanceGain {
            linear = HDRColorMath.youtubeHLGLuminanceGain(linear)
        }
        let trim = configuration.effectiveYouTubeTrim(for: decode)
        if trim.tone > 0 || trim.chroma > 0 {
            linear = HDRColorMath.youtubeTrim(linear, signal: signal, tone: trim.tone, chroma: trim.chroma,
                                              table: configuration.youtubeTrimTable)
        }
        if let toBT709 = HDRColorMath.toBT709(inputPrimaries) {
            linear = simd_max(toBT709 * linear, SIMD3<Float>(repeating: 0))
        }
        let luminance = max(simd_dot(linear, HDRColorMath.bt709Luminance), 0)
        let impact = min(max(configuration.perceptualImpact, 0), 1)
        let isYouTubeDecode = decode == .youtubeHLGInverse || decode == .youtubeHLGInverseLuminanceGain
        let outputLevelBase = configuration.effectiveOutputLevel(for: decode)
        let skinW = impact > 0 ? skinHighlightWeight(signal) : 0
        let maxLinear = min(max(max(linear.x, max(linear.y, linear.z)), 0), 1)
        let driverLuminance: Float
        if impact > 0, !isYouTubeDecode {
            let emissiveMix = min(1, impact * 1.35) * (1 - skinW) * smoothstep(0.30, 0.80, maxLinear)
            driverLuminance = luminance + (maxLinear - luminance) * emissiveMix
        } else {
            driverLuminance = luminance
        }
        let driverExpanded = toneExpand(
            driverLuminance,
            configuration: configuration,
            temporalAdaptation: temporalAdaptation,
            sceneStatistics: sceneStatistics
        )
        // A fixed denominator floor attenuates valid near-black light twice.
        // Positive RGB has positive luminance, so only exact black needs a guard.
        var gain = driverLuminance > 0 ? driverExpanded / driverLuminance : 0
        var expandedLuminance = impact > 0 && !isYouTubeDecode ? luminance * gain : driverExpanded
        let knee = highlightAreaKnee(configuration: configuration)
        if configuration.highlightAreaAwareness > 0, highlightArea > 0, driverLuminance > knee {
            // Only the expansion above the knee is reduced, so the result is
            // continuous at the knee and keeps the curve's order.
            let kneeExpanded = toneExpand(
                knee,
                configuration: configuration,
                temporalAdaptation: temporalAdaptation,
                sceneStatistics: sceneStatistics
            )
            var reduction = highlightAreaReduction(mask: highlightArea, configuration: configuration)
            if impact > 0 {
                let sMax = max(signal.x, max(signal.y, signal.z))
                let breakthrough = 1 - 0.35 * impact * smoothstep(0.92, 1.0, sMax) * (1 - smoothstep(0.55, 0.85, highlightArea))
                reduction *= breakthrough
            }
            let curveCurrent = driverLuminance * gain
            let reduced = kneeExpanded + (curveCurrent - kneeExpanded) * (1 - reduction)
            let clamped = min(curveCurrent, max(reduced, driverLuminance))
            gain = clamped / driverLuminance
            expandedLuminance = luminance * gain
        }
        if impact > 0, !isYouTubeDecode {
            let toeDepth: Float
            switch decode {
            case .bt709, .sRGB: toeDepth = 0.28 * impact
            case .bt709ShadowToe: toeDepth = 0.10 * impact
            default: toeDepth = 0
            }
            if toeDepth > 0 {
                let toeBand = smoothstep(0.0015, 0.018, luminance) * (1 - smoothstep(0.08, 0.30, luminance))
                let shadowFactor = 1 - toeDepth * toeBand
                gain *= shadowFactor
                expandedLuminance *= shadowFactor
            }
        }
        // Output level (YouTube decodes): before skin protection, which works
        // in on-screen units; the saturation compensation stays in curve units.
        // The midtone scale (HDRWindow) multiplies the level, so it acts where
        // the level does; 1 when off, which leaves every value unchanged.
        let midtoneScale = configuration.sdrMidtoneAnchor ? sdrMidtoneScale(
            configuration: configuration, transferFunction: transferFunction, inputPrimaries: inputPrimaries,
            temporalAdaptation: temporalAdaptation, sceneStatistics: sceneStatistics) : 1
        let outputLevel = outputLevelBase * midtoneScale
        gain *= outputLevel
        expandedLuminance *= outputLevel
        if impact > 0, isYouTubeDecode, configuration.highlightAreaAwareness > 0, highlightArea > 0, expandedLuminance > 1.10 {
            let ytReduction = 0.72 * impact * configuration.highlightAreaAwareness *
                smoothstep(HDRConfiguration.highlightAreaBroadLow, HDRConfiguration.highlightAreaBroadHigh, highlightArea)
            let held = 1.10 + (expandedLuminance - 1.10) * (1 - ytReduction)
            gain *= held / expandedLuminance
            expandedLuminance = held
        }
        if impact > 0, expandedLuminance > 0 {
            let rawPeakRatio = configuration.peakNits / configuration.paperWhiteNits
            let coreCeiling = (configuration.outputMode == .edr ? min(rawPeakRatio, configuration.masteringHeadroom) : rawPeakRatio) * outputLevel
            if expandedLuminance < coreCeiling {
                let smallArea = 1 - smoothstep(0.10, 0.42, max(highlightArea, broadSurface))
                let coreSignal = isYouTubeDecode ? min(max(expandedLuminance / max(outputLevel, 1), 0), 1) : driverLuminance
                let coreBoost = 1 + 0.52 * impact * smallArea * (1 - skinW) * smoothstep(0.60, 0.98, coreSignal)
                if coreBoost > 1 {
                    let boosted = (coreBoost * expandedLuminance) /
                        max(1 + (coreBoost - 1) * (expandedLuminance / max(coreCeiling, 1e-6)), 1e-6)
                    gain *= boosted / expandedLuminance
                    expandedLuminance = boosted
                }
            }
        }
        let ceiling = HDRConfiguration.skinHighlightCeiling(for: decode)
        if configuration.skinHighlightProtection > 0, expandedLuminance > ceiling {
            let region = skinRegion ?? flatFieldSkinRegion(signal)
            let weight = max(skinHighlightWeight(signal) * smoothstep(0.05, 0.20, region.x),
                             smoothstep(0.25, 0.50, region.y)) * configuration.skinHighlightProtection
            if weight > 0 {
                let rolled = skinRolledLuminance(expandedLuminance, ceiling: ceiling)
                let protectedLuminance = expandedLuminance + (rolled - expandedLuminance) * weight
                gain *= protectedLuminance / expandedLuminance
                expandedLuminance = protectedLuminance
            }
        }
        // Broad bright surfaces held at their SDR luminance (HDRWindow).
        if configuration.broadSurfaceSDR > 0, broadSurface > 0, expandedLuminance > 0 {
            let weight = configuration.broadSurfaceSDR * smoothstep(
                HDRConfiguration.highlightAreaBroadLow, HDRConfiguration.highlightAreaBroadHigh, broadSurface)
            let sdr = sdrDisplayLuminance(signal)
            if weight > 0, expandedLuminance > sdr {
                let held = expandedLuminance - weight * (expandedLuminance - sdr)
                gain *= held / expandedLuminance
                expandedLuminance = held
            }
        }
        var expanded = linear * gain
        var chromaReduction = highlightChromaReduction(
            expandedLuminance: expandedLuminance / outputLevel,
            configuration: configuration
        )
        if impact > 0 {
            chromaReduction *= (1 - 0.75 * impact * (1 - skinW))
        }
        expanded = simd_mix(expanded, SIMD3(repeating: expandedLuminance), SIMD3(repeating: min(max(chromaReduction, 0), 1)))

        var bt2020 = HDRColorMath.bt709ToBT2020 * expanded
        // youtube-hlg-lut-v2 forms (ii) and (iii): the colour step after the
        // curve, on exactly when the trim is effective.
        if trim.tone > 0 || trim.chroma > 0, configuration.youtubeTrimTable.hasColourStep {
            bt2020 = HDRColorMath.youtubeColourStep(bt2020, signal: signal, table: configuration.youtubeTrimTable,
                                                    strength: trim.chroma)
        }
        let chromaExpansion = configuration.effectiveChromaExpansion(for: decode)
        if impact > 0 {
            if !isYouTubeDecode {
                let baseChroma = max(chromaExpansion, 1 + 0.22 * impact)
                let hiChroma = 0.30 * impact * smoothstep(0.45, 0.95, maxLinear)
                let factor = 1 + (baseChroma + hiChroma - 1) * (1 - skinW)
                bt2020 = HDRColorMath.limitToDisplayP3(expandChroma(bt2020, factor: factor))
            } else {
                let factor = 1 + 0.12 * impact * (1 - skinW) * smoothstep(1.5, 4.0, expandedLuminance)
                bt2020 = HDRColorMath.limitToDisplayP3(expandChroma(bt2020, factor: factor))
            }
        } else if chromaExpansion > 1 {
            let factor = 1 + (chromaExpansion - 1) * (1 - skinHighlightWeight(signal))
            bt2020 = expandChroma(bt2020, factor: factor)
        }
        let outputPeakRatio = configuration.effectiveOutputCeiling(for: decode)
        bt2020 = gamutCompress(bt2020, luminance: simd_dot(bt2020, HDRColorMath.bt2020Luminance), peakRatio: outputPeakRatio)
        bt2020 = SIMD3<Float>(
            min(max(bt2020.x, 0), outputPeakRatio),
            min(max(bt2020.y, 0), outputPeakRatio),
            min(max(bt2020.z, 0), outputPeakRatio)
        )

        switch configuration.outputMode {
        case .edr:
            return SIMD4(bt2020.x, bt2020.y, bt2020.z, 1)
        case .pq:
            return SIMD4(
                HDRColorMath.pqEncode(nits: bt2020.x * configuration.paperWhiteNits),
                HDRColorMath.pqEncode(nits: bt2020.y * configuration.paperWhiteNits),
                HDRColorMath.pqEncode(nits: bt2020.z * configuration.paperWhiteNits),
                1
            )
        }
    }

    // MARK: - HDRWindow: midtone scale and broad surfaces held at SDR

    /// The luminance a signal has when shown as SDR on this Mac: sRGB EOTF of
    /// each channel (signal clamped to 0...1), BT.709 luma; SDR white = 1.
    public static func sdrDisplayLuminance(_ signal: SIMD3<Float>) -> Float {
        let s = simd_clamp(signal, SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1))
        return simd_dot(SIMD3(HDRColorMath.inverseTransfer(s.x, function: .sRGB),
                              HDRColorMath.inverseTransfer(s.y, function: .sRGB),
                              HDRColorMath.inverseTransfer(s.z, function: .sRGB)), HDRColorMath.bt709Luminance)
    }

    /// The midtone scale g = min(S(128/255) / E128, 1): E128 is the
    /// luminance `process` gives a neutral code-128 pixel with these inputs
    /// and both HDRWindow settings off. 1 when `sdrMidtoneAnchor` is off.
    public static func sdrMidtoneScale(
        configuration: HDRConfiguration,
        transferFunction: HDRTransferFunction,
        inputPrimaries: HDRInputPrimaries = .bt709,
        temporalAdaptation: Float,
        sceneStatistics: HDRSceneStatistics?
    ) -> Float {
        guard configuration.sdrMidtoneAnchor else { return 1 }
        var plain = configuration
        plain.sdrMidtoneAnchor = false
        plain.broadSurfaceSDR = 0
        plain.outputMode = .edr
        let grey = SIMD3<Float>(repeating: 128.0 / 255.0)
        let out = process(signalRGB: grey, configuration: plain, transferFunction: transferFunction,
                          inputPrimaries: inputPrimaries, temporalAdaptation: temporalAdaptation,
                          sceneStatistics: sceneStatistics)
        let expanded = simd_dot(SIMD3(out.x, out.y, out.z), HDRColorMath.bt2020Luminance)
        let target = sdrDisplayLuminance(grey)
        guard expanded > target else { return 1 }
        return target / expanded
    }

    /// How bright a point's SDR luminance is for the broad-surface mask, 0...1.
    public static func broadSurfaceBrightness(_ displayLuminance: Float) -> Float {
        smoothstep(HDRConfiguration.broadSurfaceBrightLow, HDRConfiguration.broadSurfaceBrightHigh, displayLuminance)
    }

    /// The broad-surface mask of a row-major SDR-luminance plane: the same
    /// size and chain as `highlightAreaMask`, with `broadSurfaceBrightness`
    /// per point. Sample it with `sampleHighlightAreaMask`.
    public static func broadSurfaceMask(displayLuminance: [Float], width: Int, height: Int) -> [Float] {
        brightAreaMask(plane: displayLuminance, width: width, height: height, brightness: broadSurfaceBrightness)
    }

    // MARK: - Area-aware highlights (mirrors the highlightArea* kernels)

    /// Size of the bright-area mask for a frame.
    public static func highlightAreaMaskSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let maskHeight = min(HDRConfiguration.highlightAreaMaskRows, height)
        let scaled = Int((Float(maskHeight) * Float(width) / Float(height)).rounded())
        return (min(max(scaled, min(16, width)), 256), maskHeight)
    }

    /// How bright a linear luminance is for the mask, 0...1: zero up to the
    /// lower part of the curve's shoulder, one well inside it.
    public static func highlightAreaBrightness(_ luminance: Float, configuration: HDRConfiguration) -> Float {
        let shoulderStart = 0.68 - 0.20 * min(max(configuration.contrastStrength, 0), 1)
        let span = 1 - shoulderStart
        return smoothstep(shoulderStart + HDRConfiguration.highlightAreaBrightLow * span,
                          shoulderStart + HDRConfiguration.highlightAreaBrightHigh * span,
                          luminance)
    }

    /// Linear luminance where "bright" begins. Pixels at or below it are
    /// never changed; above it, part of the further expansion is removed.
    public static func highlightAreaKnee(configuration: HDRConfiguration) -> Float {
        let shoulderStart = 0.68 - 0.20 * min(max(configuration.contrastStrength, 0), 1)
        return shoulderStart + HDRConfiguration.highlightAreaBrightLow * (1 - shoulderStart)
    }

    /// Share of the expansion above the knee removed from a pixel whose
    /// sampled mask value is `mask`.
    public static func highlightAreaReduction(mask: Float, configuration: HDRConfiguration) -> Float {
        configuration.highlightAreaAwareness * HDRConfiguration.highlightAreaMaximumReduction *
            smoothstep(HDRConfiguration.highlightAreaBroadLow, HDRConfiguration.highlightAreaBroadHigh, mask)
    }

    /// The bright-area mask of a row-major linear-luminance plane: coverage
    /// (4x4 points per cell), 5x5 mean, 7x7 maximum, 3x3 tent. The maximum
    /// carries a broad surface's interior value out to its border; it reaches
    /// one cell further than the mean so a border that falls inside a cell
    /// still sees a full interior value.
    public static func highlightAreaMask(
        luminance: [Float],
        width: Int,
        height: Int,
        configuration: HDRConfiguration,
        transferFunction: HDRTransferFunction = .bt709,
        outputLevel: Float? = nil
    ) -> [Float] {
        let impact = min(max(configuration.perceptualImpact, 0), 1)
        let decode = transferFunction.interpreted(by: configuration.sdrTransferInterpretation)
        let isYouTubeDecode = decode == .youtubeHLGInverse || decode == .youtubeHLGInverseLuminanceGain
        let effectiveLevel = outputLevel ?? configuration.effectiveOutputLevel(for: decode)
        return brightAreaMask(plane: luminance, width: width, height: height) { sample in
            var lum = max(sample, 0)
            if impact > 0, isYouTubeDecode {
                let scaled = min(max(lum * effectiveLevel * 0.85, 0), 1)
                lum += (scaled - lum) * impact
            }
            return highlightAreaBrightness(lum, configuration: configuration)
        }
    }

    /// Coverage (4x4 points per cell) of `brightness` over `plane`, then the
    /// 5x5 mean, 7x7 maximum and 3x3 tent shared by both masks.
    private static func brightAreaMask(
        plane luminance: [Float], width: Int, height: Int, brightness: (Float) -> Float
    ) -> [Float] {
        let size = highlightAreaMaskSize(width: width, height: height)
        let maskWidth = size.width, maskHeight = size.height
        func filtered(_ source: [Float], _ body: (_ at: (Int, Int) -> Float, _ x: Int, _ y: Int) -> Float) -> [Float] {
            var result = [Float](repeating: 0, count: source.count)
            for y in 0..<maskHeight {
                for x in 0..<maskWidth {
                    result[y * maskWidth + x] = body({ sx, sy in
                        source[min(max(sy, 0), maskHeight - 1) * maskWidth + min(max(sx, 0), maskWidth - 1)]
                    }, x, y)
                }
            }
            return result
        }
        var coverage = [Float](repeating: 0, count: maskWidth * maskHeight)
        for j in 0..<maskHeight {
            for i in 0..<maskWidth {
                var sum: Float = 0
                for q in 0..<4 {
                    let y = min(Int((Float(j) + (Float(q) + 0.5) / 4) * Float(height) / Float(maskHeight)), height - 1)
                    for p in 0..<4 {
                        let x = min(Int((Float(i) + (Float(p) + 0.5) / 4) * Float(width) / Float(maskWidth)), width - 1)
                        sum += brightness(luminance[y * width + x])
                    }
                }
                coverage[j * maskWidth + i] = sum / 16
            }
        }
        let mean = filtered(coverage) { at, x, y in
            var sum: Float = 0
            for dy in -2...2 { for dx in -2...2 { sum += at(x + dx, y + dy) } }
            return sum / 25
        }
        let maximum = filtered(mean) { at, x, y in
            var value: Float = 0
            for dy in -3...3 { for dx in -3...3 { value = max(value, at(x + dx, y + dy)) } }
            return value
        }
        return filtered(maximum) { at, x, y in
            var sum: Float = 0
            for dy in -1...1 { for dx in -1...1 { sum += at(x + dx, y + dy) * Float((2 - abs(dx)) * (2 - abs(dy))) } }
            return sum / 16
        }
    }

    /// Bilinear, edge-clamped mask value at the centre of frame pixel (x, y).
    public static func sampleHighlightAreaMask(
        _ mask: [Float], maskWidth: Int, maskHeight: Int, x: Int, y: Int, width: Int, height: Int
    ) -> Float {
        let u = (Float(x) + 0.5) / Float(width) * Float(maskWidth) - 0.5
        let v = (Float(y) + 0.5) / Float(height) * Float(maskHeight) - 0.5
        let x0 = Int(u.rounded(.down)), y0 = Int(v.rounded(.down))
        let fx = u - Float(x0), fy = v - Float(y0)
        func at(_ sx: Int, _ sy: Int) -> Float {
            mask[min(max(sy, 0), maskHeight - 1) * maskWidth + min(max(sx, 0), maskWidth - 1)]
        }
        let top = at(x0, y0) + (at(x0 + 1, y0) - at(x0, y0)) * fx
        let bottom = at(x0, y0 + 1) + (at(x0 + 1, y0 + 1) - at(x0, y0 + 1)) * fx
        return top + (bottom - top) * fy
    }

    /// Compresses luminance above `ceiling` with a slope easing from 1 to
    /// 0.02. Mirrors the Metal `skinRolledLuminance`.
    static func skinRolledLuminance(_ y: Float, ceiling: Float) -> Float {
        let over = y - ceiling
        return over <= 0 ? y : ceiling + over * (0.02 + 0.98 * 0.1 / (0.1 + over))
    }

    /// The kernel's ring test on a flat field of `signal`: every sample is as
    /// bright as the pixel, and skin-coloured when the pixel is.
    static func flatFieldSkinRegion(_ signal: SIMD3<Float>) -> SIMD2<Float> {
        let luma = simd_dot(signal, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        guard luma >= 0.5, signal.x + 0.02 >= signal.z else { return SIMD2(1, 0) }
        return SIMD2(1, skinHighlightWeight(signal) >= 0.5 ? 1 : 0)
    }

    /// Moves linear BT.2020 colour away from neutral at constant luminance.
    /// c, the share of the way from neutral to the gamut edge (the point where
    /// the lowest channel reaches 0), becomes k*c / (1 + (k-1)*c): weak colour
    /// is scaled by k, colour on the edge stays, nothing crosses it. Colour
    /// already outside the gamut is left to `gamutCompress`. Mirrors the Metal
    /// `expandChroma`.
    static func expandChroma(_ rgb: SIMD3<Float>, factor: Float) -> SIMD3<Float> {
        let luminance = simd_dot(rgb, HDRColorMath.bt2020Luminance)
        let minimum = min(rgb.x, min(rgb.y, rgb.z))
        guard factor > 1, luminance > 0, minimum >= 0, minimum < luminance else { return rgb }
        let c = (luminance - minimum) / luminance
        let scale = factor / (1 + (factor - 1) * c)
        let neutral = SIMD3<Float>(repeating: luminance)
        return neutral + (rgb - neutral) * scale
    }

    /// How skin-like a signal RGB is (0...1). Mirrors the Metal
    /// `skinHighlightWeight`.
    static func skinHighlightWeight(_ s: SIMD3<Float>) -> Float {
        if s.z > s.x, s.z > s.y { return 0 }
        let high = max(s.x, s.y)
        let range = high - min(s.x, min(s.y, s.z))
        guard range > 1e-5, high > 1e-5 else { return 0 }
        let hue = s.x >= s.y ? 60 * (s.y - s.z) / range : 120 + 60 * (s.z - s.x) / range
        let saturation = range / high
        let hueWeight = smoothstep(-35, -20, hue) * (1 - smoothstep(76, 86, hue))
        let saturationWeight = smoothstep(0.025, 0.06, saturation) * (1 - smoothstep(0.40, 0.55, saturation))
        let yellowness = smoothstep(58, 66, hue)
        let yellowLimit = 1 + ((1 - smoothstep(0.22, 0.32, saturation)) - 1) * yellowness
        return hueWeight * saturationWeight * yellowLimit
    }

    private static func gamutCompress(_ rgb: SIMD3<Float>, luminance: Float, peakRatio: Float) -> SIMD3<Float> {
        let safeLuminance = max(luminance, 0)
        let minimum = min(rgb.x, min(rgb.y, rgb.z))
        let maximum = max(rgb.x, max(rgb.y, rgb.z))
        var chromaScale: Float = 1
        if minimum < 0, safeLuminance > 0 {
            chromaScale = min(chromaScale, safeLuminance / max(safeLuminance - minimum, 1e-6))
        }
        if maximum > peakRatio, maximum > safeLuminance {
            chromaScale = min(chromaScale, max(peakRatio - safeLuminance, 0) / max(maximum - safeLuminance, 1e-6))
        }
        return SIMD3(repeating: safeLuminance) + (rgb - SIMD3(repeating: safeLuminance)) * min(max(chromaScale, 0), 1)
    }

    /// Highlight-only chroma compression in the fixed tone-output domain.
    /// Internal visibility lets tests assert continuity independently of the
    /// GPU/reference pixel-parity checks.
    static func highlightChromaReduction(
        expandedLuminance: Float,
        configuration: HDRConfiguration
    ) -> Float {
        let peakRatio = configuration.peakNits / configuration.paperWhiteNits
        return configuration.saturationCompensation *
            smoothstep(1, max(1.001, peakRatio), expandedLuminance) * 0.35
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ value: Float) -> Float {
        let denominator = max(edge1 - edge0, 1e-6)
        let t = min(max((value - edge0) / denominator, 0), 1)
        return t * t * (3 - 2 * t)
    }
}
