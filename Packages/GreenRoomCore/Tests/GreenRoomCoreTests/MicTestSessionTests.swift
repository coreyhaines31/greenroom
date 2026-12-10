import Foundation
@testable import GreenRoomCore
import Testing

struct MicClipMathTests {
    @Test func keepsTheLoudestChannelWhole() {
        // Left is quiet, right is loud: the clip is the right channel, untouched.
        let kept = MicClipMath.loudestChannel([0.01, 0.5, -0.01, -0.4, 0.02, 0.3], channels: 2)
        #expect(kept.samples == [0.5, -0.4, 0.3])
        #expect(kept.channel == 2)
    }

    @Test func anInterfaceWithOneLiveInputIsNotHalved() {
        // The mic is on input 1 and inputs 2 to 4 carry nothing. An average would be a quarter the size.
        let frames: [Float] = [0.4, 0, 0, 0, -0.3, 0, 0, 0]
        let kept = MicClipMath.loudestChannel(frames, channels: 4)
        #expect(kept.samples == [0.4, -0.3])
        #expect(kept.channel == 1)
    }

    @Test func anArrayOutOfPhaseDoesNotCancel() {
        // Two capsules hearing the wave half a cycle apart sum to nothing. Keeping one keeps the voice.
        let kept = MicClipMath.loudestChannel([0.5, -0.5, -0.5, 0.5], channels: 2)
        #expect(kept.samples == [0.5, -0.5])
        #expect(kept.channel == 1)
    }

    @Test func monoPassesThroughAndOddTailsAreDropped() {
        #expect(MicClipMath.loudestChannel([0.1, 0.2, 0.3], channels: 1).samples == [0.1, 0.2, 0.3])
        // Three samples of a two-channel mic are one whole frame and a stray half.
        #expect(MicClipMath.loudestChannel([0.3, 0.2, 0.1], channels: 2).samples == [0.3])
        #expect(MicClipMath.loudestChannel([], channels: 2).samples.isEmpty)
        #expect(MicClipMath.loudestChannel([.nan, 0.2, .nan, 0.2], channels: 2).channel == 2)
    }

    @Test func micsThatStartedEarlyLoseTheirHeadStart() {
        // The second mic started last. The first was 10 ms ahead of it, the third 5 ms.
        let skips = MicClipMath.framesToSkip(
            starts: [1_000_000_000, 1_010_000_000, 1_005_000_000], sampleRates: [48_000, 44_100, 16_000]
        )
        #expect(skips == [480, 0, 80])
        #expect(MicClipMath.framesToSkip(starts: [], sampleRates: []).isEmpty)
    }

    @Test func clipsAreCutToTheShortestOne() {
        let cut = MicClipMath.commonLength([480_000, 479_000, 481_000], wanted: 480_000)
        #expect(cut.length == 479_000)
        #expect(cut.kept == [true, true, true])
    }

    @Test func aMicThatStalledIsLeftOutInsteadOfShorteningTheRest() {
        let cut = MicClipMath.commonLength([480_000, 1000, 0], wanted: 480_000)
        #expect(cut.length == 480_000)
        #expect(cut.kept == [true, false, false])
        #expect(MicClipMath.commonLength([0], wanted: 480_000).length == 0)
    }

    func clip(_ name: String, samples: Int, take: Int = 1) -> MicClip {
        MicClip(
            name: name, transport: .usb, nativeSampleRate: 48_000, take: take,
            samples: Array(repeating: 0.1, count: samples)
        )
    }

    @Test func oneTakesClipsEndUpTheSameLength() {
        let clips = [clip("One", samples: 1000), clip("Two", samples: 990), clip("Gone", samples: 10)]
        let known = MicTestFailure(name: "Shut", reason: "macOS wouldn't open it.")
        let recording = MicTestRecording.aligned(clips, wanted: 1000, failures: [known])
        #expect(recording.clips.map(\.name) == ["One", "Two"])
        #expect(recording.clips.map(\.samples.count) == [990, 990])
        #expect(recording.failures == [
            known, MicTestFailure(name: "Gone", reason: "It stopped sending audio partway through.")
        ])
    }

    @Test func aMicThatSentOnlyZerosIsAFailureNotAClip() {
        var muted = clip("Muted", samples: 900)
        muted.samples = Array(repeating: 0, count: 900)
        var quiet = clip("Quiet room", samples: 1000)
        quiet.samples = Array(repeating: 0, count: 999) + [0.000_01]
        let recording = MicTestRecording.aligned([muted, clip("One", samples: 1000), quiet], wanted: 1000)
        #expect(recording.clips.map(\.name) == ["One", "Quiet room"])
        // The muted mic's shorter clip doesn't shorten the others.
        #expect(recording.clips.map(\.samples.count) == [1000, 1000])
        #expect(recording.failures.map(\.name) == ["Muted"])
        #expect(recording.failures.first?.reason.hasPrefix("It sent only silence.") == true)
    }

    @Test func takesJoinIntoOneTestOfEqualClips() {
        let first = MicTestRecording(clips: [clip("One", samples: 1000), clip("Two", samples: 1000)])
        let failure = MicTestFailure(name: "Lapel mic", reason: "It opened but sent no audio.")
        let second = MicTestRecording(clips: [clip("AirPods", samples: 960, take: 2)], failures: [failure])
        let joined = MicTestRecording.joining([first, second])
        #expect(joined.clips.map(\.name) == ["One", "Two", "AirPods"])
        #expect(joined.clips.map(\.take) == [1, 1, 2])
        #expect(joined.clips.allSatisfy { $0.samples.count == 960 })
        #expect(joined.failures == [failure])
        #expect(MicTestRecording.joining([]) == MicTestRecording())
    }
}

struct LevelMatchTests {
    func tone(_ amplitude: Double, seconds: Double = 2) -> [Float] {
        AudioAnalysisTests.sine(1000, amplitude: amplitude, seconds: seconds)
    }

    func metrics(_ samples: [Float]) -> AudioMetrics {
        AudioAnalysis.metrics(samples, sampleRate: 48_000)
    }

    @Test func bringsEveryClipToTheSameLoudness() throws {
        let clips = [tone(0.05), tone(0.1), tone(0.3)]
        let (match, gains) = LevelMatch.plan(clips.map(metrics))
        #expect(match == LevelMatch(measure: .loudness, target: -19))
        // The quiet mic comes up and the hot one comes down.
        #expect(gains[0] > 9 && gains[2] < -5)
        for (clip, gain) in zip(clips, gains) {
            let matched = metrics(LevelMatch.apply(gainDB: gain, to: clip))
            #expect(abs(try #require(matched.loudnessLUFS) - -19) < 0.05)
        }
    }

    @Test func lowersEveryClipTogetherBeforeLettingOneClip() throws {
        // A quiet voice with one hard pop near full scale: raising it to -19 LUFS would clip the pop.
        var peaky = tone(0.02)
        peaky[48_000] = 0.9
        let clips = [peaky, tone(0.1)]
        let (match, gains) = LevelMatch.plan(clips.map(metrics))
        #expect(match.target < -30)
        let matched = zip(clips, gains).map { metrics(LevelMatch.apply(gainDB: $1, to: $0)) }
        #expect(matched.allSatisfy { $0.truePeakDBFS <= LevelMatch.peakCeilingDBFS + 0.01 && $0.clippedSamples == 0 })
        let loudness = try matched.map { try #require($0.loudnessLUFS) }
        #expect(abs(loudness[0] - loudness[1]) < 0.1)
    }

    @Test func aDeadMicIsLeftAsItIs() {
        let (match, gains) = LevelMatch.plan([metrics(Array(repeating: 0, count: 96_000)), metrics(tone(0.1))])
        #expect(match.measure == .loudness)
        #expect(gains[0] == 0)
        #expect(abs(gains[1] - 4.01) < 0.1)
    }

    @Test func clipsTooShortForLoudnessMatchOnSpeechLevel() {
        let clips = [tone(0.05, seconds: 0.3), tone(0.2, seconds: 0.3)]
        let (match, gains) = LevelMatch.plan(clips.map(metrics))
        #expect(match == LevelMatch(measure: .speech, target: -20))
        for (clip, gain) in zip(clips, gains) {
            #expect(abs(metrics(LevelMatch.apply(gainDB: gain, to: clip)).speechDBFS - -20) < 0.05)
        }
    }

    @Test func nothingToMatchIsNotAnError() {
        #expect(LevelMatch.plan([]).gainsDB.isEmpty)
        #expect(LevelMatch.apply(gainDB: 6.0206, to: [0.25, -0.25]).allSatisfy { abs(abs($0) - 0.5) < 0.0001 })
    }
}

struct MicTestFileNamesTests {
    @Test func namesFilesAfterTheMics() {
        #expect(MicTestFileNames.make(["Shure MV7", "Lapel mic"]) == ["Shure MV7", "Lapel mic"])
    }

    @Test func micsThatShareANameGetANumber() {
        let names = MicTestFileNames.make(["USB Audio", "USB Audio", "usb audio"])
        #expect(names == ["USB Audio", "USB Audio 2", "usb audio 3"])
    }

    @Test func aNameCannotCollideWithAnotherMicsMatchedCopy() {
        // "Desk matched.wav" is already the first mic's level-matched file.
        #expect(MicTestFileNames.make(["Desk", "Desk matched"]) == ["Desk", "Desk matched 2"])
        #expect(MicTestFileNames.make(["Desk matched", "Desk"]) == ["Desk matched", "Desk 2"])
    }

    @Test func aNameIsAlwaysOnePlainFileName() {
        #expect(MicTestFileNames.safe("Scarlett 2i2 1/2") == "Scarlett 2i2 1-2")
        #expect(MicTestFileNames.safe("../../etc/passwd") == "etc-passwd")
        #expect(MicTestFileNames.safe("Corey’s AirPods Pro") == "Corey-s AirPods Pro")
        #expect(MicTestFileNames.safe("  Mic:  \"A\"  ") == "Mic- -A")
        #expect(MicTestFileNames.safe(".hidden") == "hidden")
        #expect(MicTestFileNames.safe("Микрофон 麦克风") == "Микрофон 麦克风")
        #expect(MicTestFileNames.safe("///") == "Mic")
        #expect(MicTestFileNames.safe("") == "Mic")
        #expect(MicTestFileNames.safe(String(repeating: "long ", count: 40)).count <= 60)
    }
}
