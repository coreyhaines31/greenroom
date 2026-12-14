import Foundation
@testable import GreenRoomCore
import Testing

struct TakeFilesTests {
    @Test func namesTakesForWhenTheyStarted() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        // 2026-12-10 09:30:05 UTC.
        #expect(TakeFiles.name(Date(timeIntervalSince1970: 1_796_895_005), timeZone: utc)
            == "Take 2026-12-10 at 09.30.05.mov")
        #expect(TakeFiles.folder.path.hasSuffix("/Movies/Green Room"))
        #expect(TakeSource.greenRoom.rawValue == "greenroom" && TakeSource.obs.rawValue == "obs")
    }

    @Test func saysWhichRecordingsMacOSCannotRead() {
        let problem = TakeFiles.readProblem(URL(fileURLWithPath: "/Users/me/Movies/2026-12-10 09-30-00.MKV"))
        #expect(problem == .unreadableFormat("mkv"))
        #expect(problem?.message.contains("can't read .mkv files") == true)
        #expect(problem?.message.contains("Recording Format to MP4 or MOV") == true)
        #expect(problem?.localizedDescription == problem?.message)
        for readable in ["take.mp4", "take.mov", "take.m4a", "take.wav", "take"] {
            #expect(TakeFiles.readProblem(URL(fileURLWithPath: "/tmp/\(readable)")) == nil)
        }
    }

    @Test func looksAtAboutAFrameASecondAndTenAtMost() {
        // A minute: ten frames, evenly spread, none in the first second and a half.
        let long = TakeFiles.frameTimes(duration: 61.5)
        #expect(long.count == 10)
        #expect(abs(long[0] - 4.5) < 0.001 && abs(long[9] - 58.5) < 0.001)
        // Five seconds: one for each second after the camera settles.
        #expect(TakeFiles.frameTimes(duration: 5).count == 3)
        // Even a very short take gets one look, inside the take.
        let short = TakeFiles.frameTimes(duration: 0.4)
        #expect(short.count == 1 && short[0] > 0.1 && short[0] < 0.4)
        #expect(TakeFiles.frameTimes(duration: 0).isEmpty)
        #expect(TakeFiles.frameTimes(duration: .nan).isEmpty)
    }

    @Test func mixesChannelsThatCarrySoundAndLeavesOutEmptyOnes() {
        var stereo = MonoMix()
        stereo.append([0.5, 0.3, -0.5, -0.1], channels: 2)
        stereo.append([0.2, 0.2], channels: 2)
        #expect(zip(stereo.samples, [0.4, -0.3, 0.2]).allSatisfy { abs($0 - $1) < 0.000_01 })

        // A mic on input 1 of a two-input interface: the level is the mic's, not half of it.
        var oneSided = MonoMix()
        oneSided.append([0.5, 0, -0.5, 0.000_01], channels: 2)
        #expect(zip(oneSided.samples, [0.5, -0.5]).allSatisfy { abs($0 - $1) < 0.000_1 })

        var mono = MonoMix()
        mono.append([0.1, 0.2, 0.3], channels: 1)
        #expect(mono.samples == [0.1, 0.2, 0.3])
    }

    @Test func aSilentOrEmptyRecordingMixesToSilence() {
        var silent = MonoMix()
        silent.append([0, 0, 0, 0], channels: 2)
        #expect(silent.samples == [0, 0])
        #expect(MonoMix().samples.isEmpty)
        var broken = MonoMix()
        broken.append([.nan, 0.5], channels: 2)
        broken.append([0.5], channels: 0)
        #expect(broken.samples == [0.5])
    }

    @Test func printsATakeWithItsReportOrWhyThereIsNone() throws {
        let report = TakeReport.evaluate(audio: nil, video: nil)
        let take = Take(file: "/Users/me/Movies/Green Room/Take.mov", recorder: .greenRoom, report: report)
        #expect(take.text.hasPrefix("Recorded with Green Room: /Users/me/Movies/Green Room/Take.mov\nScore: 50"))
        let unread = Take(
            file: "/Users/me/Movies/take.mkv", recorder: .obs, report: nil,
            evaluationError: TakeError.unreadableFormat("mkv").message
        )
        #expect(unread.text.hasPrefix("Recorded with OBS: /Users/me/Movies/take.mkv\nGreen Room can't read .mkv"))
        // A file that was only judged has no recorder, in print or in JSON.
        let judged = Take(file: "/tmp/take.mp4", recorder: nil, report: report)
        #expect(judged.text.hasPrefix("Score: 50 out of 100"))
        let json = try #require(String(bytes: JSONEncoder().encode(judged), encoding: .utf8))
        #expect(!json.contains("recorder") && !json.contains("evaluationError") && json.contains(#""file""#))
        #expect(try JSONDecoder().decode(Take.self, from: JSONEncoder().encode(unread)) == unread)
    }
}
