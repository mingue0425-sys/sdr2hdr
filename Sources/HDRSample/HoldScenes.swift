import Foundation
import HDRCore
import simd

// Scenes for the broad-surface hold table (spec step 0.4,
// docs/superpowers/specs/2026-11-14-hdr-window-overlay-design.md). Twin:
// Tests/HDRCoreTests/BroadSurfaceHoldTests.swift repeats these scenes and
// criterion4Code; keep both in step.

/// The criterion-4 window layout: neutral codes for a W x H window.
func criterion4Code(x: Int, y: Int, width: Int, height: Int) -> UInt8 {
    let u = Double(height) / 1664
    func inRange(_ v: Int, _ lower: Double, _ upper: Double) -> Bool {
        Double(v) >= lower * u && Double(v) < upper * u
    }
    if x < width / 2 {
        if inRange(x, 600, 610) && inRange(y, 800, 810) { return 30 }   // dark text block
        return 255                                                         // white page
    }
    if Double(y) < 700 * u { return 242 }                                  // grey panel
    if inRange(y, 1000, 1033) { return 255 }                               // thin bar
    if inRange(x, 2000, 2040) && inRange(y, 1300, 1340) { return 255 }     // spot
    return 30
}

enum HoldScene: String, CaseIterable {
    case whitePage, criterion4, darkVideo

    static let width = 2560, height = 1664

    func code(x: Int, y: Int) -> UInt8 {
        switch self {
        case .whitePage: return 255
        case .criterion4: return criterion4Code(x: x, y: y, width: Self.width, height: Self.height)
        case .darkVideo:
            let spot = (2000..<2040).contains(x) && (1300..<1340).contains(y)
            return spot ? 255 : 30
        }
    }
}

/// Linear luminance of a neutral code under the configuration's decode, as
/// `HDRReference.process` and the GPU `linearizeSignal` compute it.
func decodedLuminance(code: UInt8, configuration: HDRConfiguration) -> Float {
    let s = Float(code) / 255
    let signal = SIMD3<Float>(repeating: s)
    let decode = HDRTransferFunction.bt709.interpreted(by: configuration.sdrTransferInterpretation)
    var linear = SIMD3<Float>(repeating: HDRColorMath.inverseTransfer(s, function: decode))
    if decode == .youtubeHLGInverseLuminanceGain {
        linear = HDRColorMath.youtubeHLGLuminanceGain(linear)
    }
    let trim = configuration.effectiveYouTubeTrim(for: decode)
    linear = HDRColorMath.youtubeTrim(linear, signal: signal, tone: trim.tone, chroma: trim.chroma)
    return min(max(simd_dot(linear, HDRColorMath.bt709Luminance), 0), 1)
}

/// The statistics the processor's estimator would settle on for a still
/// scene: its 16 x 9 sample grid (estimate*TemporalLuminance kernels).
func holdSceneStatistics(_ scene: HoldScene, configuration: HDRConfiguration) -> HDRSceneStatistics {
    let w = HoldScene.width, h = HoldScene.height
    var samples: [Float] = []
    for gy in 0..<9 {
        for gx in 0..<16 {
            let x = min((gx * w + w / 2) / 16, w - 1)
            let y = min((gy * h + h / 2) / 9, h - 1)
            samples.append(decodedLuminance(code: scene.code(x: x, y: y), configuration: configuration))
        }
    }
    return HDRSceneStatistics(samples: samples)
}
