import Foundation

/// How one mono clip measures up: level, peaks, clipping, and room noise. Take evaluation and
/// the mic test both report these, so the numbers mean the same thing in each.
/// Levels are in dBFS (0 is full scale) and never go below `silenceDBFS`, so they always encode as JSON.
public struct AudioMetrics: Codable, Sendable, Equatable {
    public static let silenceDBFS = -120.0

    public var sampleRate: Double
    public var durationSeconds: Double
    /// RMS of the whole clip.
    public var rmsDBFS: Double
    /// The loudest single sample.
    public var peakDBFS: Double
    /// The loudest point between samples, estimated by oversampling four times.
    public var truePeakDBFS: Double
    /// Samples at or within 0.1% of full scale.
    public var clippedSamples: Int
    /// RMS of the quietest tenth of 50 ms windows: the room and the mic's own hiss.
    public var noiseFloorDBFS: Double
    /// RMS of the loudest half of 50 ms windows: the voice, without the pauses.
    public var speechDBFS: Double
    /// `speechDBFS - noiseFloorDBFS`.
    public var snrDB: Double
    /// Integrated loudness (ITU-R BS.1770 K-weighting and gating). Nil when the clip is too
    /// short or too quiet to gate.
    public var loudnessLUFS: Double?

    public init(
        sampleRate: Double, durationSeconds: Double, rmsDBFS: Double, peakDBFS: Double, truePeakDBFS: Double,
        clippedSamples: Int, noiseFloorDBFS: Double, speechDBFS: Double, snrDB: Double, loudnessLUFS: Double?
    ) {
        self.sampleRate = sampleRate
        self.durationSeconds = durationSeconds
        self.rmsDBFS = rmsDBFS
        self.peakDBFS = peakDBFS
        self.truePeakDBFS = truePeakDBFS
        self.clippedSamples = clippedSamples
        self.noiseFloorDBFS = noiseFloorDBFS
        self.speechDBFS = speechDBFS
        self.snrDB = snrDB
        self.loudnessLUFS = loudnessLUFS
    }
}
