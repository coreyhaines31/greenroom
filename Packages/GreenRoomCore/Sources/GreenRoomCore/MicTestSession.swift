import Foundation

/// One mic test as it's saved in `session.json`: when it was recorded, how, and what each mic's
/// clip measured. The folder is meant to be handed to a chatbot, so it names mics the way you
/// do and holds no device IDs.
public struct MicTestSession: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    /// Every clip is converted to this rate, so no clip sounds different only because of its file.
    public static let commonSampleRate = 48_000.0
    /// Long enough for a couple of sentences, short enough to repeat for each Bluetooth mic.
    public static let defaultSeconds = 10
    public static let secondsAllowed = 3...120

    public var version: Int
    public var recordedAt: Date
    /// How long each clip is.
    public var seconds: Double
    /// True when every mic recorded at the same moment, so the clips are one performance.
    /// False when at least one mic had a take of its own and the phrase was said again.
    public var simultaneous: Bool
    public var sampleRate: Double
    public var levelMatch: LevelMatch
    public var clips: [Clip]
    /// Mics the test meant to record and couldn't.
    public var failures: [MicTestFailure]

    public struct Clip: Codable, Sendable, Equatable {
        /// The name you gave the mic, or the one macOS gives it.
        public var name: String
        public var transport: Transport
        /// The rate the mic ran at before its clip was converted to the session's rate.
        public var nativeSampleRate: Double
        /// How many channels the mic delivered, and which one the clip keeps (1 is the first).
        public var channels: Int
        public var channelUsed: Int
        /// Clips with the same take number recorded at the same moment.
        public var take: Int
        /// The clip as recorded, and the copy with `matchGainDB` applied. File names in the session's folder.
        public var file: String
        public var matchedFile: String
        public var matchGainDB: Double
        /// Measured on the clip as recorded.
        public var metrics: AudioMetrics
        public var balance: SpectralBalance
    }
}

/// How the level-matched copies were made. A louder clip usually sounds better, so each clip
/// gets one fixed gain that brings every mic's speech to the same level before they're compared.
public struct LevelMatch: Codable, Sendable, Equatable {
    public enum Measure: String, Codable, Sendable {
        /// Integrated loudness in LUFS, the closest number to how loud a voice sounds.
        case loudness
        /// `AudioMetrics.speechDBFS`, used when a clip is too short or quiet for a loudness reading.
        case speech
    }

    public var measure: Measure
    /// The level every matched clip was brought to: LUFS for loudness, dBFS for speech.
    public var target: Double

    public init(measure: Measure, target: Double) {
        self.measure = measure
        self.target = target
    }

    /// -19 LUFS is the usual loudness for a mono voice recording (it plays as loud as -16 in stereo).
    static let loudnessTarget = -19.0
    /// A speech level of -20 dBFS lands near the same loudness.
    static let speechTarget = -20.0
    /// No matched clip peaks above this, so none of them clips. The decibel under full scale
    /// is room for the peaks a player rebuilds between samples.
    static let peakCeilingDBFS = -1.0
    /// A clip whose speech is under this is a dead or muted mic. It's left as it is, because
    /// raising it by 60 dB would only turn its hiss into a roar.
    static let silentDBFS = -70.0

    /// The gain for each clip, in dB, in the order given. The target drops for every clip
    /// together when one of them would clip, so the clips still match each other.
    public static func plan(_ metrics: [AudioMetrics]) -> (match: LevelMatch, gainsDB: [Double]) {
        let audible = metrics.filter { $0.speechDBFS > silentDBFS }
        let measure: Measure = audible.allSatisfy { $0.loudnessLUFS != nil } ? .loudness : .speech
        func level(_ clip: AudioMetrics) -> Double {
            measure == .loudness ? clip.loudnessLUFS ?? clip.speechDBFS : clip.speechDBFS
        }
        var target = measure == .loudness ? loudnessTarget : speechTarget
        for clip in audible {
            target = min(target, level(clip) + peakCeilingDBFS - clip.truePeakDBFS)
        }
        let gains = metrics.map { $0.speechDBFS > silentDBFS ? target - level($0) : 0 }
        return (LevelMatch(measure: measure, target: target), gains)
    }

    public static func apply(gainDB: Double, to samples: [Float]) -> [Float] {
        let factor = Float(pow(10, gainDB / 20))
        return samples.map { $0 * factor }
    }
}

/// File names for the clips, made from the mics' names so the files explain themselves in a
/// chat window. Two mics with the same name get a number, and no name can leave the folder.
public enum MicTestFileNames {
    public static let matchedSuffix = " matched"

    /// The base name for each mic, in order. The clip is `<base>.wav` and its level-matched
    /// copy is `<base> matched.wav`.
    public static func make(_ names: [String]) -> [String] {
        var used: Set<String> = []
        return names.map { name in
            let base = safe(name)
            var candidate = base
            var number = 2
            // Compared without case, because the Mac's disk treats "MIC.wav" and "mic.wav" as one file.
            // The matched copy's name is checked too: mics named "Desk" and "Desk matched" would collide.
            while used.contains(candidate.lowercased()) || used.contains((candidate + matchedSuffix).lowercased()) {
                candidate = "\(base) \(number)"
                number += 1
            }
            used.insert(candidate.lowercased())
            used.insert((candidate + matchedSuffix).lowercased())
            return candidate
        }
    }

    /// Letters, digits, spaces, dashes, and underscores pass. Everything else, like the slash
    /// in "Scarlett 2i2 1/2", becomes a dash, so a name is always one plain file name.
    static func safe(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let mapped = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        let collapsed = mapped.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let trimmed = String(collapsed.prefix(60)).trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
        return trimmed.isEmpty ? "Mic" : trimmed
    }
}
