import Foundation

/// The folder of saved mic tests. Each test is a folder of its own holding the clips,
/// `session.json`, and `ai-prompt.md`, so one test can be dragged into a chatbot whole.
public struct MicTestStore: Sendable {
    public static let sessionFile = "session.json"
    public static let promptFile = "ai-prompt.md"
    /// What `load` takes to mean the newest test.
    public static let latest = "latest"

    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// One saved test. `session` is nil when its `session.json` can't be read: the test is
    /// still listed, and its files are left exactly as they are.
    public struct Entry: Sendable, Equatable {
        public let name: String
        public let folder: URL
        public let session: MicTestSession?

        public var promptURL: URL { folder.appending(path: MicTestStore.promptFile) }
    }

    public enum SaveError: Error, Equatable {
        case noClips
    }

    /// Every saved test, newest first. Only reads.
    public func list() -> [Entry] {
        // Built from names, not the URLs macOS lists: it spells some folders another way
        // (/private/var for /var), and a listed test should equal the same test loaded by name.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let entries = names.filter { !$0.hasPrefix(".") }.compactMap { entry(at: folder.appending(path: $0)) }
        return entries.sorted { first, second in
            let (firstDate, secondDate) = (Self.date(of: first), Self.date(of: second))
            return firstDate == secondDate ? first.name > second.name : firstDate > secondDate
        }
    }

    /// The test in the folder with this name, or the newest one for `latest`. The name is one
    /// folder name, never a path, so nothing outside the store can be read through it.
    public func load(_ name: String) -> Entry? {
        if name.lowercased() == Self.latest { return list().first }
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else { return nil }
        return entry(at: folder.appending(path: name))
    }

    /// Measures the clips and writes a new test: each clip as recorded, its level-matched
    /// copy, the prompt, and last `session.json`, so a half-written test is never listed.
    public func save(_ recording: MicTestRecording, at date: Date = .now) throws -> Entry {
        guard !recording.clips.isEmpty else { throw SaveError.noClips }
        let rate = MicTestSession.commonSampleRate
        let metrics = recording.clips.map { AudioAnalysis.metrics($0.samples, sampleRate: rate) }
        let (match, gains) = LevelMatch.plan(metrics)
        let bases = MicTestFileNames.make(recording.clips.map(\.name))
        let target = try makeFolder(for: date)
        var clips: [MicTestSession.Clip] = []
        for (index, clip) in recording.clips.enumerated() {
            let file = bases[index] + ".wav"
            let matchedFile = bases[index] + MicTestFileNames.matchedSuffix + ".wav"
            let matched = LevelMatch.apply(gainDB: gains[index], to: clip.samples)
            try WAVFile(sampleRate: Int(rate), samples: clip.samples).encoded().write(to: target.appending(path: file))
            try WAVFile(sampleRate: Int(rate), samples: matched).encoded()
                .write(to: target.appending(path: matchedFile))
            clips.append(MicTestSession.Clip(
                name: clip.name, transport: clip.transport, nativeSampleRate: clip.nativeSampleRate,
                channels: clip.channels, channelUsed: clip.channelUsed, take: clip.take, file: file,
                matchedFile: matchedFile, matchGainDB: gains[index], metrics: metrics[index],
                balance: SpectralBalance.measure(clip.samples, sampleRate: rate)
            ))
        }
        let session = MicTestSession(
            version: MicTestSession.currentVersion, recordedAt: date,
            seconds: metrics.map(\.durationSeconds).max() ?? 0,
            simultaneous: Set(recording.clips.map(\.take)).count == 1, sampleRate: rate, levelMatch: match,
            clips: clips, failures: recording.failures
        )
        try Data(MicTestPrompt.text(session).utf8).write(to: target.appending(path: Self.promptFile))
        try JSONOutput.encoder.encode(session).write(to: target.appending(path: Self.sessionFile), options: .atomic)
        return Entry(name: target.lastPathComponent, folder: Self.directory(target), session: session)
    }

    /// A folder counts as a test once it has a `session.json`, readable or not.
    private func entry(at url: URL) -> Entry? {
        let file = url.appending(path: Self.sessionFile)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let session = (try? Data(contentsOf: file)).flatMap { try? decoder.decode(MicTestSession.self, from: $0) }
        return Entry(name: url.lastPathComponent, folder: Self.directory(url), session: session)
    }

    /// A listed folder's URL ends in a slash and a built one doesn't. One form, so entries compare equal.
    private static func directory(_ url: URL) -> URL {
        URL(fileURLWithPath: url.path, isDirectory: true)
    }

    /// Named for the moment of the test, in UTC so the names sort by time. Two tests in one
    /// second get a number.
    private func makeFolder(for date: Date) throws -> URL {
        let stamp = Self.stampFormatter.string(from: date)
        var target = folder.appending(path: stamp)
        var number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appending(path: "\(stamp)-\(number)")
            number += 1
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    /// When a test was made: what its session says, or what its folder's name says when the
    /// session can't be read.
    static func date(of entry: Entry) -> Date {
        entry.session?.recordedAt ?? stampFormatter.date(from: String(entry.name.prefix(16))) ?? .distantPast
    }

    static var stampFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }
}

/// A saved test the way `greenroom mic-test list --json` and `show --json` print it: the
/// session's own fields, with every file as a full path so an agent can open it.
public struct MicTestListing: Encodable, Sendable, Equatable {
    public struct Clip: Encodable, Sendable, Equatable {
        public var name: String
        public var transport: Transport
        public var nativeSampleRate: Double
        public var take: Int
        public var file: String
        public var matchedFile: String
        public var matchGainDB: Double
        public var metrics: AudioMetrics
        public var balance: SpectralBalance
    }

    /// The folder's name, which is what `mic-test show` takes.
    public var session: String
    public var folder: String
    /// False when `session.json` couldn't be read. The fields after it are then missing.
    public var readable: Bool
    public var recordedAt: Date?
    public var seconds: Double?
    public var simultaneous: Bool?
    public var sampleRate: Double?
    public var levelMatch: LevelMatch?
    public var prompt: String?
    public var clips: [Clip]?
    public var failures: [MicTestFailure]?

    public init(_ entry: MicTestStore.Entry) {
        session = entry.name
        folder = entry.folder.path
        readable = entry.session != nil
        guard let saved = entry.session else { return }
        recordedAt = saved.recordedAt
        seconds = saved.seconds
        simultaneous = saved.simultaneous
        sampleRate = saved.sampleRate
        levelMatch = saved.levelMatch
        prompt = entry.promptURL.path
        clips = saved.clips.map { clip in
            Clip(
                name: clip.name, transport: clip.transport, nativeSampleRate: clip.nativeSampleRate, take: clip.take,
                // Only the last part of a saved name is used, so an edited session.json can't point outside its folder.
                file: entry.folder.appending(path: (clip.file as NSString).lastPathComponent).path,
                matchedFile: entry.folder.appending(path: (clip.matchedFile as NSString).lastPathComponent).path,
                matchGainDB: clip.matchGainDB, metrics: clip.metrics, balance: clip.balance
            )
        }
        failures = saved.failures
    }
}
