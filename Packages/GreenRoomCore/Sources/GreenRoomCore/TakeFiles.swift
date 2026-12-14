import Foundation

/// What can go wrong recording a take or reading one back. `message` is the line the person reads.
public enum TakeError: Error, Equatable, Sendable {
    case microphoneDenied
    case cameraDenied
    case noMicrophone
    case notFound(String)
    /// A kind of file macOS can't open, by its extension.
    case unreadableFormat(String)
    case unreadable(String)
    case recordingFailed(String)

    public var message: String {
        switch self {
        case .microphoneDenied:
            "Green Room needs microphone access to record a take. Allow it in System Settings › Privacy & Security."
        case .cameraDenied:
            "Green Room needs camera access to record a take. Allow it in System Settings › Privacy & Security."
        case .noMicrophone:
            "No microphone to record. Connect or pick one."
        case .notFound(let path):
            "There's no file at \(path)."
        case .unreadableFormat(let kind):
            "Green Room can't read .\(kind) files, because macOS can't. In OBS, set Settings › Output › "
                + "Recording Format to MP4 or MOV, or convert this one with File › Remux Recordings."
        case .unreadable(let name):
            "Green Room couldn't read \(name). It works with MP4 and MOV recordings."
        case .recordingFailed(let detail):
            "The take didn't record. \(detail)"
        }
    }
}

/// So `localizedDescription` is the same line, wherever the error is caught.
extension TakeError: LocalizedError {
    public var errorDescription: String? { message }
}

/// A recorded take: where it is, what recorded it, and how it came out.
public struct Take: Codable, Sendable, Equatable {
    /// The file's full path.
    public var file: String
    /// Nil for a file Green Room was only asked to judge.
    public var recorder: TakeSource?
    public var report: TakeReport?
    /// Why there's no report, when the file was recorded but couldn't be read back.
    public var evaluationError: String?

    public init(file: String, recorder: TakeSource?, report: TakeReport?, evaluationError: String? = nil) {
        self.file = file
        self.recorder = recorder
        self.report = report
        self.evaluationError = evaluationError
    }

    /// The take as the `greenroom` command prints it.
    public var text: String {
        var lines: [String] = []
        if let recorder { lines.append("Recorded with \(recorder.title): \(file)") }
        if let report { lines.append(report.text) }
        if let evaluationError { lines.append(evaluationError) }
        return lines.joined(separator: "\n")
    }
}

/// Where Green Room saves the takes it records itself, and how it reads any take back.
public enum TakeFiles {
    /// A folder the person can see, not one hidden in Library.
    public static var folder: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies/Green Room", isDirectory: true)
    }

    /// Named for when the take started, like "Take 2026-12-10 at 09.30.05.mov". Sorts by time in Finder.
    public static func name(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Take \(formatter.string(from: date)).mov"
    }

    /// Recording formats OBS offers that AVFoundation has no reader for.
    static let unreadableExtensions: Set<String> = ["mkv", "flv", "ts", "webm"]

    /// OBS often records MKV, which macOS can't open. Saying so by name beats a vague failure
    /// after trying.
    public static func readProblem(_ url: URL) -> TakeError? {
        let kind = url.pathExtension.lowercased()
        return unreadableExtensions.contains(kind) ? .unreadableFormat(kind) : nil
    }

    /// A camera's first moments are dark while its exposure settles, so they aren't judged.
    static let settleSeconds = 1.5
    static let mostFrames = 10

    /// When to look at the picture: about one frame a second, ten at most, spread over the take.
    public static func frameTimes(duration: Double) -> [Double] {
        guard duration.isFinite, duration > 0 else { return [] }
        let start = min(settleSeconds, duration / 4)
        let count = min(mostFrames, max(1, Int(duration - start)))
        let step = (duration - start) / Double(count)
        return (0..<count).map { start + (Double($0) + 0.5) * step }
    }
}

/// Folds a recording's channels down to one as it is read, a buffer at a time. A mic on one
/// input of a two-input interface leaves the other channel empty, and averaging the two would
/// read the voice 6 dB low, so channels with nothing on them are left out of the average.
public struct MonoMix: Sendable {
    /// Each frame's channels added together.
    private var sums: [Float] = []
    /// Sum of squares of each channel, to tell which ones carry sound.
    private var energy: [Double] = []
    /// A channel 40 dB under the loudest counts as empty.
    static let emptyRatio = 0.0001

    public init() {}

    /// `interleaved` holds one sample for each channel, frame after frame.
    public mutating func append(_ interleaved: [Float], channels: Int) {
        guard channels > 0 else { return }
        if energy.count < channels { energy += Array(repeating: 0, count: channels - energy.count) }
        let frames = interleaved.count / channels
        sums.reserveCapacity(sums.count + frames)
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels {
                let sample = interleaved[frame * channels + channel]
                guard sample.isFinite else { continue }
                sum += sample
                energy[channel] += Double(sample) * Double(sample)
            }
            sums.append(sum)
        }
    }

    /// The average of the channels that carry sound.
    public var samples: [Float] {
        let loudest = energy.max() ?? 0
        let live = energy.filter { $0 > loudest * Self.emptyRatio }.count
        guard live > 1 else { return sums }
        return sums.map { $0 / Float(live) }
    }
}
