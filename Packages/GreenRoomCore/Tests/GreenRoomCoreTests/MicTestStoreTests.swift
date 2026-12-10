import Foundation
@testable import GreenRoomCore
import Testing

struct MicTestStoreTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "MicTestStoreTests-\(UUID().uuidString)")
    let now = Date(timeIntervalSince1970: 1_796_872_502)
    var store: MicTestStore { MicTestStore(folder: folder) }

    static func clip(
        _ name: String, amplitude: Double = 0.1, transport: Transport = .usb, take: Int = 1, rate: Double = 48_000
    ) -> MicClip {
        MicClip(
            name: name, transport: transport, nativeSampleRate: rate, take: take,
            samples: AudioAnalysisTests.sine(1000, amplitude: amplitude, seconds: 1)
        )
    }

    func files(in url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }

    /// Every key anywhere in a JSON value.
    func keys(_ value: Any) -> Set<String> {
        if let object = value as? [String: Any] {
            return object.reduce(Set(object.keys)) { $0.union(keys($1.value)) }
        }
        return (value as? [Any] ?? []).reduce([]) { $0.union(keys($1)) }
    }

    @Test func savesEachClipItsMatchedCopyThePromptAndTheSession() throws {
        let recording = MicTestRecording(clips: [Self.clip("Shure MV7", amplitude: 0.3), Self.clip("Lapel mic")])
        let saved = try store.save(recording, at: now)
        #expect(saved.name == "20261210T031502Z")
        #expect(try files(in: saved.folder) == [
            "Lapel mic matched.wav", "Lapel mic.wav", "Shure MV7 matched.wav", "Shure MV7.wav", "ai-prompt.md",
            "session.json"
        ])
        let session = try #require(saved.session)
        #expect(session.version == 1 && session.recordedAt == now && session.simultaneous)
        #expect(session.sampleRate == 48_000 && abs(session.seconds - 1) < 0.001)
        #expect(session.clips.map(\.name) == ["Shure MV7", "Lapel mic"])
        #expect(session.clips.map(\.file) == ["Shure MV7.wav", "Lapel mic.wav"])
        #expect(session.clips.map(\.matchedFile) == ["Shure MV7 matched.wav", "Lapel mic matched.wav"])
        #expect(abs(session.clips[0].metrics.peakDBFS - -10.46) < 0.05)
        #expect(session.clips[0].balance.midDB > -0.1)
    }

    @Test func clipsAre16BitMono48kAndMatchedCopiesDifferOnlyInLevel() throws {
        let clips = [Self.clip("Quiet", amplitude: 0.05), Self.clip("Hot", amplitude: 0.4)]
        let saved = try store.save(MicTestRecording(clips: clips), at: now)
        let session = try #require(saved.session)
        var loudness: [Double] = []
        for clip in session.clips {
            let raw = try #require(WAVFile(Data(contentsOf: saved.folder.appending(path: clip.file))))
            let matched = try #require(WAVFile(Data(contentsOf: saved.folder.appending(path: clip.matchedFile))))
            #expect(raw.sampleRate == 48_000 && matched.sampleRate == 48_000)
            #expect(raw.samples.count == 48_000 && matched.samples.count == 48_000)
            let gain = Float(pow(10, clip.matchGainDB / 20))
            #expect(zip(raw.samples, matched.samples).allSatisfy { abs($0 * gain - $1) < 0.001 })
            loudness.append(try #require(AudioAnalysis.metrics(matched.samples, sampleRate: 48_000).loudnessLUFS))
        }
        #expect(abs(loudness[0] - loudness[1]) < 0.1)
        #expect(abs(loudness[0] - session.levelMatch.target) < 0.1)
    }

    @Test func theSessionFileHoldsNoDeviceIDs() throws {
        let saved = try store.save(MicTestRecording(clips: [Self.clip("AirPods Pro", transport: .bluetooth)]), at: now)
        let data = try Data(contentsOf: saved.folder.appending(path: "session.json"))
        let found = keys(try JSONSerialization.jsonObject(with: data))
        #expect(found.allSatisfy { !$0.lowercased().hasSuffix("id") && !$0.lowercased().contains("address") })
        #expect(found.isSuperset(of: ["version", "recordedAt", "seconds", "simultaneous", "sampleRate", "clips"]))
        #expect(found.isSuperset(of: ["name", "transport", "nativeSampleRate", "file", "matchedFile", "metrics"]))
        #expect(found.isSuperset(of: ["lowDB", "midDB", "highDB", "sibilanceDB", "snrDB", "loudnessLUFS"]))
        // Dates are ISO 8601, like the rest of the command's JSON.
        #expect(String(bytes: data, encoding: .utf8)?.contains("\"recordedAt\" : \"2026-12-10T03:15:02Z\"") == true)
    }

    @Test func recordsThatSeparateTakesDiffer() throws {
        let together = try store.save(MicTestRecording(clips: [Self.clip("One"), Self.clip("Two")]), at: now)
        #expect(together.session?.simultaneous == true)
        let apart = try store.save(
            MicTestRecording(clips: [Self.clip("One"), Self.clip("AirPods", transport: .bluetooth, take: 2)]), at: now
        )
        #expect(apart.session?.simultaneous == false)
        #expect(apart.session?.clips.map(\.take) == [1, 2])
        let prompt = try String(contentsOf: apart.promptURL, encoding: .utf8)
        #expect(prompt.contains("separate takes"))
    }

    @Test func micsThatShareANameGetSeparateFiles() throws {
        let clips = [Self.clip("USB Audio"), Self.clip("USB Audio", amplitude: 0.3)]
        let saved = try store.save(MicTestRecording(clips: clips), at: now)
        #expect(saved.session?.clips.map(\.file) == ["USB Audio.wav", "USB Audio 2.wav"])
        #expect(try files(in: saved.folder).count == 6)
    }

    @Test func keepsTheMicsThatFailed() throws {
        let failure = MicTestFailure(name: "Lapel mic", reason: "It stopped sending audio.")
        let saved = try store.save(MicTestRecording(clips: [Self.clip("Shure MV7")], failures: [failure]), at: now)
        #expect(store.load(saved.name)?.session?.failures == [failure])
    }

    @Test func nothingRecordedSavesNothing() throws {
        #expect(throws: MicTestStore.SaveError.noClips) { try store.save(MicTestRecording(), at: now) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(store.list().isEmpty)
        #expect(store.load("latest") == nil)
    }

    @Test func listsNewestFirstAndLoadsByNameOrLatest() throws {
        let first = try store.save(MicTestRecording(clips: [Self.clip("One")]), at: now)
        let second = try store.save(MicTestRecording(clips: [Self.clip("Two")]), at: now.addingTimeInterval(3600))
        let sameSecond = try store.save(MicTestRecording(clips: [Self.clip("Three")]), at: now.addingTimeInterval(3600))
        #expect(sameSecond.name == "20261210T041502Z-2")
        #expect(store.list().map(\.name) == [sameSecond.name, second.name, first.name])
        #expect(store.load("latest") == sameSecond)
        #expect(store.load("LATEST") == sameSecond)
        #expect(store.load(first.name) == first)
        #expect(store.load(first.name)?.session?.clips.first?.name == "One")
        #expect(store.load("20200101T000000Z") == nil)
    }

    @Test func aNameIsOneFolderNeverAPath() throws {
        let saved = try store.save(MicTestRecording(clips: [Self.clip("One")]), at: now)
        let outside = folder.deletingLastPathComponent().appending(path: "outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: saved.folder.appending(path: "session.json"), to: outside.appending(path: "session.json")
        )
        #expect(store.load("../\(outside.lastPathComponent)") == nil)
        #expect(store.load(outside.path) == nil)
        #expect(store.load("..") == nil)
        #expect(store.load(".") == nil)
        #expect(store.load("") == nil)
        #expect(store.load("\(saved.name)/../\(saved.name)") == nil)
    }

    @Test func survivesACorruptSessionWithoutChangingIt() throws {
        let good = try store.save(MicTestRecording(clips: [Self.clip("One")]), at: now)
        let broken = try store.save(MicTestRecording(clips: [Self.clip("Two")]), at: now.addingTimeInterval(60))
        let file = broken.folder.appending(path: "session.json")
        let bad = Data("{\"version\": 1, \"clips\": [not json".utf8)
        try bad.write(to: file)
        let before = try files(in: broken.folder)
        let listed = store.list()
        // Still listed, and still in its place by the time in its folder's name.
        #expect(listed.map(\.name) == [broken.name, good.name])
        #expect(listed[0].session == nil && listed[1].session != nil)
        #expect(store.load(broken.name)?.session == nil)
        #expect(store.load("latest")?.name == broken.name)
        #expect(try Data(contentsOf: file) == bad)
        #expect(try files(in: broken.folder) == before)
        #expect(try files(in: folder).count == 2)
    }

    @Test func aSessionFromANewerVersionWithOtherFieldsIsUnreadableNotACrash() throws {
        let saved = try store.save(MicTestRecording(clips: [Self.clip("One")]), at: now)
        try Data("{\"version\": 9, \"takes\": []}".utf8).write(to: saved.folder.appending(path: "session.json"))
        #expect(store.list().map(\.session) == [nil])
    }

    @Test func ignoresFoldersAndFilesThatAreNotTests() throws {
        let saved = try store.save(MicTestRecording(clips: [Self.clip("One")]), at: now)
        let empty = folder.appending(path: "20270101T000000Z")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: folder.appending(path: "notes.txt"))
        #expect(store.list().map(\.name) == [saved.name])
        #expect(store.load("20270101T000000Z") == nil)
        #expect(store.load("notes.txt") == nil)
    }

    @Test func aRenamedFolderStillLoadsByItsNewName() throws {
        let saved = try store.save(MicTestRecording(clips: [Self.clip("One")]), at: now)
        try FileManager.default.moveItem(at: saved.folder, to: folder.appending(path: "Shure vs lapel"))
        #expect(store.list().map(\.name) == ["Shure vs lapel"])
        #expect(store.load("Shure vs lapel")?.session?.recordedAt == now)
    }

    @Test func listingGivesFullPathsAndNoIDs() throws {
        let saved = try store.save(MicTestRecording(clips: [Self.clip("Shure MV7"), Self.clip("Lapel mic")]), at: now)
        let listing = MicTestListing(saved)
        #expect(listing.session == saved.name && listing.folder == saved.folder.path && listing.readable)
        #expect(listing.prompt == saved.folder.appending(path: "ai-prompt.md").path)
        let paths = ["Shure MV7.wav", "Lapel mic.wav"].map { saved.folder.appending(path: $0).path }
        #expect(listing.clips?.map(\.file) == paths)
        #expect(listing.clips?[1].matchedFile == saved.folder.appending(path: "Lapel mic matched.wav").path)
        let json = try JSONSerialization.jsonObject(with: JSONOutput.encoder.encode([listing]))
        #expect(keys(json).allSatisfy { !$0.lowercased().hasSuffix("id") })
        #expect(keys(json).isSuperset(of: ["session", "folder", "readable", "clips", "metrics", "balance", "prompt"]))
    }

    @Test func listingAnUnreadableTestSaysSoAndNothingElse() throws {
        let saved = try store.save(MicTestRecording(clips: [Self.clip("One")]), at: now)
        try Data("nope".utf8).write(to: saved.folder.appending(path: "session.json"))
        let entry = try #require(store.load(saved.name))
        let json = try JSONSerialization.jsonObject(with: JSONOutput.encoder.encode(MicTestListing(entry)))
        #expect(keys(json) == ["session", "folder", "readable"])
        #expect((json as? [String: Any])?["readable"] as? Bool == false)
    }

    @Test func listingKeepsEditedFileNamesInsideTheFolder() throws {
        let saved = try store.save(MicTestRecording(clips: [Self.clip("One")]), at: now)
        let file = saved.folder.appending(path: "session.json")
        let text = try String(contentsOf: file, encoding: .utf8)
            .replacingOccurrences(of: "One.wav", with: "../../secret.wav")
        try Data(text.utf8).write(to: file)
        let listing = MicTestListing(try #require(store.load(saved.name)))
        #expect(listing.clips?.first?.file == saved.folder.appending(path: "secret.wav").path)
    }
}
