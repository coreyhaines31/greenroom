import Foundation
@testable import GreenRoomCore
import Testing

struct MicTestPromptTests {
    /// The session a store would save for these clips, without touching the disk more than a test folder.
    func session(_ clips: [MicClip], failures: [MicTestFailure] = []) throws -> MicTestSession {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MicTestPromptTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = try MicTestStore(folder: folder).save(
            MicTestRecording(clips: clips, failures: failures), at: Date(timeIntervalSince1970: 1_796_872_502)
        )
        return try #require(saved.session)
    }

    func clip(_ name: String, take: Int = 1, transport: Transport = .usb, amplitude: Double = 0.1) -> MicClip {
        MicTestStoreTests.clip(name, amplitude: amplitude, transport: transport, take: take)
    }

    @Test func saysTheClipsAreTheSameTakeWhenRecordedTogether() throws {
        let prompt = MicTestPrompt.text(try session([clip("Shure MV7"), clip("Lapel mic"), clip("Built-in")]))
        #expect(prompt.contains("All 3 microphones recorded at the same moment, so every clip is the same take."))
        #expect(!prompt.contains("separate takes"))
        #expect(prompt.contains("on 3 microphones with Green Room's mic test on 2026-12-10 at 03:15 UTC"))
    }

    @Test func saysTheClipsAreSeparateTakesWhenRecordedOneAtATime() throws {
        let clips = [clip("Shure MV7"), clip("AirPods Pro", take: 2, transport: .bluetooth)]
        let prompt = MicTestPrompt.text(try session(clips))
        #expect(prompt.contains("These are separate takes: the microphones recorded one at a time"))
        #expect(!prompt.contains("the same moment"))
    }

    @Test func saysWhichClipsShareATakeWhenOnlySomeDo() throws {
        let prompt = MicTestPrompt.text(
            try session([clip("Shure MV7"), clip("Lapel mic"), clip("AirPods Pro", take: 2, transport: .bluetooth)])
        )
        #expect(prompt.contains("Clips with the same take number recorded at the same moment"))
        #expect(prompt.contains("different take numbers are separate takes"))
        let row = "| AirPods Pro | Bluetooth | 48 kHz | 2 | `AirPods Pro.wav` | `AirPods Pro matched.wav` |"
        #expect(prompt.contains(row))
    }

    @Test func namesEveryFileAndSaysWhichAreLevelMatched() throws {
        let saved = try session([clip("Shure MV7", amplitude: 0.3), clip("Lapel mic")])
        let prompt = MicTestPrompt.text(saved)
        for file in saved.clips.flatMap({ [$0.file, $0.matchedFile] }) {
            #expect(prompt.contains("`\(file)`"), "\(file)")
        }
        let header = "| Microphone | Connection | Native rate | Take | As recorded | Level-matched | Gain |"
        #expect(prompt.contains(header))
        #expect(prompt.contains("every microphone's speech plays equally loud (-19.0 LUFS)"))
        #expect(prompt.contains("no EQ, noise reduction, or compression"))
        // The hot mic comes down 5.5 dB and the quiet one comes up 4.0.
        #expect(prompt.contains("`Shure MV7 matched.wav` | -5.5 dB |"))
        #expect(prompt.contains("`Lapel mic matched.wav` | +4.0 dB |"))
    }

    @Test func carriesTheMetricsTable() throws {
        let saved = try session([clip("Shure MV7"), clip("Lapel mic")])
        let prompt = MicTestPrompt.text(saved)
        #expect(prompt.contains("| Microphone | Speech level | Noise floor | Signal-to-noise | Loudness | True peak |"))
        // A 1 kHz tone at 0.1: -23.0 dBFS RMS, -20.0 dBFS peak, all of it in the mids.
        #expect(prompt.contains("| Shure MV7 | -23.0 | -23.0 | 0.0 | -23.0 | -20.0 | 0 | "))
        let metrics = saved.clips[0].metrics
        #expect(prompt.contains(String(format: "%.1f", metrics.speechDBFS)))
        #expect(prompt.split(separator: "\n").filter { $0.hasPrefix("| Lapel mic |") }.count == 2)
    }

    @Test func asksAboutEachQualityOfASpokenVoice() throws {
        let prompt = MicTestPrompt.text(try session([clip("One"), clip("Two")]))
        for quality in ["clarity", "warmth", "noise", "room echo", "sibilance", "proximity effect"] {
            #expect(prompt.contains(quality), "\(quality)")
        }
        #expect(prompt.contains("spoken voice"))
        #expect(prompt.contains("All 2 microphones ranked from best to worst"))
        #expect(prompt.contains("Start by saying how you examined the clips"))
    }

    @Test func oneMicAsksForAJudgmentNotARanking() throws {
        let prompt = MicTestPrompt.text(try session([clip("Shure MV7")]))
        #expect(prompt.hasPrefix("# How does this microphone sound for my voice?"))
        #expect(!prompt.contains("ranked") && !prompt.contains("same moment"))
    }

    @Test func pointsOutClippingCallModeChannelsDeadMicsAndFailures() throws {
        var clipped = clip("Hot mic")
        clipped.samples = clipped.samples.map { min(1, max(-1, $0 * 20)) }
        var headset = clip("AirPods Pro", take: 2, transport: .bluetooth)
        headset.nativeSampleRate = 16_000
        var array = clip("Studio Display Microphone")
        array.channels = 3
        array.channelUsed = 2
        var dead = clip("Muted mic")
        dead.samples = Array(repeating: 0, count: 48_000)
        let failure = MicTestFailure(name: "Lapel mic", reason: "It stopped sending audio partway through.")
        let prompt = MicTestPrompt.text(try session([clipped, headset, array, dead], failures: [failure]))
        #expect(prompt.contains("- Hot mic clipped: "))
        #expect(prompt.contains("- AirPods Pro ran at 16 kHz (a Bluetooth headset in call mode), so it captured"))
        #expect(prompt.contains("so it captured nothing above 8 kHz."))
        #expect(prompt.contains("- Studio Display Microphone delivers 3 channels. Its clip is channel 2 alone"))
        #expect(prompt.contains("- Muted mic recorded close to silence"))
        #expect(prompt.contains("- Lapel mic was meant to be in this test and has no clip: It stopped sending audio"))
    }

    @Test func aCleanTestHasNoNotes() throws {
        let prompt = MicTestPrompt.text(try session([clip("One"), clip("Two")]))
        #expect(!prompt.contains("Things to know about these clips"))
    }

    @Test func aPipeInAMicsNameDoesNotBreakTheTable() throws {
        let prompt = MicTestPrompt.text(try session([clip("Left | Right"), clip("Two")]))
        #expect(prompt.contains("| Left / Right | USB |"))
    }

    @Test func holdsNoLeftoverPlaceholdersOrIndentation() throws {
        let prompt = MicTestPrompt.text(try session([clip("One"), clip("Two", take: 2)]))
        #expect(!prompt.contains("\\(") && !prompt.contains("  \n") && !prompt.contains("\n    "))
        #expect(prompt.hasSuffix(".\n") && !prompt.hasSuffix("\n\n"))
    }
}
