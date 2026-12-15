import AVFoundation
import CoreVideo
import Foundation
import HDRCore
import HDRPlayerKit
import Metal

private func argumentValue(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

/// Spec step 0.4: for each preset/decode and scene, the engine's on-screen
/// luminance E against the SDR luminance S of every neutral code, and c0,
/// the code from which E stays above S.
private func writeHoldTable(to path: String) throws {
    let cases: [(String, HDRSDRTransferInterpretation)] = [
        ("calibrated-v5", .bt709InverseOETFSceneLinear),
        ("calibrated-v6-youtube", .youtubeHLGDerivedInverseLuminanceGain),
        ("calibrated-v7-youtube", .youtubeHLGDerivedInverseLuminanceGain)
    ]
    var entries: [[String: Any]] = []
    for (preset, decode) in cases {
        var options = PlayerOptions()
        options.preset = preset
        options.sdrTransferInterpretation = decode
        let configuration = try options.baseConfiguration()
        for scene in HoldScene.allCases {
            let statistics = holdSceneStatistics(scene, configuration: configuration)
            var rows: [[String: Any]] = []
            var e = [Float](), s = [Float]()
            for code in 0...255 {
                let signal = Float(code) / 255
                let out = HDRReference.process(
                    signalRGB: SIMD3(repeating: signal), configuration: configuration, transferFunction: .bt709,
                    temporalAdaptation: 1, sceneStatistics: statistics)
                let luminance = simd_dot(SIMD3(out.x, out.y, out.z), HDRColorMath.bt2020Luminance)
                let sdr = HDRColorMath.inverseTransfer(signal, function: .sRGB)
                e.append(luminance); s.append(sdr)
                rows.append(["code": code, "E": Double(luminance), "S": Double(sdr)])
            }
            var c0 = 256
            while c0 > 0 && e[c0 - 1] > s[c0 - 1] { c0 -= 1 }
            let below = (0..<c0).filter { e[$0] > s[$0] }
            entries.append(["preset": preset, "decode": decode.cliName, "scene": scene.rawValue,
                            "rows": rows, "c0": c0, "codesAboveSDRBelowC0": below])
            print("\(preset) \(decode.cliName) \(scene.rawValue): c0 = \(c0)" +
                  (c0 < 256 ? String(format: " (S = %.3f)", s[c0]) : "") +
                  String(format: ", E(255) = %.3f", e[255]) +
                  (below.isEmpty ? "" : ", E > S below c0 at \(below.count) codes (\(below.first!)…\(below.last!))"))
        }
    }
    let document: [String: Any] = ["version": 1, "generatedBy": "HDRSample --hold-table", "cases": entries]
    let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: URL(fileURLWithPath: path))
}

/// Spec step 0.4, second pass (after the user chose the midtone scale on
/// 2026-11-14): the overlay scales the engine's output by
/// g = S(128) / E(128), E taken with the frame's own scene statistics (the
/// processor recomputes g every frame), then holds broad surfaces. For each case
/// and scene, the anchored luminance g·E and the held luminance of a fully
/// masked uniform surface, H = gE − w·max(gE − S, 0) with
/// w = smoothstep(0.30, 0.70, smoothstep(low, high, S)) (a uniform surface's
/// mask is its point brightness); the table checks H never decreases as the
/// code rises.
private func writeAnchoredHoldTable(to path: String, low: Float, high: Float) throws {
    func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
    func luminance(_ code: Int, _ configuration: HDRConfiguration, _ statistics: HDRSceneStatistics) -> Float {
        let out = HDRReference.process(
            signalRGB: SIMD3(repeating: Float(code) / 255), configuration: configuration, transferFunction: .bt709,
            temporalAdaptation: 1, sceneStatistics: statistics)
        return simd_dot(SIMD3(out.x, out.y, out.z), HDRColorMath.bt2020Luminance)
    }
    let cases: [(String, HDRSDRTransferInterpretation)] = [
        ("calibrated-v5", .bt709InverseOETFSceneLinear),
        ("calibrated-v6-youtube", .youtubeHLGDerivedInverseLuminanceGain),
        ("calibrated-v7-youtube", .youtubeHLGDerivedInverseLuminanceGain)
    ]
    var entries: [[String: Any]] = []
    var allOrdered = true
    for (preset, decode) in cases {
        var options = PlayerOptions()
        options.preset = preset
        options.sdrTransferInterpretation = decode
        let configuration = try options.baseConfiguration()
        let sMid = HDRColorMath.inverseTransfer(128 / 255, function: .sRGB)
        for scene in HoldScene.allCases {
            let statistics = holdSceneStatistics(scene, configuration: configuration)
            let g = min(sMid / luminance(128, configuration, statistics), 1)
            var rows: [[String: Any]] = []
            var held = [Float]()
            var weights = [Float]()
            for code in 0...255 {
                let e = luminance(code, configuration, statistics)
                let s = HDRColorMath.inverseTransfer(Float(code) / 255, function: .sRGB)
                let anchored = g * e
                // A uniform surface's mask equals its point brightness; the
                // hold weight then takes the 0.30...0.70 breadth step.
                let w = smoothstep(0.30, 0.70, smoothstep(low, high, s))
                let h = anchored - w * max(anchored - s, 0)
                weights.append(w)
                held.append(h)
                rows.append(["code": code, "E": Double(e), "S": Double(s), "gE": Double(anchored), "held": Double(h)])
            }
            let decreasing = (1...255).filter { held[$0] < held[$0 - 1] }
            // Smallest step where the hold acts (w > 0 at either code), and its code.
            let acting = (1...255).filter { weights[$0] > 0 || weights[$0 - 1] > 0 }
            let minStepCode = acting.min { held[$0] - held[$0 - 1] < held[$1] - held[$1 - 1] }!
            let minStep = held[minStepCode] - held[minStepCode - 1]
            let maxBelowWhite = held[0..<255].max()!
            allOrdered = allOrdered && decreasing.isEmpty
            entries.append(["preset": preset, "decode": decode.cliName, "scene": scene.rawValue, "g": Double(g),
                            "rows": rows, "decreasingCodes": decreasing, "minStep": Double(minStep), "minStepCode": minStepCode])
            let gE128 = rows[128]["gE"] as! Double, s128 = rows[128]["S"] as! Double
            let gE255 = rows[255]["gE"] as! Double
            print(String(format: "%@ %@ %@: g = %.3f, gE(128)/S = %.3f, gE(255) = %.2f, held(242)/S = %.3f, held(255) = %.3f, max held below 255 = %.3f, min step %.5f at %d%@",
                         preset, decode.cliName, scene.rawValue, g, gE128 / s128, gE255,
                         Double(held[242]) / (rows[242]["S"] as! Double), Double(held[255]), Double(maxBelowWhite), Double(minStep), minStepCode,
                         decreasing.isEmpty ? "" : ", DECREASING at \(decreasing)"))
        }
    }
    print(allOrdered ? "ORDER KEPT in every case and scene" : "ORDER BROKEN")
    let document: [String: Any] = ["version": 2, "generatedBy": "HDRSample --hold-table-anchored",
                                   "brightLow": Double(low), "brightHigh": Double(high), "cases": entries]
    let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: URL(fileURLWithPath: path))
}

/// HDRWindow plan, Task 5: temporal behaviour of the midtone scale and the
/// broad-surface hold. The input is decoded as the player decodes it and run
/// twice through calibrated-v7-youtube with the YouTube decode: "off" (both
/// HDRWindow settings off) and "on" (midtone scale on, hold 1). Per frame,
/// the mean and 95th-percentile output luminance; per run, reference-free
/// flicker (mean |second difference of ln mean|) and pumping
/// (mean |difference of ln p95|). The entry is appended to `outputPath`.
private func runHoldTemporal(input: String, outputPath: String, frames: Int) async throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw NSError(domain: "HDRSample", code: 2, userInfo: [NSLocalizedDescriptionKey: "Metal device unavailable"])
    }
    var options = PlayerOptions()
    options.preset = "calibrated-v7-youtube"
    options.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
    let base = try options.baseConfiguration()
    var on = base
    on.sdrMidtoneAnchor = true
    on.broadSurfaceSDR = 1

    func measure(_ configuration: HDRConfiguration) async throws -> (means: [Double], p95s: [Double], scales: [Double]) {
        let asset = AVURLAsset(url: URL(fileURLWithPath: input))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "HDRSample", code: 3, userInfo: [NSLocalizedDescriptionKey: "No video track found"])
        }
        let decision = await HDRDecodePrecisionResolver.resolve(asset: asset, requested: .automatic)
        let reader = try AVAssetReader(asset: asset)
        let settings = HDRVideoOutputConfiguration.pixelBufferAttributes(forResolvedPrecision: decision.resolved)
            .reduce(into: [String: Any]()) { $0[$1.key] = $1.value }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? NSError(domain: "HDRSample", code: 5) }
        let processor = try HDRProcessor(device: device, configuration: configuration)
        var means: [Double] = [], p95s: [Double] = [], scales: [Double] = []
        while means.count < frames, let sample = output.copyNextSampleBuffer() {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample), let command = queue.makeCommandBuffer() else { continue }
            let frame = try processor.process(pixelBuffer: pixelBuffer, timestamp: CMSampleBufferGetPresentationTimeStamp(sample),
                                              commandBuffer: command)
            let texture = frame.texture
            let bytesPerRow = texture.width * 8
            guard let readback = device.makeBuffer(length: bytesPerRow * texture.height, options: .storageModeShared),
                  let blit = command.makeBlitCommandEncoder() else { throw HDRProcessorError.commandBufferCreationFailed }
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                      to: readback, destinationOffset: 0, destinationBytesPerRow: bytesPerRow,
                      destinationBytesPerImage: bytesPerRow * texture.height)
            blit.endEncoding()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                command.addCompletedHandler { _ in continuation.resume() }
                command.commit()
            }
            let pixels = readback.contents().assumingMemoryBound(to: Float16.self)
            var values: [Float] = []
            values.reserveCapacity(texture.width * texture.height / 16)
            for y in stride(from: 0, to: texture.height, by: 4) {
                for x in stride(from: 0, to: texture.width, by: 4) {
                    let i = (y * texture.width + x) * 4
                    values.append(simd_dot(SIMD3(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2])),
                                           HDRColorMath.bt2020Luminance))
                }
            }
            values.sort()
            means.append(Double(values.reduce(0, +)) / Double(values.count))
            p95s.append(Double(values[min(values.count - 1, Int(Double(values.count) * 0.95))]))
            scales.append(Double(processor.lastSDRMidtoneScale))
        }
        reader.cancelReading()
        return (means, p95s, scales)
    }

    func metrics(_ run: (means: [Double], p95s: [Double], scales: [Double])) -> [String: Any] {
        let lnMean = run.means.map { log(max($0, 1e-6)) }, lnP95 = run.p95s.map { log(max($0, 1e-6)) }
        let second = lnMean.count > 2 ? (2..<lnMean.count).map { abs(lnMean[$0] - 2 * lnMean[$0 - 1] + lnMean[$0 - 2]) } : []
        let first = lnP95.count > 1 ? (1..<lnP95.count).map { abs(lnP95[$0] - lnP95[$0 - 1]) } : []
        return ["frames": run.means.count,
                "flicker": second.isEmpty ? 0 : second.reduce(0, +) / Double(second.count),
                "pumping": first.isEmpty ? 0 : first.reduce(0, +) / Double(first.count),
                "meanLuminance": run.means.reduce(0, +) / Double(max(run.means.count, 1)),
                "midtoneScaleMin": run.scales.min() ?? 1, "midtoneScaleMax": run.scales.max() ?? 1]
    }

    let offMetrics = metrics(try await measure(base))
    let onMetrics = metrics(try await measure(on))
    let ratio: [String: Double] = [
        "flicker": (onMetrics["flicker"] as! Double) / max(offMetrics["flicker"] as! Double, 1e-12),
        "pumping": (onMetrics["pumping"] as! Double) / max(offMetrics["pumping"] as! Double, 1e-12)
    ]
    let entry: [String: Any] = ["input": URL(fileURLWithPath: input).lastPathComponent, "preset": "calibrated-v7-youtube",
                                "decode": "youtube-hlg-v2", "off": offMetrics, "on": onMetrics, "ratio": ratio]
    var entries: [[String: Any]] = []
    if let data = try? Data(contentsOf: URL(fileURLWithPath: outputPath)),
       let existing = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] { entries = existing }
    entries.removeAll { ($0["input"] as? String) == (entry["input"] as? String) }
    entries.append(entry)
    try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: outputPath))
    print(String(format: "%@: flicker %.5f -> %.5f (x%.2f), pumping %.5f -> %.5f (x%.2f), midtone scale %.3f...%.3f",
                 entry["input"] as! String, offMetrics["flicker"] as! Double, onMetrics["flicker"] as! Double, ratio["flicker"]!,
                 offMetrics["pumping"] as! Double, onMetrics["pumping"] as! Double, ratio["pumping"]!,
                 onMetrics["midtoneScaleMin"] as! Double, onMetrics["midtoneScaleMax"] as! Double))
}

private func run(arguments: [String]) async throws {
    if let outputPath = argumentValue("--hold-temporal", in: arguments) {
        guard let input = argumentValue("--input", in: arguments) else {
            throw NSError(domain: "HDRSample", code: 1, userInfo: [NSLocalizedDescriptionKey: "--hold-temporal needs --input"])
        }
        let frames = max(Int(argumentValue("--frames", in: arguments) ?? "300") ?? 300, 3)
        try await runHoldTemporal(input: input, outputPath: outputPath, frames: frames)
        return
    }
    if let tablePath = argumentValue("--hold-table", in: arguments) {
        try writeHoldTable(to: tablePath)
        return
    }
    if let tablePath = argumentValue("--hold-table-anchored", in: arguments) {
        let low = Float(argumentValue("--bright-low", in: arguments) ?? "0.25") ?? 0.25
        let high = Float(argumentValue("--bright-high", in: arguments) ?? "0.75") ?? 0.75
        try writeAnchoredHoldTable(to: tablePath, low: low, high: high)
        return
    }
    // The temporal deblock alone on a directory of raw 8-bit frames in-NNN.u8 with ref.json (width, height,
    // frames) from scripts/deblock_temporal_parity.py. Writes out-NNN.f32, avg-NNN.f32 and metal.json to --out.
    if let sequenceDirectory = argumentValue("--temporal-probe", in: arguments) {
        let input = URL(fileURLWithPath: sequenceDirectory)
        let out = URL(fileURLWithPath: argumentValue("--out", in: arguments) ?? sequenceDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let meta = try JSONSerialization.jsonObject(with: Data(contentsOf: input.appendingPathComponent("ref.json"))) as? [String: Any] ?? [:]
        guard let width = meta["width"] as? Int, let height = meta["height"] as? Int, let frames = meta["frames"] as? Int,
              let device = MTLCreateSystemDefaultDevice() else {
            throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "--temporal-probe needs ref.json and a Metal device"])
        }
        if arguments.contains("--whole-frame") {
            // The whole processed frame (temporal deblock + main kernel) in PlayerOptions' base configuration: NV12
            // with neutral chroma, one command buffer per frame, GPU time per panel (off, 64t); first 5 frames skipped.
            var options = PlayerOptions()
            if let preset = argumentValue("--preset", in: arguments) { options.preset = preset }
            let off = try options.baseConfiguration().validated()
            var on = off
            on.sdrDeblockStrength = 1
            on.sdrDeblockMaxLevel = 64
            on.sdrDeblockRangeCodes = 1
            on.sdrDeblockClampCodes = 1
            on.sdrDeblockTemporal = true
            on = try on.validated()
            var panels = [("off", try HDRProcessor(device: device, configuration: off)),
                          ("64t", try HDRProcessor(device: device, configuration: on))]
            // --passes: two more panels whose passes are timed one by one (one encoder per pass).
            var timers: [String: GPUPassTimer] = [:]
            if arguments.contains("--passes") {
                for (name, configuration) in [("off timed", off), ("64t timed", on)] {
                    let processor = try HDRProcessor(device: device, configuration: configuration)
                    guard let timer = GPUPassTimer(device: device) else {
                        throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "no timestamp counters at encoder boundaries"])
                    }
                    processor.passTimer = timer
                    timers[name] = timer
                    panels.append((name, processor))
                }
            }
            var passTimes: [String: [String: [Double]]] = [:]
            guard let queue = device.makeCommandQueue() else {
                throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "no command queue"])
            }
            var created: CVPixelBuffer?
            let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                              kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
            guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                      attributes, &created) == kCVReturnSuccess, let pixelBuffer = created else {
                throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "CVPixelBufferCreate failed"])
            }
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            var times: [String: [Double]] = [:]
            for i in 0..<frames {
                let codes = [UInt8](try Data(contentsOf: input.appendingPathComponent(String(format: "in-%03d.u8", i))))
                CVPixelBufferLockBaseAddress(pixelBuffer, [])
                let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)!.assumingMemoryBound(to: UInt8.self)
                let yRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
                codes.withUnsafeBufferPointer { src in
                    for row in 0..<height { (yBase + row * yRow).update(from: src.baseAddress! + row * width, count: width) }
                }
                let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)!
                memset(uvBase, 128, CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1) * CVPixelBufferGetHeightOfPlane(pixelBuffer, 1))
                CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
                for (name, processor) in panels {
                    guard let command = queue.makeCommandBuffer() else { throw HDRProcessorError.commandBufferCreationFailed }
                    _ = try processor.process(pixelBuffer: pixelBuffer, timestamp: CMTime(value: CMTimeValue(i), timescale: 60),
                                              commandBuffer: command)
                    command.commit()
                    await command.completed()
                    let passes = timers[name]?.takeResults() ?? []
                    guard i >= 5 else { continue }
                    let gpu = (command.gpuEndTime - command.gpuStartTime) * 1000
                    times[name, default: []].append(gpu)
                    let path = processor.lastTemporalDeblock?.frame.path
                    if let path { times[name + " " + path, default: []].append(gpu) }
                    if !passes.isEmpty {
                        let key = name + (path.map { " " + $0 } ?? "")
                        var sums: [String: Double] = [:]
                        for p in passes { sums[p.name, default: 0] += p.milliseconds }
                        sums["(sum of passes)"] = passes.map(\.milliseconds).reduce(0, +)
                        sums["(first start to last end)"] = (passes.last.map { $0.start + $0.milliseconds } ?? 0)
                        for (pass, ms) in sums { passTimes[key, default: [:]][pass, default: []].append(ms) }
                    }
                }
            }
            for (name, values) in times.sorted(by: { $0.key < $1.key }) {
                let v = values.sorted()
                print(String(format: "whole frame %@: n %d GPU p50 %.2f p95 %.2f max %.2f ms", name, v.count, v[v.count / 2],
                             v[min(v.count - 1, v.count * 95 / 100)], v.last!))
            }
            for (key, passes) in passTimes.sorted(by: { $0.key < $1.key }) {
                for (pass, values) in passes.sorted(by: { $0.key < $1.key }) {
                    let v = values.sorted()
                    print(String(format: "pass %@ | %@: n %d p50 %.3f p95 %.3f ms", key, pass, v.count, v[v.count / 2],
                                 v[min(v.count - 1, v.count * 95 / 100)]))
                }
            }
            if !timers.isEmpty { for line in panels[1].1.temporalDeblockThreadgroups { print("threadgroup", line) } }
            print("whole frame: \(frames) frames \(width)x\(height), temporal state \(panels[1].1.temporalDeblockAllocatedBytes / 1_000_000) MB")
            return
        }
        var configuration = HDRConfiguration()
        configuration.sdrDeblockStrength = 1
        // The cap: --level, else ref.json's "level" (scripts/deblock_temporal_parity.py), else 64.
        configuration.sdrDeblockMaxLevel = argumentValue("--level", in: arguments).flatMap { Int($0) } ?? meta["level"] as? Int ?? 64
        configuration.sdrDeblockRangeCodes = 1
        configuration.sdrDeblockClampCodes = 1
        configuration.sdrDeblockTemporal = true
        let probe = try HDRTemporalDeblockProbe(device: device)
        if arguments.contains("--passes") { probe.passTimer = GPUPassTimer(device: device) }
        // --future: the offline bidirectional deblock (tools/deblock-reference/bidir.py). The backward pass runs once
        // over the whole sequence first, so every frame sees all the frames after it, like the reference.
        if arguments.contains("--future") {
            configuration.sdrDeblockTemporalFuture = true
            let all = try (0..<frames).map { [UInt8](try Data(contentsOf: input.appendingPathComponent(String(format: "in-%03d.u8", $0)))) }
            try probe.prepareFuture(frames: all, width: width, height: height, configuration: configuration)
        }
        var decisions: [[String: Any]] = []
        for i in 0..<frames {
            let name = String(format: "%03d", i)
            let codes = [UInt8](try Data(contentsOf: input.appendingPathComponent("in-\(name).u8")))
            let result = try probe.frame(codes: codes, width: width, height: height, configuration: configuration)
            _ = probe.passTimer?.takeResults()
            if !arguments.contains("--timing") {
                try result.luma.withUnsafeBytes { Data($0) }.write(to: out.appendingPathComponent("out-\(name).f32"))
                try result.average.withUnsafeBytes { Data($0) }.write(to: out.appendingPathComponent("avg-\(name).f32"))
            }
            decisions.append(result.decisions)
        }
        // --timing: GPU time per frame by path (the first 5 frames are warm-up), no output files.
        if arguments.contains("--timing") {
            for path in ["clean", "grain"] {
                let rows = decisions.dropFirst(5).filter { ($0["path"] as? String) == path }
                for key in ["gpuMilliseconds", "cpuMilliseconds", "wallMilliseconds", "encodeMilliseconds"] {
                    let values = rows.compactMap { $0[key] as? Double }.sorted()
                    guard !values.isEmpty else { continue }
                    print(String(format: "%@ %@: n %d p50 %.2f p95 %.2f max %.2f", path, key, values.count,
                                 values[values.count / 2], values[min(values.count - 1, values.count * 95 / 100)], values.last!))
                }
            }
        }
        let json = try JSONSerialization.data(withJSONObject: ["decisions": decisions, "allocatedBytes": probe.allocatedBytes, "level": configuration.sdrDeblockMaxLevel], options: [.prettyPrinted, .sortedKeys])
        try json.write(to: out.appendingPathComponent("metal.json"))
        print("temporal probe: \(frames) frames \(width)x\(height), state \(probe.allocatedBytes / 1_000_000) MB")
        return
    }
    // The SDR luma deblock alone on a raw 8-bit plane (for the check against tools/deblock-reference).
    if let probeInput = argumentValue("--deblock-probe", in: arguments) {
        let size = argumentValue("--size", in: arguments)?.split(separator: "x").compactMap { Int($0) } ?? []
        guard size.count == 2, let outputPath = argumentValue("--out", in: arguments),
              let device = MTLCreateSystemDefaultDevice() else {
            throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "--deblock-probe IN.u8 --size WxH --out OUT.f32 [--level 128|64|0] [--deblock-gate gradient|union] [--strength 1] [--range 1] [--clamp 1]"])
        }
        var configuration = HDRConfiguration()
        configuration.sdrDeblockStrength = Float(argumentValue("--strength", in: arguments) ?? "1") ?? 1
        configuration.sdrDeblockMaxLevel = Int(argumentValue("--level", in: arguments) ?? "128") ?? 128
        configuration.sdrDeblockGradientGate = (argumentValue("--deblock-gate", in: arguments) ?? "gradient") != "union"
        configuration.sdrDeblockRangeCodes = Float(argumentValue("--range", in: arguments) ?? "1") ?? 1
        configuration.sdrDeblockClampCodes = Float(argumentValue("--clamp", in: arguments) ?? "1") ?? 1
        let codes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: probeInput)))
        let values = try HDRDeblockProbe(device: device).luma(codes: codes, width: size[0], height: size[1],
                                                              configuration: configuration)
        try values.withUnsafeBytes { Data($0) }.write(to: URL(fileURLWithPath: outputPath))
        return
    }
    guard let inputPath = argumentValue("--input", in: arguments) else {
        throw NSError(domain: "HDRSample", code: 1, userInfo: [NSLocalizedDescriptionKey: "Usage: HDRSample --input /path/to/video [--frames N] [--mode EDR|PQ] [--preset calibrated-v4] [--precision automatic|8bit|10bit] [--sdr-transfer bt709-oetf|bt709-toe|bt1886] [--gain-guidance off|noise-gated] | --input /path/to/video --area-sheet out.png [--at seconds] [--preset NAME] [--sdr-transfer NAME] [--compare-sdr-transfer NAME] [--compare-preset NAME] [--off-chroma K] [--on-chroma K] [--off-dequantize K] [--on-dequantize K] [--off-grid N] [--on-grid N] [--crop x,y,w,h] [--sheet-colour srgb|p3] | --input /path/to/video --source-study out.json --crop x,y,w,h [--from seconds] [--seconds N] [--lead-in seconds] [--preset NAME] [--on-dequantize K] [--on-grid N] [--on-chroma K] [--on-deblock 64,128,0,64t,128t,64b,128b] [--future-chunk N] [--future-lookahead N] [--deblock-gate gradient|union] [--dump-dir DIR --dump-frames N] [--clip OUT.mov]"])
    }
    // Flat-area and texture yardsticks of the deblocking design on a crop at
    // source resolution (ffmpeg decode, no scaling, no re-encode), as JSON.
    if let reportPath = argumentValue("--source-study", in: arguments) {
        var options = PlayerOptions()
        if let preset = argumentValue("--preset", in: arguments) { options.preset = preset }
        let cropValues = argumentValue("--crop", in: arguments)?.split(separator: ",").compactMap { Int($0) }
        guard let cropValues, cropValues.count == 4 else {
            throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "--source-study needs --crop x,y,w,h"])
        }
        let overrides = SourceStudy.Overrides(
            dequantize: argumentValue("--on-dequantize", in: arguments).flatMap(Float.init),
            grid: argumentValue("--on-grid", in: arguments).flatMap { Int($0) },
            chroma: argumentValue("--on-chroma", in: arguments).flatMap(Float.init)
        )
        let gradientGate = (argumentValue("--deblock-gate", in: arguments) ?? "gradient") != "union"
        let deblockSpecs = argumentValue("--on-deblock", in: arguments)?.split(separator: ",").map(String.init) ?? []
        let deblock = try deblockSpecs.map { spec -> SourceStudy.DeblockVariant in
            guard let variant = SourceStudy.DeblockVariant(spec, gradientGate: gradientGate) else {
                throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "--on-deblock takes 128, 64, 0, 64t or 128t (temporal), 64b or 128b (temporal with future frames, offline), comma-separated"])
            }
            return variant
        }
        let report = try await SourceStudy.run(
            input: URL(fileURLWithPath: inputPath), output: URL(fileURLWithPath: reportPath),
            crop: (cropValues[0], cropValues[1], cropValues[2], cropValues[3]),
            from: Double(argumentValue("--from", in: arguments) ?? "0") ?? 0,
            seconds: Double(argumentValue("--seconds", in: arguments) ?? "20") ?? 20,
            leadIn: Double(argumentValue("--lead-in", in: arguments) ?? "0.5") ?? 0.5,
            options: options, on: overrides, deblock: deblock,
            futureChunk: argumentValue("--future-chunk", in: arguments).flatMap { Int($0) } ?? 16,
            futureLookahead: argumentValue("--future-lookahead", in: arguments).flatMap { Int($0) } ?? 16,
            dumpDirectory: argumentValue("--dump-dir", in: arguments).map { URL(fileURLWithPath: $0) },
            dumpFrames: Int(argumentValue("--dump-frames", in: arguments) ?? "0") ?? 0,
            clip: argumentValue("--clip", in: arguments).map { URL(fileURLWithPath: $0) }
        )
        for name in report.summary.keys.sorted() {
            let s = report.summary[name]!
            func f(_ v: Double?) -> String { v.map { String(format: "%.4f", $0) } ?? "-" }
            print("\(name): frames \(s.frames) flat \(f(s.flatShare)) residual \(f(s.flatResidual)) grain \(f(s.flatGrain)) " +
                  "grid32 on \(f(s.grid["32"]?.onShare)) off \(f(s.grid["32"]?.offShare)) ratio \(f(s.grid["32"]?.ratio)) " +
                  "grid16 ratio \(f(s.grid["16"]?.ratio)) temporal \(f(s.temporal)) texture \(f(s.textureResidual)) " +
                  "texGrain \(f(s.textureGrain)) laplacian \(f(s.textureLaplacian)) maxAdded \(f(s.maxAddedStep))")
        }
        func percentile(_ values: [Double], _ p: Double) -> String {
            let sorted = values.sorted()
            return sorted.isEmpty ? "-" : String(format: "%.2f", sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))])
        }
        for (name, frames) in (report.temporal ?? [:]).sorted(by: { $0.key < $1.key }) {
            let grain = frames.filter { $0.path == "grain" }.count
            print("\(name) temporal: frames \(frames.count) grain \(grain) clean \(frames.count - grain) cuts \(frames.filter(\.cut).count) " +
                  "restarts \(frames.filter(\.restart).count) encode p50 \(percentile(frames.map(\.encodeMilliseconds), 0.5)) ms (CPU, no GPU wait)")
        }
        for (name, times) in (report.commandGPUMilliseconds ?? [:]).sorted(by: { $0.key < $1.key }) {
            print("\(name) command buffer GPU: p50 \(percentile(times, 0.5)) ms p95 \(percentile(times, 0.95)) ms (\(times.count) frames)")
        }
        return
    }
    // Area-aware highlights comparison sheet: the frame at --at seconds as
    // the player renders it, off | on | reduction, written to a PNG.
    if let sheetPath = argumentValue("--area-sheet", in: arguments) {
        var options = PlayerOptions()
        if let preset = argumentValue("--preset", in: arguments) { options.preset = preset }
        if let value = argumentValue("--sdr-transfer", in: arguments) {
            guard let policy = HDRSDRTransferInterpretation(cliName: value) else {
                throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "Unsupported SDR transfer interpretation: \(value)"])
            }
            options.sdrTransferInterpretation = policy
        }
        var compareTransfer: HDRSDRTransferInterpretation?
        if let value = argumentValue("--compare-sdr-transfer", in: arguments) {
            guard let policy = HDRSDRTransferInterpretation(cliName: value) else {
                throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "Unsupported SDR transfer interpretation: \(value)"])
            }
            compareTransfer = policy
        }
        // Overrides of the player's chroma expansion for the two panels.
        let offChroma = argumentValue("--off-chroma", in: arguments).flatMap(Float.init)
        let onChroma = argumentValue("--on-chroma", in: arguments).flatMap(Float.init)
        // Overrides of sdrDequantizeStrength / sceneStatisticsGridWidth for the two panels.
        let offDequantize = argumentValue("--off-dequantize", in: arguments).flatMap(Float.init)
        let onDequantize = argumentValue("--on-dequantize", in: arguments).flatMap(Float.init)
        let offGrid = argumentValue("--off-grid", in: arguments).flatMap { Int($0) }
        let onGrid = argumentValue("--on-grid", in: arguments).flatMap { Int($0) }
        // --crop x,y,w,h in source pixels: the panels show that region at full resolution.
        let cropValues = argumentValue("--crop", in: arguments)?.split(separator: ",").compactMap { Int($0) }
        let crop = cropValues.flatMap { $0.count == 4 ? (x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }
        let comparePreset = argumentValue("--compare-preset", in: arguments)
        if let comparePreset, HDRPresetResolver.configuration(for: comparePreset) == nil {
            throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "Unsupported preset: \(comparePreset)"])
        }
        // 8-bit sRGB (default) or 16-bit Display P3 (colour beyond BT.709 kept).
        let colourName = argumentValue("--sheet-colour", in: arguments) ?? AreaSheet.Colour.srgb.rawValue
        guard let colour = AreaSheet.Colour(rawValue: colourName) else {
            throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "Unsupported sheet colour: \(colourName) (srgb or p3)"])
        }
        let seconds = Double(argumentValue("--at", in: arguments) ?? "0") ?? 0
        let summary = try await AreaSheet.write(
            input: URL(fileURLWithPath: inputPath), output: URL(fileURLWithPath: sheetPath), seconds: seconds, options: options,
            compareTransfer: compareTransfer, comparePreset: comparePreset, chromaExpansion: (offChroma, onChroma),
            dequantize: (offDequantize, onDequantize), statisticsGrid: (offGrid, onGrid),
            crop: crop, colour: colour
        )
        print(String(
            format: "area sheet %@: frame %.2fs %dx%d, changed %.1f%% of pixels, display mean %.3f -> %.3f, max %.2f -> %.2f, above 1.5x white %.1f%% -> %.1f%%",
            sheetPath, summary.frameSeconds, summary.width, summary.height, summary.changedShare * 100,
            summary.offMean, summary.onMean, summary.offMax, summary.onMax,
            summary.offBrightShare * 100, summary.onBrightShare * 100
        ))
        return
    }
    let requestedFrames = max(Int(argumentValue("--frames", in: arguments) ?? "1") ?? 1, 1)
    let outputMode = HDROutputMode(rawValue: (argumentValue("--mode", in: arguments) ?? "EDR").uppercased()) ?? .edr
    let presetName = argumentValue("--preset", in: arguments) ?? HDRPresetResolver.productionDefault
    let precision: HDRDecodePrecision
    switch (argumentValue("--precision", in: arguments) ?? "automatic").lowercased() {
    case "automatic": precision = .automatic
    case "8bit", "8-bit": precision = .eightBit
    case "10bit", "10-bit", "p010": precision = .tenBitPreferred
    default:
        throw NSError(domain: "HDRSample", code: 8, userInfo: [NSLocalizedDescriptionKey: "Unsupported decode precision"])
    }
    guard var configuration = HDRPresetResolver.configuration(for: presetName) else {
        throw NSError(domain: "HDRSample", code: 7, userInfo: [NSLocalizedDescriptionKey: "Unsupported preset: \(presetName)"])
    }
    if let value = argumentValue("--sdr-transfer", in: arguments) {
        guard let policy = HDRSDRTransferInterpretation(cliName: value) else {
            throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "Unsupported SDR transfer interpretation: \(value)"])
        }
        configuration.sdrTransferInterpretation = policy
    }
    if let value = argumentValue("--gain-guidance", in: arguments) {
        guard let guidance = HDRGainGuidance(cliName: value) else {
            throw NSError(domain: "HDRSample", code: 10, userInfo: [NSLocalizedDescriptionKey: "Unsupported gain guidance: \(value) (off|noise-gated)"])
        }
        configuration.gainGuidance = guidance
    }
    guard let device = MTLCreateSystemDefaultDevice() else {
        throw NSError(domain: "HDRSample", code: 2, userInfo: [NSLocalizedDescriptionKey: "Metal device unavailable"])
    }

    let asset = AVURLAsset(url: URL(fileURLWithPath: inputPath))
    guard let track = try await UndecodableVideoAdvice.videoTrack(of: asset, url: asset.url) else {
        throw NSError(domain: "HDRSample", code: 3, userInfo: [NSLocalizedDescriptionKey: "No video track found"])
    }
    if let advice = try await UndecodableVideoAdvice.check(track: track, url: asset.url) {
        throw NSError(domain: "HDRSample", code: 7, userInfo: [NSLocalizedDescriptionKey: advice])
    }
    let precisionDecision = await HDRDecodePrecisionResolver.resolve(
        asset: asset,
        requested: precision
    )
    let reader = try AVAssetReader(asset: asset)
    let outputSettings = HDRVideoOutputConfiguration.pixelBufferAttributes(
        forResolvedPrecision: precisionDecision.resolved
    )
        .reduce(into: [String: Any]()) { result, item in
            result[item.key] = item.value
        }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else {
        throw NSError(domain: "HDRSample", code: 4, userInfo: [NSLocalizedDescriptionKey: "Cannot add AVAssetReader output"])
    }
    reader.add(output)
    guard reader.startReading() else {
        throw reader.error ?? NSError(domain: "HDRSample", code: 5, userInfo: [NSLocalizedDescriptionKey: "AVAssetReader failed to start"])
    }

    configuration.outputMode = outputMode
    let processor = try HDRProcessor(device: device, configuration: configuration)
    guard let queue = device.makeCommandQueue() else {
        throw HDRProcessorError.commandQueueCreationFailed
    }

    print("decode precision decision: \(precisionDecision.diagnosticDescription)")
    print("sdr transfer interpretation: \(configuration.sdrTransferInterpretation.rawValue)")
    print("gain guidance: \(configuration.gainGuidance.isEnabled ? "radius \(configuration.gainGuidance.radius), tolerance \(configuration.gainGuidance.tolerance)" : "off")")
    var processed = 0
    while processed < requestedFrames, let sampleBuffer = output.copyNextSampleBuffer() {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let commandBuffer = queue.makeCommandBuffer() else {
            throw HDRProcessorError.commandBufferCreationFailed
        }
        if processed == 0,
           let actual = HDRInputPixelFormat(coreVideoFormat: CVPixelBufferGetPixelFormatType(pixelBuffer)),
           actual.bitDepth != precisionDecision.resolved.bitDepth {
            print(
                "AUTOMATIC_DECODE_PRECISION_MISMATCH expected=\(precisionDecision.resolved.rawValue) " +
                "actual=\(actual.diagnosticName)"
            )
        }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        _ = try processor.process(pixelBuffer: pixelBuffer, timestamp: timestamp, commandBuffer: commandBuffer)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            commandBuffer.addCompletedHandler { _ in
                continuation.resume()
            }
            commandBuffer.commit()
        }
        guard commandBuffer.status == .completed else {
            throw commandBuffer.error ?? NSError(domain: "HDRSample", code: 6, userInfo: [NSLocalizedDescriptionKey: "Metal processing failed"])
        }
        processed += 1
        print("processed frame \(processed) at \(timestamp.seconds)s -> \(outputMode.rawValue) RGBA16Float")
    }
    print("HDRSample complete: \(processed) frame(s); no output encoding was performed")
}

@main
private struct HDRSampleMain {
    static func main() async {
        do {
            try await run(arguments: CommandLine.arguments)
        } catch {
            fputs("HDRSample failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
