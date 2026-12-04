import Foundation

/// Mono audio as captured from the microphone, at the device's sample rate.
public struct CapturedAudio: Equatable, Sendable {
    public var samples: [Float]
    public var sampleRate: Double

    public init(samples: [Float], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var duration: TimeInterval {
        sampleRate > 0 ? Double(samples.count) / sampleRate : 0
    }
}

public enum AudioProcessing {
    /// The only input format whisper.cpp accepts: 16 kHz mono Float32.
    public static let whisperSampleRate: Double = 16_000

    /// Averages interleaved multi-channel samples down to mono.
    public static func downmix(interleaved: [Float], channels: Int) -> [Float] {
        guard channels > 1 else { return interleaved }
        let frames = interleaved.count / channels
        var mono = [Float](repeating: 0, count: frames)
        let scale = 1 / Float(channels)
        for frame in 0..<frames {
            var sum: Float = 0
            let base = frame * channels
            for ch in 0..<channels { sum += interleaved[base + ch] }
            mono[frame] = sum * scale
        }
        return mono
    }

    /// Resamples mono audio to `targetRate`.
    ///
    /// Downsampling first low-passes with two passes of a moving average as
    /// wide as the rate ratio (a triangular filter), so content above the
    /// new Nyquist frequency doesn't alias, then interpolates linearly.
    /// That's plenty for speech recognition and keeps this dependency-free
    /// and testable everywhere.
    public static func resample(_ samples: [Float], from sourceRate: Double, to targetRate: Double = whisperSampleRate) -> [Float] {
        guard !samples.isEmpty, sourceRate > 0, targetRate > 0 else { return [] }
        if abs(sourceRate - targetRate) < 0.5 { return samples }

        let ratio = sourceRate / targetRate
        let width = Int(ratio.rounded(.up))
        let input = ratio > 1 ? boxFilter(boxFilter(samples, width: width), width: width) : samples

        let outCount = Int((Double(samples.count) / ratio).rounded(.down))
        guard outCount > 0 else { return [] }
        var output = [Float](repeating: 0, count: outCount)
        let last = input.count - 1
        for i in 0..<outCount {
            let pos = Double(i) * ratio
            let idx = Int(pos)
            let frac = Float(pos - Double(idx))
            let a = input[min(idx, last)]
            let b = input[min(idx + 1, last)]
            output[i] = a + (b - a) * frac
        }
        return output
    }

    /// Centered moving average. Edges average over the samples that exist.
    static func boxFilter(_ samples: [Float], width: Int) -> [Float] {
        guard width > 1, samples.count > 1 else { return samples }
        let half = width / 2
        var prefix = [Double](repeating: 0, count: samples.count + 1)
        for (i, s) in samples.enumerated() { prefix[i + 1] = prefix[i] + Double(s) }
        var out = [Float](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let lo = max(0, i - half)
            let hi = min(samples.count, i - half + width)
            out[i] = Float((prefix[hi] - prefix[lo]) / Double(hi - lo))
        }
        return out
    }

    /// Converts captured audio to what whisper.cpp needs.
    public static func prepareForWhisper(_ audio: CapturedAudio) -> [Float] {
        resample(audio.samples, from: audio.sampleRate, to: whisperSampleRate)
    }

    /// Peak absolute amplitude, 0...1 for normal audio.
    public static func peak(_ samples: [Float]) -> Float {
        samples.reduce(0) { max($0, abs($1)) }
    }

    /// Root-mean-square level, for the recording HUD's meter.
    public static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sumSquares / Float(samples.count)).squareRoot()
    }

    /// Peak below which a recording is treated as silence and never sent
    /// to Whisper, which tends to hallucinate ("Thank you.") on silence.
    /// About -46 dBFS. Normal speech peaks far above this.
    public static let silencePeakThreshold: Float = 0.005

    public static func isSilent(_ samples: [Float]) -> Bool {
        peak(samples) < silencePeakThreshold
    }
}
