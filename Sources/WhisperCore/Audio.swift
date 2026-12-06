import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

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

    /// Resamples mono audio to `targetRate` with a band-limited
    /// (Kaiser-windowed sinc) filter.
    ///
    /// Speech models only look at frequencies up to half the target rate
    /// (8 kHz at 16 kHz), and consonants like "s", "f" and "t" live in the
    /// top of that band. So the filter keeps everything up to ~7 kHz flat and
    /// removes everything above 8 kHz by ~80 dB before decimating, so nothing
    /// folds back down as noise. Whole-number ratios (48 → 16 kHz) run as a
    /// plain decimating FIR (vDSP on macOS); others interpolate the filter.
    public static func resample(_ samples: [Float], from sourceRate: Double, to targetRate: Double = whisperSampleRate) -> [Float] {
        guard !samples.isEmpty, sourceRate > 0, targetRate > 0 else { return [] }
        if abs(sourceRate - targetRate) < 0.5 { return samples }

        let ratio = sourceRate / targetRate
        let outCount = Int((Double(samples.count) / ratio).rounded(.down))
        guard outCount > 0 else { return [] }

        let kernel = LowPassKernel(sourceRate: sourceRate, targetRate: targetRate)
        let factor = ratio.rounded()
        if ratio > 1, abs(ratio - factor) < 1e-9 {
            return decimate(samples, by: Int(factor), taps: kernel.taps(), outCount: outCount)
        }
        return interpolate(samples, ratio: ratio, kernel: kernel, outCount: outCount)
    }

    /// `out[j] = sum(taps[i] * x[j * factor + i - half])`, zero outside `x`.
    static func decimate(_ samples: [Float], by factor: Int, taps: [Float], outCount: Int) -> [Float] {
        let half = taps.count / 2
        var padded = [Float](repeating: 0, count: samples.count + 2 * half)
        padded.replaceSubrange(half..<(half + samples.count), with: samples)
        var output = [Float](repeating: 0, count: outCount)
        #if canImport(Accelerate)
        vDSP_desamp(padded, vDSP_Stride(factor), taps, &output, vDSP_Length(outCount), vDSP_Length(taps.count))
        #else
        padded.withUnsafeBufferPointer { x in
            taps.withUnsafeBufferPointer { h in
                output.withUnsafeMutableBufferPointer { y in
                    for j in 0..<outCount {
                        let base = j * factor
                        var acc: Float = 0
                        for i in 0..<h.count { acc += h[i] * x[base + i] }
                        y[j] = acc
                    }
                }
            }
        }
        #endif
        return output
    }

    /// General ratio: each output sample is a weighted sum of the input
    /// samples within the filter's reach, with weights read from an
    /// oversampled table of the kernel.
    static func interpolate(_ samples: [Float], ratio: Double, kernel: LowPassKernel, outCount: Int) -> [Float] {
        let oversampling = 512
        let table = kernel.table(oversampling: oversampling)
        let half = kernel.halfWidth
        let last = samples.count - 1
        var output = [Float](repeating: 0, count: outCount)
        samples.withUnsafeBufferPointer { x in
            table.withUnsafeBufferPointer { w in
                for j in 0..<outCount {
                    let t = Double(j) * ratio
                    let base = Int(t)
                    let lo = max(0, base - half + 1)
                    let hi = min(last, base + half)
                    guard lo <= hi else { continue }
                    var acc: Float = 0
                    var weightSum: Float = 0
                    for k in lo...hi {
                        let position = abs(t - Double(k)) * Double(oversampling)
                        let i = Int(position)
                        let frac = Float(position - Double(i))
                        let weight = w[i] + (w[i + 1] - w[i]) * frac
                        acc += x[k] * weight
                        weightSum += weight
                    }
                    // Normalizing keeps the gain exactly 1 at every phase and
                    // at the edges, where the filter is cut short.
                    output[j] = weightSum > 1e-6 ? acc / weightSum : 0
                }
            }
        }
        return output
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

/// Kaiser-windowed sinc low-pass, in units of input samples.
struct LowPassKernel {
    /// Stopband attenuation the window is sized for.
    static let attenuation = 80.0

    /// Cutoff (-6 dB point), in cycles per input sample.
    let cutoff: Double
    /// The kernel reaches this many input samples either side of center.
    let halfWidth: Int
    let beta: Double

    init(sourceRate: Double, targetRate: Double) {
        let nyquist = min(sourceRate, targetRate) / 2
        // At 16 kHz out: flat to ~7 kHz, cutoff 7.5 kHz, full rejection by 8 kHz.
        let cutoffHz = nyquist * 0.9375
        let transitionHz = nyquist * 0.125
        cutoff = cutoffHz / sourceRate
        let transition = transitionHz / sourceRate
        let length = (Self.attenuation - 8) / (2.285 * 2 * Double.pi * transition)
        halfWidth = max(1, Int((length / 2).rounded(.up)))
        beta = 0.1102 * (Self.attenuation - 8.7)
    }

    /// Kernel value `distance` input samples from center.
    func value(at distance: Double) -> Double {
        let d = abs(distance)
        guard d <= Double(halfWidth) else { return 0 }
        let x = 2 * cutoff * d
        let sinc = x == 0 ? 1 : sin(Double.pi * x) / (Double.pi * x)
        let r = d / Double(halfWidth)
        let window = Self.besselI0(beta * (1 - r * r).squareRoot()) / Self.besselI0(beta)
        return 2 * cutoff * sinc * window
    }

    /// Taps at whole-sample offsets -halfWidth...halfWidth, normalized to
    /// unity gain at DC.
    func taps() -> [Float] {
        let raw = (-halfWidth...halfWidth).map { value(at: Double($0)) }
        let sum = raw.reduce(0, +)
        return raw.map { Float($0 / sum) }
    }

    /// `value(at: i / oversampling)` for i in 0...halfWidth * oversampling + 1.
    func table(oversampling: Int) -> [Float] {
        (0...(halfWidth * oversampling + 1)).map { Float(value(at: Double($0) / Double(oversampling))) }
    }

    /// Modified Bessel function of the first kind, order 0 (power series).
    static func besselI0(_ x: Double) -> Double {
        var sum = 1.0
        var term = 1.0
        let quarterSquare = x * x / 4
        var k = 1.0
        while term > sum * 1e-12 {
            term *= quarterSquare / (k * k)
            sum += term
            k += 1
        }
        return sum
    }
}
