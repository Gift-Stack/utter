import AVFoundation

/// Whisper mode: lifts soft speech toward a normal speaking level before it reaches the
/// speech model, and leaves already-loud speech alone.
public struct QuietSpeechBoost: Sendable {
    /// About -20 dBFS, where the speech model is most comfortable.
    public var targetRMS: Float = 0.1
    /// At most +20 dB, so room noise between words stays well below speech.
    public var maxGain: Float = 10
    public private(set) var gain: Float = 1
    /// The room's level between words, learned as the user talks. Blocks that don't stand
    /// clearly above it are pauses: the gain holds instead of chasing the noise.
    public private(set) var noiseFloor: Float = 0.002

    public init() {}

    public mutating func process(_ samples: UnsafeMutableBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        var sum: Float = 0
        for x in samples { sum += x * x }
        let rms = (sum / Float(samples.count)).squareRoot()
        let start = gain
        noiseFloor += (rms - noiseFloor) * (rms < noiseFloor ? 0.5 : 0.005)
        if rms > max(noiseFloor * 2.5, 0.0002) {
            let wanted = min(maxGain, max(1, targetRMS / rms))
            // Fall fast so a sudden loud word is not blown out; rise slowly so pauses don't pump.
            gain += (wanted - gain) * (wanted < gain ? 0.6 : 0.25)
        }
        let step = (gain - start) / Float(samples.count)
        for i in samples.indices {
            samples[i] = Self.limit(samples[i] * (start + step * Float(i)))
        }
    }

    public mutating func process(_ samples: inout [Float]) {
        samples.withUnsafeMutableBufferPointer { process($0) }
    }

    /// Boosts every channel of a float buffer in place, with one gain for all channels.
    public mutating func process(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let n = Int(buffer.frameLength)
        let before = gain
        process(UnsafeMutableBufferPointer(start: data[0], count: n))
        guard buffer.format.channelCount > 1 else { return }
        let after = gain
        let step = (after - before) / Float(n)
        for channel in 1..<Int(buffer.format.channelCount) {
            for i in 0..<n { data[channel][i] = Self.limit(data[channel][i] * (before + step * Float(i))) }
        }
    }

    /// Soft knee above 0.8 so boosted peaks round off instead of clipping.
    static func limit(_ x: Float) -> Float {
        let a = abs(x)
        guard a > 0.8 else { return x }
        let shaped = 0.8 + 0.2 * tanh((a - 0.8) / 0.2)
        return x < 0 ? -shaped : shaped
    }
}
