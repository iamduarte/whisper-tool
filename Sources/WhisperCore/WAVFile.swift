import Foundation

/// Minimal WAV reader for 16-bit integer PCM and 32-bit float files.
/// Used by the benchmark CLI and tests. The app itself records from the mic.
public enum WAVFile {
    public enum ReadError: Error, Equatable, CustomStringConvertible {
        case notRIFFWAVE
        case missingChunk(String)
        case unsupportedFormat(formatTag: UInt16, bitsPerSample: UInt16)
        case malformed

        public var description: String {
            switch self {
            case .notRIFFWAVE: return "Not a RIFF/WAVE file"
            case .missingChunk(let id): return "WAV file has no '\(id)' chunk"
            case .unsupportedFormat(let tag, let bits):
                return "Unsupported WAV encoding (format \(tag), \(bits)-bit). Use 16-bit PCM or 32-bit float."
            case .malformed: return "Malformed WAV file"
            }
        }
    }

    /// Reads a WAV file and returns it downmixed to mono at its own sample rate.
    public static func read(contentsOf url: URL) throws -> CapturedAudio {
        try parse(Data(contentsOf: url))
    }

    public static func parse(_ data: Data) throws -> CapturedAudio {
        let bytes = [UInt8](data)
        guard bytes.count >= 12,
              String(decoding: bytes[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: bytes[8..<12], as: UTF8.self) == "WAVE"
        else { throw ReadError.notRIFFWAVE }

        var formatTag: UInt16?
        var channels = 0
        var sampleRate = 0.0
        var bitsPerSample: UInt16 = 0
        var dataRange: Range<Int>?

        var offset = 12
        while offset + 8 <= bytes.count {
            let id = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
            let size = Int(readUInt32(bytes, offset + 4))
            let body = offset + 8
            let end = min(body + size, bytes.count)

            switch id {
            case "fmt ":
                guard size >= 16, body + 16 <= bytes.count else { throw ReadError.malformed }
                var tag = readUInt16(bytes, body)
                channels = Int(readUInt16(bytes, body + 2))
                sampleRate = Double(readUInt32(bytes, body + 4))
                bitsPerSample = readUInt16(bytes, body + 14)
                // WAVE_FORMAT_EXTENSIBLE: the real format is in the sub-format GUID.
                if tag == 0xFFFE, size >= 26, body + 26 <= bytes.count {
                    tag = readUInt16(bytes, body + 24)
                }
                formatTag = tag
            case "data":
                dataRange = body..<end
            default:
                break
            }
            // Chunks are word-aligned.
            offset = body + size + (size & 1)
        }

        guard let tag = formatTag else { throw ReadError.missingChunk("fmt ") }
        guard let range = dataRange else { throw ReadError.missingChunk("data") }
        guard channels > 0, sampleRate > 0 else { throw ReadError.malformed }

        var interleaved: [Float]
        switch (tag, bitsPerSample) {
        case (1, 16):
            let count = range.count / 2
            interleaved = [Float](repeating: 0, count: count)
            for i in 0..<count {
                let raw = Int16(bitPattern: readUInt16(bytes, range.lowerBound + i * 2))
                interleaved[i] = Float(raw) / 32768
            }
        case (3, 32):
            let count = range.count / 4
            interleaved = [Float](repeating: 0, count: count)
            for i in 0..<count {
                interleaved[i] = Float(bitPattern: readUInt32(bytes, range.lowerBound + i * 4))
            }
        default:
            throw ReadError.unsupportedFormat(formatTag: tag, bitsPerSample: bitsPerSample)
        }

        return CapturedAudio(
            samples: AudioProcessing.downmix(interleaved: interleaved, channels: channels),
            sampleRate: sampleRate
        )
    }

    /// Encodes mono samples as a 16-bit PCM WAV. Used by tests and for
    /// saving a recording when debugging.
    public static func encodePCM16(_ samples: [Float], sampleRate: Int) -> Data {
        var data = Data()
        func append32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func append16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let payload = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append32(UInt32(36 + payload))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append32(16)
        append16(1); append16(1); append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 2)); append16(2); append16(16)
        data.append(contentsOf: Array("data".utf8)); append32(UInt32(payload))
        for s in samples {
            let clamped = max(-1, min(1, s))
            append16(UInt16(bitPattern: Int16((clamped * 32767).rounded())))
        }
        return data
    }

    private static func readUInt16(_ b: [UInt8], _ i: Int) -> UInt16 {
        UInt16(b[i]) | UInt16(b[i + 1]) << 8
    }

    private static func readUInt32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}
