import Foundation

/// One mic's part of a test, ready to measure and save: mono, at `MicTestSession.commonSampleRate`.
/// It carries the mic's name and never its device ID, so nothing saved from it can identify hardware.
public struct MicClip: Sendable, Equatable {
    public var name: String
    public var transport: Transport
    /// The rate the mic ran at before the clip was converted. A Bluetooth headset in call
    /// mode runs at 16 or 24 kHz, and no conversion brings back what it never captured.
    public var nativeSampleRate: Double
    /// How many channels the mic delivered, and which one was kept (1 is the first).
    public var channels: Int
    public var channelUsed: Int
    /// Clips with the same take number recorded at the same moment.
    public var take: Int
    public var samples: [Float]

    public init(
        name: String, transport: Transport, nativeSampleRate: Double, channels: Int = 1, channelUsed: Int = 1,
        take: Int = 1, samples: [Float]
    ) {
        self.name = name
        self.transport = transport
        self.nativeSampleRate = nativeSampleRate
        self.channels = channels
        self.channelUsed = channelUsed
        self.take = take
        self.samples = samples
    }
}

/// A mic the test meant to record and couldn't, with why in plain words.
public struct MicTestFailure: Codable, Sendable, Equatable {
    public var name: String
    public var reason: String

    public init(name: String, reason: String) {
        self.name = name
        self.reason = reason
    }
}

/// What a recording run produced: the clips that worked and the mics that didn't.
public struct MicTestRecording: Sendable, Equatable {
    public var clips: [MicClip]
    public var failures: [MicTestFailure]

    public init(clips: [MicClip] = [], failures: [MicTestFailure] = []) {
        self.clips = clips
        self.failures = failures
    }

    static let stalled = "It stopped sending audio partway through."
    static let silent = "It sent only silence. Check its mute switch and gain, and that microphone access "
        + "is allowed in System Settings › Privacy & Security."

    /// One take's clips cut to the same length. `wanted` is the length asked for, in samples.
    /// A mic that fell far short becomes a failure instead of shortening the rest. So does one
    /// that sent nothing but zeros: a muted mic and a mic macOS is withholding both look like
    /// that, and even the quietest room isn't exactly zero, so there is nothing in it to compare.
    public static func aligned(_ clips: [MicClip], wanted: Int, failures: [MicTestFailure] = []) -> MicTestRecording {
        var recording = MicTestRecording(failures: failures)
        let heard = clips.filter { clip in clip.samples.isEmpty || clip.samples.contains { $0 != 0 } }
        for clip in clips where !clip.samples.isEmpty && clip.samples.allSatisfy({ $0 == 0 }) {
            recording.failures.append(MicTestFailure(name: clip.name, reason: silent))
        }
        let cut = MicClipMath.commonLength(heard.map(\.samples.count), wanted: wanted)
        for (clip, isKept) in zip(heard, cut.kept) {
            if isKept {
                var trimmed = clip
                trimmed.samples = Array(clip.samples.prefix(cut.length))
                recording.clips.append(trimmed)
            } else {
                recording.failures.append(MicTestFailure(name: clip.name, reason: stalled))
            }
        }
        return recording
    }

    /// Several takes as one test. Every clip is cut to the shortest, so no mic gets more
    /// words than another.
    public static func joining(_ takes: [MicTestRecording]) -> MicTestRecording {
        let clips = takes.flatMap(\.clips)
        let length = clips.map(\.samples.count).min() ?? 0
        return MicTestRecording(
            clips: clips.map { clip in
                var trimmed = clip
                trimmed.samples = Array(clip.samples.prefix(length))
                return trimmed
            },
            failures: takes.flatMap(\.failures)
        )
    }
}

/// The arithmetic between what Core Audio delivers and a clip: which channel to keep, where
/// each mic's recording lines up with the others, and how long the clips can all be.
public enum MicClipMath {
    /// Reduces interleaved channels to one by keeping the loudest channel whole. Averaging
    /// the channels would be wrong twice over: a mic array's capsules sit apart, so their sum
    /// cancels some pitches and hollows out the voice, and an audio interface often carries
    /// the mic on one input with nothing on the rest, so an average halves it and adds their noise.
    /// - Returns: the kept channel's samples and its number, where 1 is the first channel.
    public static func loudestChannel(_ interleaved: [Float], channels: Int) -> (samples: [Float], channel: Int) {
        guard channels > 1 else { return (interleaved, 1) }
        let frames = interleaved.count / channels
        var energy = [Double](repeating: 0, count: channels)
        for frame in 0..<frames {
            for channel in 0..<channels {
                let sample = interleaved[frame * channels + channel]
                if sample.isFinite { energy[channel] += Double(sample) * Double(sample) }
            }
        }
        // The first channel wins a tie, so a mic that sends the same signal twice keeps channel 1.
        let kept = energy.indices.max { energy[$0] < energy[$1] || (energy[$0] == energy[$1] && $0 > $1) } ?? 0
        return ((0..<frames).map { interleaved[$0 * channels + kept] }, kept + 1)
    }

    /// How many frames to drop from the start of each mic's recording so they all begin at the
    /// same moment: the moment the last mic to start delivered its first sample.
    /// - Parameters:
    ///   - starts: when each mic's first kept sample was captured, in nanoseconds on one clock.
    ///   - sampleRates: each mic's own rate, in the same order.
    public static func framesToSkip(starts: [UInt64], sampleRates: [Double]) -> [Int] {
        guard let latest = starts.max() else { return [] }
        return zip(starts, sampleRates).map { start, rate in
            Int((Double(latest - start) / 1_000_000_000 * rate).rounded())
        }
    }

    /// The length every clip of a take is cut to. Nil for a clip means it's left out: a mic
    /// that delivered less than half of what was asked for was unplugged or stalled, and
    /// cutting the others down to match it would throw away good recordings.
    /// - Returns: the shared length, and whether each clip is kept.
    public static func commonLength(_ counts: [Int], wanted: Int) -> (length: Int, kept: [Bool]) {
        let kept = counts.map { $0 > 0 && $0 >= wanted / 2 }
        let lengths = zip(counts, kept).filter(\.1).map(\.0)
        return (min(lengths.min() ?? 0, wanted), kept)
    }
}
