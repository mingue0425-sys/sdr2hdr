import Metal

/// Probe only: GPU time per pass. Each timed pass gets its own compute encoder with a timestamp at its start and
/// end (Apple GPUs sample at encoder boundaries, not between dispatches). Splitting the work into more encoders adds
/// some time of its own, so compare the sum with an untimed run.
public final class GPUPassTimer {
    private let device: MTLDevice
    private let buffer: MTLCounterSampleBuffer
    private let capacity: Int
    private var names: [String] = []
    private var calibration: (cpu: MTLTimestamp, gpu: MTLTimestamp)

    /// nil when the device cannot sample timestamps at encoder boundaries.
    public init?(device: MTLDevice, passes: Int = 96) {
        guard device.supportsCounterSampling(.atStageBoundary),
              let set = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) else { return nil }
        let descriptor = MTLCounterSampleBufferDescriptor()
        descriptor.counterSet = set
        descriptor.storageMode = .shared
        descriptor.sampleCount = 2 * passes
        guard let buffer = try? device.makeCounterSampleBuffer(descriptor: descriptor) else { return nil }
        self.device = device
        self.buffer = buffer
        self.capacity = passes
        let sample = device.sampleTimestamps()
        calibration = (sample.cpu, sample.gpu)
    }

    /// A compute pass descriptor that timestamps the encoder made from it, under name.
    func descriptor(_ name: String) -> MTLComputePassDescriptor {
        let pass = MTLComputePassDescriptor()
        if names.count < capacity {
            let attachment = pass.sampleBufferAttachments[0]!
            attachment.sampleBuffer = buffer
            attachment.startOfEncoderSampleIndex = 2 * names.count
            attachment.endOfEncoderSampleIndex = 2 * names.count + 1
            names.append(name)
        }
        return pass
    }

    /// The passes since the last call, in encoding order, in milliseconds; call after the command buffer completed.
    /// Clears the list for the next frame.
    public func takeResults() -> [(name: String, start: Double, milliseconds: Double)] {
        defer { names = [] }
        guard !names.isEmpty, let data = try? buffer.resolveCounterRange(0..<(2 * names.count)) else { return [] }
        // GPU ticks to CPU time from two (CPU, GPU) samples far apart. On the M2 both are nanoseconds (scale 1): the
        // passes of a timed frame add up to the command buffer's gpuEndTime - gpuStartTime.
        let (cpu, gpu) = device.sampleTimestamps()
        let scale = gpu > calibration.gpu && cpu > calibration.cpu ? Double(cpu - calibration.cpu) / Double(gpu - calibration.gpu) : 1
        let stamps = data.withUnsafeBytes { Array($0.bindMemory(to: MTLCounterResultTimestamp.self)).map(\.timestamp) }
        let origin = stamps[0]
        return names.indices.map { i in
            let a = stamps[2 * i], b = stamps[2 * i + 1]
            let valid = a != MTLCounterErrorValue && b != MTLCounterErrorValue && b >= a
            return (names[i], Double(a &- origin) * scale / 1e6, valid ? Double(b - a) * scale / 1e6 : .nan)
        }
    }
}
