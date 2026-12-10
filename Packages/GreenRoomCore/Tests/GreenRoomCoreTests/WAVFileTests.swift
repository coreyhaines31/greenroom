import Foundation
@testable import GreenRoomCore
import Testing

struct WAVFileTests {
    func text(_ data: Data, at offset: Int) -> String {
        String(bytes: data[offset..<offset + 4], encoding: .ascii) ?? ""
    }

    func number(_ data: Data, at offset: Int, bytes: Int) -> Int {
        (0..<bytes).reduce(0) { $0 | Int(data[offset + $1]) << (8 * $1) }
    }

    @Test func headerDescribesMono16BitPCM() {
        let data = WAVFile(sampleRate: 48_000, samples: [0, 0.5, -0.5]).encoded()
        #expect(data.count == 44 + 6)
        #expect(text(data, at: 0) == "RIFF")
        // Everything after the first eight bytes.
        #expect(number(data, at: 4, bytes: 4) == 36 + 6)
        #expect(text(data, at: 8) == "WAVE")
        #expect(text(data, at: 12) == "fmt ")
        #expect(number(data, at: 16, bytes: 4) == 16)
        // PCM, one channel.
        #expect(number(data, at: 20, bytes: 2) == 1)
        #expect(number(data, at: 22, bytes: 2) == 1)
        #expect(number(data, at: 24, bytes: 4) == 48_000)
        // Bytes per second, bytes per frame, bits per sample.
        #expect(number(data, at: 28, bytes: 4) == 96_000)
        #expect(number(data, at: 32, bytes: 2) == 2)
        #expect(number(data, at: 34, bytes: 2) == 16)
        #expect(text(data, at: 36) == "data")
        #expect(number(data, at: 40, bytes: 4) == 6)
    }

    @Test func samplesAreLittleEndianSigned16Bit() {
        let data = WAVFile(sampleRate: 44_100, samples: [1, -1, 0]).encoded()
        #expect(Array(data[44...]) == [0xFF, 0x7F, 0x01, 0x80, 0x00, 0x00])
    }

    @Test func aClipComesBackWithinOneStepOf16Bits() throws {
        let samples = AudioAnalysisTests.sine(440, amplitude: 0.8, seconds: 0.25, rate: 44_100)
        let decoded = try #require(WAVFile(WAVFile(sampleRate: 44_100, samples: samples).encoded()))
        #expect(decoded.sampleRate == 44_100)
        #expect(decoded.samples.count == samples.count)
        #expect(zip(decoded.samples, samples).allSatisfy { abs($0 - $1) <= 1.0 / 32_767 })
    }

    @Test func flattensWhatA16BitFileCannotHold() throws {
        let decoded = try #require(WAVFile(WAVFile(sampleRate: 48_000, samples: [2, -2, .nan, .infinity]).encoded()))
        #expect(decoded.samples == [1, -1, 0, 0])
    }

    @Test func anEmptyClipIsStillAFile() throws {
        let data = WAVFile(sampleRate: 48_000, samples: []).encoded()
        #expect(data.count == 44)
        #expect(try #require(WAVFile(data)).samples.isEmpty)
    }

    @Test func readsPastChunksItDoesNotKnow() throws {
        var data = WAVFile(sampleRate: 48_000, samples: [0.25, -0.25]).encoded()
        // Editors add a LIST chunk of tags. This one is three bytes, padded to four.
        let extra = Array("LIST".utf8) + [3, 0, 0, 0] + [1, 2, 3, 0]
        data.insert(contentsOf: extra, at: 36)
        let decoded = try #require(WAVFile(data))
        #expect(decoded.samples.count == 2)
        #expect(abs(decoded.samples[0] - 0.25) < 0.001)
    }

    @Test func refusesFilesItWouldMisread() {
        var stereo = WAVFile(sampleRate: 48_000, samples: [0, 0]).encoded()
        stereo[22] = 2
        #expect(WAVFile(stereo) == nil)
        var float = WAVFile(sampleRate: 48_000, samples: [0, 0]).encoded()
        float[20] = 3
        #expect(WAVFile(float) == nil)
        let cutShort = WAVFile(sampleRate: 48_000, samples: [0, 0, 0, 0]).encoded().dropLast(3)
        #expect(WAVFile(Data(cutShort)) == nil)
        #expect(WAVFile(Data("not a wav file at all".utf8)) == nil)
        #expect(WAVFile(Data()) == nil)
    }
}
