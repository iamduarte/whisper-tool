#if os(macOS)
import AVFoundation
import WhisperCore

/// Records the default input device with AVAudioEngine.
///
/// A fresh engine is created for every recording and torn down right after,
/// so the microphone (and its orange indicator) is only active while the
/// hotkey is held, and the app uses no audio resources at idle. A fresh
/// engine also picks up device changes (AirPods etc.) automatically.
final class MicrophoneRecorder: AudioRecording, @unchecked Sendable {
    enum RecorderError: LocalizedError {
        case permissionDenied
        case noInputDevice

        var errorDescription: String? {
            switch self {
            case .permissionDenied: return "Microphone access is off. Allow it in System Settings → Privacy & Security → Microphone."
            case .noInputDevice: return "No microphone found."
            }
        }
    }

    /// Input level (RMS, roughly 0...0.5) about 20 times a second while
    /// recording. Delivered on the main queue.
    var onLevel: ((Float) -> Void)?

    private var engine: AVAudioEngine?
    private let lock = NSLock()
    private var samples: [Float] = []
    private var sampleRate: Double = 48_000

    func start() throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw RecorderError.permissionDenied
        }
        _ = stop()

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw RecorderError.noInputDevice
        }

        lock.lock()
        samples.removeAll(keepingCapacity: true)
        samples.reserveCapacity(Int(format.sampleRate * 30))
        sampleRate = format.sampleRate
        lock.unlock()

        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
    }

    func stop() -> CapturedAudio {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
        lock.lock()
        defer { lock.unlock() }
        let audio = CapturedAudio(samples: samples, sampleRate: sampleRate)
        samples = []
        return audio
    }

    /// Runs on the audio render thread: copy, downmix, and get out.
    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        // Average at most the first two channels. Multi-channel interfaces
        // often carry the mic on channel 1 only, and averaging eight
        // channels would bury it.
        let used = min(2, Int(buffer.format.channelCount))
        var mono = Array(UnsafeBufferPointer(start: channels[0], count: frames))
        if used == 2 {
            let right = channels[1]
            for i in 0..<frames { mono[i] = (mono[i] + right[i]) * 0.5 }
        }

        lock.lock()
        samples.append(contentsOf: mono)
        lock.unlock()

        if let onLevel {
            let level = AudioProcessing.rms(mono[...])
            DispatchQueue.main.async { onLevel(level) }
        }
    }
}
#endif
