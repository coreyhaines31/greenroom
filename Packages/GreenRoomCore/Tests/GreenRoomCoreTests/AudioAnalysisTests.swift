import Foundation
@testable import GreenRoomCore
import Testing

struct AudioAnalysisTests {
    static func sine(
        _ frequency: Double, amplitude: Double, seconds: Double, rate: Double = 48_000, phase: Double = 0
    ) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / rate + phase)) }
    }

    @Test func measuresLevelAndPeakOfASine() {
        let metrics = AudioAnalysis.metrics(Self.sine(440, amplitude: 0.5, seconds: 1), sampleRate: 48_000)
        // A sine's RMS is 3.01 dB under its peak: 0.5 is -6.02 dBFS.
        #expect(abs(metrics.rmsDBFS - -9.03) < 0.05)
        #expect(abs(metrics.peakDBFS - -6.02) < 0.05)
        #expect(metrics.clippedSamples == 0)
        #expect(abs(metrics.durationSeconds - 1) < 0.001)
    }

    @Test func countsSamplesFlattenedAtFullScale() {
        let clipped = Self.sine(440, amplitude: 2, seconds: 0.5).map { min(1, max(-1, $0)) }
        let metrics = AudioAnalysis.metrics(clipped, sampleRate: 48_000)
        // A sine twice too loud spends two thirds of its time past full scale.
        #expect(metrics.clippedSamples > 15_000 && metrics.clippedSamples < 17_000)
        #expect(metrics.peakDBFS == 0)
    }

    @Test func findsPeaksBetweenSamples() {
        // A quarter-rate sine sampled 45 degrees off its crests: every sample is 0.707, the wave reaches 1.
        let samples = Self.sine(12_000, amplitude: 1, seconds: 0.1, phase: .pi / 4)
        let metrics = AudioAnalysis.metrics(samples, sampleRate: 48_000)
        #expect(abs(metrics.peakDBFS - -3.01) < 0.05)
        #expect(abs(metrics.truePeakDBFS) < 0.3)
    }

    @Test func readsNoiseFloorFromTheQuietPartsAndSpeechFromTheLoud() {
        let take = Self.sine(200, amplitude: 0.001, seconds: 1) + Self.sine(200, amplitude: 0.5, seconds: 1)
        let metrics = AudioAnalysis.metrics(take, sampleRate: 48_000)
        #expect(abs(metrics.noiseFloorDBFS - -63.01) < 0.1)
        #expect(abs(metrics.speechDBFS - -9.03) < 0.1)
        #expect(abs(metrics.snrDB - 53.98) < 0.2)
    }

    @Test func silenceAndEmptyClipsStayEncodable() throws {
        let empty = AudioAnalysis.metrics([], sampleRate: 48_000)
        #expect(empty.durationSeconds == 0 && empty.rmsDBFS == AudioMetrics.silenceDBFS && empty.loudnessLUFS == nil)
        let silent = AudioAnalysis.metrics(Array(repeating: 0, count: 48_000), sampleRate: 48_000)
        #expect(silent.rmsDBFS == AudioMetrics.silenceDBFS && silent.noiseFloorDBFS == AudioMetrics.silenceDBFS)
        #expect(silent.loudnessLUFS == nil)
        // JSON has no infinity, so a silent clip must not produce one.
        _ = try JSONEncoder().encode(silent)
    }

    @Test func ignoresSamplesThatAreNotNumbers() {
        var samples = Self.sine(440, amplitude: 0.5, seconds: 1)
        samples[100] = .nan
        samples[200] = .infinity
        let metrics = AudioAnalysis.metrics(samples, sampleRate: 48_000)
        #expect(abs(metrics.rmsDBFS - -9.03) < 0.05)
    }

    @Test func loudnessOfATestToneMatchesTheStandard() throws {
        // BS.1770: a full-scale 1 kHz sine in one channel reads -3.01 LKFS, so one at -20 dBFS reads -23.01.
        for rate in [48_000.0, 44_100, 16_000] {
            let tone = Self.sine(1000, amplitude: 0.1, seconds: 3, rate: rate)
            let loudness = try #require(Loudness.integrated(tone, sampleRate: rate))
            #expect(abs(loudness - -23.01) < 0.1, "at \(rate) Hz")
        }
    }

    @Test func loudnessLeavesOutThePauses() throws {
        let speech = Self.sine(1000, amplitude: 0.1, seconds: 3)
        let alone = try #require(Loudness.integrated(speech, sampleRate: 48_000))
        let withPause = try #require(Loudness.integrated(
            speech + Array(repeating: 0, count: 3 * 48_000), sampleRate: 48_000
        ))
        // A plain average over the pause would read 3 LU lower.
        #expect(abs(withPause - alone) < 0.5)
    }

    @Test func loudnessNeedsAFullBlock() {
        #expect(Loudness.integrated(Self.sine(1000, amplitude: 0.1, seconds: 0.2), sampleRate: 48_000) == nil)
    }

    @Test func weightingMatchesTheStandardsCoefficientsAt48k() {
        func close(_ got: [Double], _ expected: [Double]) -> Bool {
            got.count == expected.count && zip(got, expected).allSatisfy { abs($0 - $1) < 1e-6 }
        }
        let shelf = KWeighting.shelf(sampleRate: 48_000)
        #expect(close(shelf.feedforward, [1.53512485958697, -2.69169618940638, 1.19839281085285]))
        #expect(close(shelf.feedback, [-1.69065929318241, 0.73248077421585]))
        #expect(close(KWeighting.highPass(sampleRate: 48_000).feedback, [-1.99004745483398, 0.99007225036621]))
    }
}
