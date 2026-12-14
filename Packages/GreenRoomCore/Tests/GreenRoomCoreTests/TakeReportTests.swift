import Foundation
@testable import GreenRoomCore
import Testing

struct TakeReportTests {
    static let rate = 48_000.0

    /// A sine whose RMS is `level` dBFS. Its peak is 3 dB above that.
    static func tone(_ level: Double, seconds: Double, frequency: Double = 440, phase: Double = 0) -> [Float] {
        let amplitude = 2.0.squareRoot() * pow(10, level / 20)
        return (0..<Int(seconds * rate)).map {
            Float(amplitude * sin(2 * .pi * frequency * Double($0) / rate + phase))
        }
    }

    /// A second of room, then two seconds of talking, measured the way a real take is.
    static func take(speech: Double, noise: Double = -70) -> AudioMetrics {
        AudioAnalysis.metrics(tone(noise, seconds: 1) + tone(speech, seconds: 2), sampleRate: rate)
    }

    static func kinds(_ audio: AudioMetrics?, video: TakeVideoMetrics? = nil) -> [TakeIssue.Kind] {
        TakeReport.evaluate(audio: audio, video: video).issues.map(\.kind)
    }

    static func picture(_ brightness: Double, face: Double?) -> TakeVideoMetrics {
        TakeVideoMetrics(frames: 10, brightness: brightness, faceBrightness: face, framesWithFace: face == nil ? 0 : 10)
    }

    static let goodPicture = picture(0.45, face: 0.5)

    @Test func aCleanTakeHasNothingToFix() {
        let report = TakeReport.evaluate(audio: Self.take(speech: -20), video: Self.goodPicture)
        #expect(report.issues.isEmpty)
        #expect(report.score == 100)
        #expect(report.audio != nil && report.video == Self.goodPicture)
    }

    @Test func flagsClippingAndSaysToLowerTheGain() {
        let clipped = Self.tone(-70, seconds: 1) + Self.tone(3, seconds: 2).map { min(1, max(-1, $0)) }
        let report = TakeReport.evaluate(audio: AudioAnalysis.metrics(clipped, sampleRate: Self.rate), video: nil)
        // Clipped peaks are also over both peak limits; one line about it is enough.
        #expect(report.issues.map(\.kind) == [.clipping])
        #expect(report.issues.first?.message == "Peaks clip at 0 dBFS. Lower the mic's gain.")
        #expect(report.score == 70)
    }

    @Test func flagsPeaksOverMinusThree() {
        // Peaks sit 3 dB over a sine's RMS: -2.5 and -3.5 dBFS.
        #expect(Self.kinds(Self.take(speech: -5.5)) == [.tooLoud])
        #expect(Self.kinds(Self.take(speech: -6.5)).isEmpty)
        let message = TakeReport.evaluate(audio: Self.take(speech: -5.5), video: nil).issues.first?.message
        #expect(message == "Peaks reach -2.5 dBFS. Lower the mic's gain so they stay under -3.")
    }

    @Test func flagsPeaksBetweenSamplesOverMinusOne() {
        // A quarter-rate sine sampled 45 degrees off its crests: the wave peaks 3 dB over every sample.
        func take(truePeak: Double) -> AudioMetrics {
            let loud = Self.tone(truePeak - 3.01, seconds: 2, frequency: 12_000, phase: .pi / 4)
            return AudioAnalysis.metrics(Self.tone(-70, seconds: 1) + loud, sampleRate: Self.rate)
        }
        let over = take(truePeak: -0.4)
        #expect(over.peakDBFS < -3 && over.truePeakDBFS > -1)
        #expect(Self.kinds(over) == [.truePeakOver])
        #expect(Self.kinds(take(truePeak: -1.6)).isEmpty)
    }

    @Test func flagsAVoiceThatIsTooQuiet() {
        #expect(Self.kinds(Self.take(speech: -31, noise: -80)) == [.tooQuiet])
        #expect(Self.kinds(Self.take(speech: -29, noise: -80)).isEmpty)
        let message = TakeReport.evaluate(audio: Self.take(speech: -36, noise: -80), video: nil).issues.first?.message
        #expect(message == "Your voice averages -36 dBFS, which is quiet. Raise the mic's gain or move closer.")
    }

    @Test func flagsAHighNoiseFloorAndChargesMoreForALouderRoom() throws {
        #expect(Self.kinds(Self.take(speech: -20, noise: -61)).isEmpty)
        let hum = try #require(TakeReport.evaluate(audio: Self.take(speech: -20, noise: -59), video: nil).issues.first)
        #expect(hum.kind == .noisy && hum.points == 6)
        let fan = try #require(TakeReport.evaluate(audio: Self.take(speech: -20, noise: -48), video: nil).issues.first)
        #expect(fan.message == "Noise floor is -48 dBFS. That's room noise: turn off fans or move the mic closer.")
        #expect(fan.points == 17)
    }

    @Test func flagsAVoiceTooCloseToTheBackground() {
        #expect(Self.kinds(Self.take(speech: -20, noise: -39)) == [.noisy, .lowSNR])
        #expect(Self.kinds(Self.take(speech: -20, noise: -41)) == [.noisy])
    }

    @Test func saysWhenThereIsNoAudioTrackOrNoSound() {
        let missing = TakeReport.evaluate(audio: nil, video: Self.goodPicture)
        #expect(missing.issues.map(\.kind) == [.noAudio] && missing.score == 50)
        let zeros = AudioAnalysis.metrics(Array(repeating: 0, count: 96_000), sampleRate: Self.rate)
        // Silence is one problem, not also "too quiet" and "no contrast".
        #expect(Self.kinds(zeros) == [.silent])
        #expect(Self.kinds(Self.take(speech: -61, noise: -90)) == [.silent])
        #expect(Self.kinds(Self.take(speech: -59, noise: -90)) == [.tooQuiet])
    }

    @Test func flagsADarkPicture() {
        let audio = Self.take(speech: -20)
        #expect(Self.kinds(audio, video: Self.picture(0.03, face: nil)) == [.darkPicture])
        // Almost black with a face found is still a covered lens, not a lighting note.
        #expect(Self.kinds(audio, video: Self.picture(0.03, face: 0.03)) == [.darkPicture])
        #expect(Self.kinds(audio, video: Self.picture(0.14, face: nil)) == [.darkPicture])
        #expect(Self.kinds(audio, video: Self.picture(0.16, face: nil)) == [.noFace])
        // A dark room behind a lit face is a look, not a mistake.
        #expect(Self.kinds(audio, video: Self.picture(0.1, face: 0.5)).isEmpty)
    }

    @Test func flagsABlownOutPicture() {
        let audio = Self.take(speech: -20)
        #expect(Self.kinds(audio, video: Self.picture(0.86, face: 0.8)) == [.blownOutPicture])
        #expect(Self.kinds(audio, video: Self.picture(0.84, face: 0.8)).isEmpty)
    }

    @Test func flagsADarkOrBacklitFace() {
        let audio = Self.take(speech: -20)
        #expect(Self.kinds(audio, video: Self.picture(0.3, face: 0.19)) == [.darkFace])
        #expect(Self.kinds(audio, video: Self.picture(0.3, face: 0.21)).isEmpty)
        let backlit = TakeReport.evaluate(audio: audio, video: Self.picture(0.6, face: 0.25))
        #expect(backlit.issues.first?.message.hasPrefix("You're backlit") == true)
        #expect(Self.kinds(audio, video: Self.picture(0.4, face: 0.29)).isEmpty)
    }

    @Test func flagsAPictureWithNoFaceAndIgnoresAFileWithNoPicture() {
        let audio = Self.take(speech: -20)
        #expect(Self.kinds(audio, video: Self.picture(0.5, face: nil)) == [.noFace])
        let once = TakeVideoMetrics(frames: 10, brightness: 0.5, faceBrightness: 0.5, framesWithFace: 1)
        #expect(Self.kinds(audio, video: once).isEmpty)
        #expect(Self.kinds(audio, video: nil).isEmpty)
        let unread = TakeVideoMetrics(frames: 0, brightness: 0, faceBrightness: nil, framesWithFace: 0)
        #expect(Self.kinds(audio, video: unread).isEmpty)
    }

    @Test func scoreNeverGoesBelowZeroAndTheReportEncodes() throws {
        // Clipping (30), a loud room (25), no contrast (20), and a covered lens (40) come to more than 100.
        let samples = Self.tone(-10, seconds: 1) + Self.tone(3, seconds: 2).map { min(1, max(-1, $0)) }
        let report = TakeReport.evaluate(
            audio: AudioAnalysis.metrics(samples, sampleRate: Self.rate), video: Self.picture(0.01, face: nil)
        )
        #expect(report.issues.map(\.kind) == [.clipping, .noisy, .lowSNR, .darkPicture])
        #expect(report.issues.map(\.points) == [30, 25, 20, 40])
        #expect(report.score == 0)
        let json = try #require(String(bytes: JSONEncoder().encode(report), encoding: .utf8))
        #expect(json.contains(#""kind":"clipping""#) && json.contains(#""score":0"#))
        #expect(try JSONDecoder().decode(TakeReport.self, from: Data(json.utf8)) == report)
    }

    @Test func averagesTheFramesThatWereRead() {
        let metrics = TakeVideoMetrics.average([(0.4, 0.5), (0.6, nil), (0.5, 0.3)])
        #expect(metrics == TakeVideoMetrics(frames: 3, brightness: 0.5, faceBrightness: 0.4, framesWithFace: 2))
        let empty = TakeVideoMetrics.average([(0.2, nil)])
        #expect(empty == TakeVideoMetrics(frames: 1, brightness: 0.2, faceBrightness: nil, framesWithFace: 0))
        #expect(TakeVideoMetrics.average([]) == nil)
    }

    @Test func printsTheScoreTheFixesAndTheNumbers() {
        let audio = AudioMetrics(
            sampleRate: 48_000, durationSeconds: 3, rmsDBFS: -24, peakDBFS: -6.04, truePeakDBFS: -6, clippedSamples: 0,
            noiseFloorDBFS: -48.2, speechDBFS: -20.4, snrDB: 27.8, loudnessLUFS: -21.26
        )
        let report = TakeReport.evaluate(audio: audio, video: Self.picture(0.452, face: nil))
        #expect(report.text == """
            Score: 73 out of 100
            ! Noise floor is -48 dBFS. That's room noise: turn off fans or move the mic closer.
            ! No face in the picture. Check the framing.
            Sound: voice -20 dBFS, peaks -6.0 dBFS, noise floor -48 dBFS, loudness -21.3 LUFS
            Picture: brightness 45%, no face found
            """)
        let clean = TakeReport.evaluate(audio: Self.take(speech: -20), video: nil)
        #expect(clean.text.hasPrefix("Score: 100 out of 100\nNothing to fix.\nSound: voice -20 dBFS"))
    }
}
