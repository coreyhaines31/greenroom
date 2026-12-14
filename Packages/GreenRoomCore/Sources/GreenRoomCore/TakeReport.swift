import Foundation

/// Which recorder made a take.
public enum TakeSource: String, Codable, Sendable {
    case obs
    case greenRoom = "greenroom"

    public var title: String {
        self == .obs ? "OBS" : "Green Room"
    }
}

/// How the picture of a take measures up, averaged over the frames that were looked at.
/// Plain numbers, so scoring doesn't depend on how the frames were read.
public struct TakeVideoMetrics: Codable, Sendable, Equatable {
    /// How many frames were looked at.
    public var frames: Int
    /// Average brightness of the whole frame, 0 to 1.
    public var brightness: Double
    /// Average brightness inside the largest face, over the frames that had one.
    public var faceBrightness: Double?
    public var framesWithFace: Int

    public init(frames: Int, brightness: Double, faceBrightness: Double?, framesWithFace: Int) {
        self.frames = frames
        self.brightness = brightness
        self.faceBrightness = faceBrightness
        self.framesWithFace = framesWithFace
    }

    /// Averages what each sampled frame measured. `face` is nil for a frame with no face in it.
    /// Nil when no frame could be read.
    public static func average(_ frames: [(brightness: Double, face: Double?)]) -> TakeVideoMetrics? {
        guard !frames.isEmpty else { return nil }
        let faces = frames.compactMap(\.face)
        return TakeVideoMetrics(
            frames: frames.count, brightness: rounded(frames.reduce(0) { $0 + $1.brightness } / Double(frames.count)),
            faceBrightness: faces.isEmpty ? nil : rounded(faces.reduce(0, +) / Double(faces.count)),
            framesWithFace: faces.count
        )
    }

    /// Three places, which is finer than a camera's noise.
    static func rounded(_ value: Double) -> Double {
        (value * 1000).rounded() / 1000
    }
}

/// One thing wrong with a take, and what to do about it.
public struct TakeIssue: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case noAudio, silent, clipping, truePeakOver, tooLoud, tooQuiet, noisy, lowSNR
        case darkPicture, blownOutPicture, darkFace, noFace
    }

    public let kind: Kind
    public let message: String
    /// How much this takes off the score.
    public let points: Int
}

/// A recorded take, judged: the measurements, a score from 0 to 100, and what to fix.
/// A take with nothing to fix scores 100.
public struct TakeReport: Codable, Sendable, Equatable {
    public var score: Int
    public var issues: [TakeIssue]
    /// Nil when the file has no audio track.
    public var audio: AudioMetrics?
    /// Nil when the file has no video track.
    public var video: TakeVideoMetrics?

    // Audio limits come from published delivery rules for recorded speech:
    // - ACX audio submission requirements (Audible): peaks no higher than -3 dB, level between
    //   -23 and -18 dB RMS, noise floor no higher than -60 dB RMS.
    //   https://help.acx.com/s/article/what-are-the-acx-audio-submission-requirements
    // - EBU R 128: true peak no higher than -1 dBTP. https://tech.ebu.ch/docs/r/r128.pdf
    // - WCAG 2.2 success criterion 1.4.7: background sound at least 20 dB under the speech.
    //   https://www.w3.org/WAI/WCAG22/Understanding/low-or-no-background-audio.html

    /// ACX's peak limit. The Audacity manual suggests aiming for -6 while recording, which leaves room under it.
    static let peakLimitDBFS = -3.0
    /// EBU R 128's limit for peaks between samples.
    static let truePeakLimitDBTP = -1.0
    /// ACX's noise limit. Strict for an untreated room, where -50 to -55 is common.
    static let noiseFloorLimitDBFS = -60.0
    /// WCAG's gap between speech and whatever is behind it.
    static let minimumSNRDB = 20.0
    /// 7 dB under the quietest level ACX accepts. A raw take can be turned up, but the room comes
    /// up with it, so this far down the gain is better fixed at the mic. The margin is Green Room's own.
    static let quietSpeechDBFS = -30.0

    // Picture limits match the live advice in `Framing`, so a take is judged like the preview.
    static let blackPicture = 0.04
    static let darkPicture = 0.15
    static let darkFace = 0.2
    static let backlitFace = 0.3
    static let backlitGap = 0.15
    /// An average this high means most of the frame is at or near white. Green Room's own number.
    static let blownOutPicture = 0.85

    public static func evaluate(audio: AudioMetrics?, video: TakeVideoMetrics?) -> TakeReport {
        let issues = audioIssues(audio) + videoIssues(video)
        return TakeReport(
            score: max(0, 100 - issues.reduce(0) { $0 + $1.points }), issues: issues, audio: audio, video: video
        )
    }

    static func audioIssues(_ audio: AudioMetrics?) -> [TakeIssue] {
        guard let audio else {
            return [TakeIssue(
                kind: .noAudio, message: "No audio track. Check that the recording includes your mic.", points: 50
            )]
        }
        // Even the loudest half is quieter than what counts as noise, so there's no voice to judge.
        guard audio.speechDBFS >= noiseFloorLimitDBFS else {
            return [TakeIssue(
                kind: .silent, message: "The audio is silent. Check the mic's mute switch and which mic is selected.",
                points: 50
            )]
        }
        return [peakIssue(audio), levelIssue(audio), noiseIssue(audio), contrastIssue(audio)].compactMap { $0 }
    }

    /// One issue about the top of the range, worst first: each of these already implies the next.
    static func peakIssue(_ audio: AudioMetrics) -> TakeIssue? {
        if audio.clippedSamples > 0 {
            return TakeIssue(kind: .clipping, message: "Peaks clip at 0 dBFS. Lower the mic's gain.", points: 30)
        }
        if audio.truePeakDBFS > truePeakLimitDBTP {
            return TakeIssue(
                kind: .truePeakOver,
                message: "Peaks reach \(tenths(audio.truePeakDBFS)) dBTP between samples, over the "
                    + "\(whole(truePeakLimitDBTP)) dBTP limit. Lower the mic's gain a little.",
                points: 10
            )
        }
        if audio.peakDBFS > peakLimitDBFS {
            return TakeIssue(
                kind: .tooLoud,
                message: "Peaks reach \(tenths(audio.peakDBFS)) dBFS. Lower the mic's gain so they stay under "
                    + "\(whole(peakLimitDBFS)).",
                points: 10
            )
        }
        return nil
    }

    static func levelIssue(_ audio: AudioMetrics) -> TakeIssue? {
        guard audio.speechDBFS < quietSpeechDBFS else { return nil }
        return TakeIssue(
            kind: .tooQuiet,
            message: "Your voice averages \(whole(audio.speechDBFS)) dBFS, which is quiet. "
                + "Raise the mic's gain or move closer.",
            points: 15
        )
    }

    /// Costs more the further over the limit it is: a room at -58 is not a room at -40.
    static func noiseIssue(_ audio: AudioMetrics) -> TakeIssue? {
        guard audio.noiseFloorDBFS > noiseFloorLimitDBFS else { return nil }
        return TakeIssue(
            kind: .noisy,
            message: "Noise floor is \(whole(audio.noiseFloorDBFS)) dBFS. That's room noise: "
                + "turn off fans or move the mic closer.",
            points: min(25, 5 + Int((audio.noiseFloorDBFS - noiseFloorLimitDBFS).rounded()))
        )
    }

    static func contrastIssue(_ audio: AudioMetrics) -> TakeIssue? {
        guard audio.snrDB < minimumSNRDB else { return nil }
        return TakeIssue(
            kind: .lowSNR,
            message: "Your voice is only \(whole(audio.snrDB)) dB above the background. "
                + "Move the mic closer or quiet the room.",
            points: 20
        )
    }

    /// With a face, the face is what's judged; without one, the whole frame is.
    static func videoIssues(_ video: TakeVideoMetrics?) -> [TakeIssue] {
        guard let video, video.frames > 0 else { return [] }
        if video.brightness < blackPicture {
            return [TakeIssue(
                kind: .darkPicture, message: "The picture is almost black. Is the lens covered or the shutter closed?",
                points: 40
            )]
        }
        var issues: [TakeIssue] = []
        if video.brightness > blownOutPicture {
            issues.append(TakeIssue(
                kind: .blownOutPicture,
                message: "The picture is blown out. Lower the camera's exposure or dim the light.", points: 20
            ))
        }
        guard video.framesWithFace > 0 else {
            let dark = video.brightness < darkPicture
            issues.append(TakeIssue(
                kind: dark ? .darkPicture : .noFace,
                message: dark ? "The picture is dark. Add a light in front of you."
                    : "No face in the picture. Check the framing.",
                points: dark ? 20 : 10
            ))
            return issues
        }
        if let face = video.faceBrightness, face < backlitFace, video.brightness - face > backlitGap {
            issues.append(TakeIssue(
                kind: .darkFace, message: "You're backlit, so your face is dark. Face the window or a lamp instead.",
                points: 15
            ))
        } else if let face = video.faceBrightness, face < darkFace {
            issues.append(TakeIssue(
                kind: .darkFace, message: "Your face is dark. Add a light in front of you.", points: 15
            ))
        }
        return issues
    }

    /// The report as the `greenroom` command prints it: the score, what to fix, then the numbers.
    public var text: String {
        var lines = ["Score: \(score) out of 100"]
        lines += issues.isEmpty ? ["Nothing to fix."] : issues.map { "! \($0.message)" }
        if let audio {
            let loudness = audio.loudnessLUFS.map { ", loudness \(Self.tenths($0)) LUFS" } ?? ""
            lines.append(
                "Sound: voice \(Self.whole(audio.speechDBFS)) dBFS, peaks \(Self.tenths(audio.peakDBFS)) dBFS, "
                    + "noise floor \(Self.whole(audio.noiseFloorDBFS)) dBFS\(loudness)"
            )
        }
        if let video, video.frames > 0 {
            let face = video.faceBrightness.map { ", face \(Self.whole($0 * 100))%" } ?? ", no face found"
            lines.append("Picture: brightness \(Self.whole(video.brightness * 100))%\(face)")
        }
        return lines.joined(separator: "\n")
    }

    static func whole(_ value: Double) -> String {
        "\(Int(value.rounded()))"
    }

    static func tenths(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}
