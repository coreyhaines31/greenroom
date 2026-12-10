import CoreAudio
import Foundation
@testable import GreenRoomCore
import Testing

/// The parts of the recorder that run without a microphone: storing what Core Audio delivers,
/// and converting a clip to the shared sample rate.
struct MicClipRecorderTests {
    /// Feeds one buffer of interleaved samples through the recorder's callback.
    func append(_ samples: [Float32], channels: UInt32, at nanos: UInt64, to state: inout MicCapture.State) {
        var samples = samples
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: channels, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress
                )
            )
            MicCapture.append(&list, at: nanos, to: &state)
        }
    }

    @Test func audioBeforeTheTakeOnlyProvesTheMicIsAwake() {
        var state = MicCapture.State()
        append([0.1, 0.2, 0.3, 0.4], channels: 2, at: 100, to: &state)
        #expect(state.callbacks == 1 && state.channels == 2)
        #expect(state.frames.isEmpty && state.first == nil)
    }

    @Test func keepsEveryChannelAndTheTimeOfTheFirstFrame() {
        var state = MicCapture.State()
        append([0, 0], channels: 2, at: 100, to: &state)
        state.isKeeping = true
        append([0.1, 0.2, 0.3, 0.4], channels: 2, at: 200, to: &state)
        append([0.5, 0.6], channels: 2, at: 300, to: &state)
        #expect(state.frames == [0.1, 0.2, 0.3, 0.4, 0.5, 0.6])
        #expect(state.first == 200)
    }

    @Test func dropsABufferWhoseLayoutChangedMidTake() {
        var state = MicCapture.State()
        append([0, 0], channels: 2, at: 100, to: &state)
        state.isKeeping = true
        append([0.1, 0.2, 0.3], channels: 1, at: 200, to: &state)
        #expect(state.frames.isEmpty)
        append([], channels: 2, at: 300, to: &state)
        #expect(state.frames.isEmpty && state.first == nil)
    }

    @Test func convertsAClipToTheSharedRateWithoutChangingItsLevel() throws {
        let tone = AudioAnalysisTests.sine(1000, amplitude: 0.5, seconds: 1, rate: 44_100)
        let converted = try #require(MicClipRecorder.resample(tone, from: 44_100, to: 48_000))
        // One second is one second at either rate, give or take the converter's edges.
        #expect(abs(converted.count - 48_000) < 200)
        let metrics = AudioAnalysis.metrics(converted, sampleRate: 48_000)
        #expect(abs(metrics.rmsDBFS - -9.03) < 0.2)
        #expect(SpectralBalance.measure(converted, sampleRate: 48_000).midDB > -0.1)
    }

    @Test func aHeadsetsCallModeRateConvertsToo() throws {
        let tone = AudioAnalysisTests.sine(1000, amplitude: 0.5, seconds: 1, rate: 16_000)
        let converted = try #require(MicClipRecorder.resample(tone, from: 16_000, to: 48_000))
        #expect(abs(converted.count - 48_000) < 200)
        #expect(abs(AudioAnalysis.metrics(converted, sampleRate: 48_000).rmsDBFS - -9.03) < 0.2)
    }

    /// A recording that is silent until `at` seconds, then a 1 kHz tone for a tenth of a second.
    func beep(at start: Double, seconds: Double, rate: Double) -> [Float] {
        (0..<Int(seconds * rate)).map { index in
            let time = Double(index) / rate
            return time >= start && time < start + 0.1 ? Float(0.5 * sin(2 * .pi * 1000 * time)) : 0
        }
    }

    @Test func linesUpMicsThatStartedAtDifferentMomentsAndRates() throws {
        // The same beep, one second after the first mic started. The second mic started a quarter
        // second later, runs at another rate, and carries the sound on its second channel only.
        let early = MicTaken(
            name: "Early", transport: .usb, sampleRate: 48_000, channels: 1, first: 1_000_000_000,
            frames: beep(at: 1, seconds: 1.5, rate: 48_000)
        )
        let late = MicTaken(
            name: "Late", transport: .usb, sampleRate: 44_100, channels: 2, first: 1_250_000_000,
            frames: beep(at: 0.75, seconds: 1.25, rate: 44_100).flatMap { [0, $0] }
        )
        let recording = MicClipRecorder.clips([early, late], seconds: 1, take: 3, failures: [])
        #expect(recording.failures.isEmpty)
        #expect(recording.clips.map(\.name) == ["Early", "Late"])
        #expect(recording.clips.map(\.channelUsed) == [1, 2])
        #expect(recording.clips.map(\.nativeSampleRate) == [48_000, 44_100])
        #expect(recording.clips.allSatisfy { $0.take == 3 })
        let lengths = recording.clips.map(\.samples.count)
        #expect(lengths[0] == lengths[1] && lengths[0] > 47_000 && lengths[0] <= 48_000)
        // Both clips start when the late mic did, so the beep is 0.75 s into each: sample 36,000.
        for clip in recording.clips {
            let heard = try #require(clip.samples.firstIndex { abs($0) > 0.1 })
            #expect(abs(heard - 36_000) < 96, "\(clip.name) heard the beep at \(heard)")
        }
    }

    @Test func aMicThatNeverStartedIsReportedAndTheRestAreKept() {
        let fine = MicTaken(
            name: "Fine", transport: .builtIn, sampleRate: 48_000, channels: 1, first: 5,
            frames: beep(at: 0.2, seconds: 1, rate: 48_000)
        )
        let dead = MicTaken(name: "Dead", transport: .usb, sampleRate: 48_000, channels: 1, first: nil, frames: [])
        let recording = MicClipRecorder.clips([fine, dead], seconds: 1, take: 1, failures: [])
        #expect(recording.clips.map(\.name) == ["Fine"])
        #expect(recording.failures.map(\.name) == ["Dead"])
    }

    @Test func aClipAlreadyAtTheSharedRateIsLeftAlone() {
        #expect(MicClipRecorder.resample([0.1, 0.2], from: 48_000, to: 48_000) == [0.1, 0.2])
        #expect(MicClipRecorder.resample([], from: 44_100, to: 48_000) == nil)
    }
}
