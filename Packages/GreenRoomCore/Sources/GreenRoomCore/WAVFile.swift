import Foundation

/// A mono, 16-bit PCM WAV file: the plainest audio file there is, so every player, editor,
/// and chatbot opens it. Mic test clips are saved this way.
public struct WAVFile: Sendable, Equatable {
    public var sampleRate: Int
    /// Floats where 1 is full scale.
    public var samples: [Float]

    public init(sampleRate: Int, samples: [Float]) {
        self.sampleRate = sampleRate
        self.samples = samples
    }

    /// The 44 bytes before the samples: a RIFF chunk holding a 16-byte format chunk and the data chunk.
    static let headerBytes = 44
    static let bytesPerSample = 2

    /// The file's bytes. Samples past full scale are flattened to it, and ones that aren't
    /// numbers become silence, because a 16-bit file can hold neither.
    public func encoded() -> Data {
        // A WAV's sizes are 32-bit, so a clip longer than that can't be written whole.
        let count = min(samples.count, (Int(UInt32.max) - Self.headerBytes) / Self.bytesPerSample)
        let dataBytes = count * Self.bytesPerSample
        var data = Data(capacity: Self.headerBytes + dataBytes)
        data.append(contentsOf: Array("RIFF".utf8))
        data.append(littleEndian: UInt32(Self.headerBytes - 8 + dataBytes))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.append(littleEndian: UInt32(16))
        // Format 1 is uncompressed PCM, then one channel.
        data.append(littleEndian: UInt16(1))
        data.append(littleEndian: UInt16(1))
        data.append(littleEndian: UInt32(sampleRate))
        // Bytes per second, bytes per frame, bits per sample.
        data.append(littleEndian: UInt32(sampleRate * Self.bytesPerSample))
        data.append(littleEndian: UInt16(Self.bytesPerSample))
        data.append(littleEndian: UInt16(Self.bytesPerSample * 8))
        data.append(contentsOf: Array("data".utf8))
        data.append(littleEndian: UInt32(dataBytes))
        for sample in samples.prefix(count) {
            data.append(littleEndian: UInt16(bitPattern: Self.quantize(sample)))
        }
        return data
    }

    /// Full scale maps to 32767 both ways, so a clip and its mirror image encode alike.
    static func quantize(_ sample: Float) -> Int16 {
        guard sample.isFinite else { return 0 }
        return Int16((min(1, max(-1, sample)) * 32767).rounded())
    }

    /// Reads a file `encoded()` wrote, or any other mono 16-bit PCM WAV. Nil for anything else.
    public init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, Self.tag(bytes, at: 0) == "RIFF", Self.tag(bytes, at: 8) == "WAVE" else { return nil }
        var rate: Int?
        var offset = 12
        // Chunks can come in any order and files may carry extra ones, so walk them by size.
        while offset + 8 <= bytes.count {
            let size = Int(Self.uint32(bytes, at: offset + 4))
            let body = offset + 8
            guard body + size <= bytes.count else { return nil }
            if Self.tag(bytes, at: offset) == "fmt ", size >= 16 {
                let isMonoPCM16 = Self.uint16(bytes, at: body) == 1 && Self.uint16(bytes, at: body + 2) == 1
                    && Self.uint16(bytes, at: body + 14) == 16
                guard isMonoPCM16 else { return nil }
                rate = Int(Self.uint32(bytes, at: body + 4))
            } else if Self.tag(bytes, at: offset) == "data" {
                guard let rate else { return nil }
                sampleRate = rate
                samples = stride(from: body, to: body + size - 1, by: 2).map {
                    Float(Int16(bitPattern: Self.uint16(bytes, at: $0))) / 32767
                }
                return
            }
            // Chunks are padded to an even length.
            offset = body + size + size % 2
        }
        return nil
    }

    static func tag(_ bytes: [UInt8], at offset: Int) -> String {
        String(bytes: bytes[offset..<offset + 4], encoding: .ascii) ?? ""
    }

    static func uint16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(uint16(bytes, at: offset)) | UInt32(uint16(bytes, at: offset + 2)) << 16
    }
}

extension Data {
    fileprivate mutating func append<Value: FixedWidthInteger>(littleEndian value: Value) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
