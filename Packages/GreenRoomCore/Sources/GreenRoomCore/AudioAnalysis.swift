import Foundation

/// Measures a mono clip. Samples are floats where 1 is full scale, as Core Audio delivers them.
public enum AudioAnalysis {
    /// Noise floor and speech level are read from windows this long.
    static let windowSeconds = 0.05
    /// At or above this, a sample counts as clipped.
    static let clipLevel: Float = 0.999

    public static func metrics(_ samples: [Float], sampleRate: Double) -> AudioMetrics {
        // A dropped buffer can leave NaN behind, and one would poison every sum.
        let samples = samples.allSatisfy(\.isFinite) ? samples : samples.map { $0.isFinite ? $0 : 0 }
        guard !samples.isEmpty, sampleRate > 0 else { return silence(sampleRate: sampleRate) }
        var sum = 0.0
        var peak: Float = 0
        var clipped = 0
        for sample in samples {
            sum += Double(sample) * Double(sample)
            peak = max(peak, abs(sample))
            if abs(sample) >= clipLevel { clipped += 1 }
        }
        let windows = windowPowers(samples, length: max(1, Int(sampleRate * windowSeconds))).sorted()
        let noise = decibels(power: mean(windows.prefix(max(1, windows.count / 10))))
        let speech = decibels(power: mean(windows.suffix(max(1, (windows.count + 1) / 2))))
        return AudioMetrics(
            sampleRate: sampleRate, durationSeconds: Double(samples.count) / sampleRate,
            rmsDBFS: decibels(power: sum / Double(samples.count)), peakDBFS: decibels(Double(peak)),
            truePeakDBFS: decibels(Double(truePeak(samples, samplePeak: peak))), clippedSamples: clipped,
            noiseFloorDBFS: noise, speechDBFS: speech, snrDB: speech - noise,
            loudnessLUFS: Loudness.integrated(samples, sampleRate: sampleRate)
        )
    }

    /// dBFS of an amplitude, where 1 is full scale. Never below `AudioMetrics.silenceDBFS`.
    public static func decibels(_ amplitude: Double) -> Double {
        amplitude > 0 ? max(AudioMetrics.silenceDBFS, 20 * log10(amplitude)) : AudioMetrics.silenceDBFS
    }

    /// dBFS of a mean square.
    public static func decibels(power: Double) -> Double {
        power > 0 ? max(AudioMetrics.silenceDBFS, 10 * log10(power)) : AudioMetrics.silenceDBFS
    }

    static func silence(sampleRate: Double) -> AudioMetrics {
        let quiet = AudioMetrics.silenceDBFS
        return AudioMetrics(
            sampleRate: sampleRate, durationSeconds: 0, rmsDBFS: quiet, peakDBFS: quiet, truePeakDBFS: quiet,
            clippedSamples: 0, noiseFloorDBFS: quiet, speechDBFS: quiet, snrDB: 0, loudnessLUFS: nil
        )
    }

    /// Mean square of each whole window. A short tail is left out, because a few samples would
    /// read as a quieter or louder moment than the clip really has.
    static func windowPowers(_ samples: [Float], length: Int) -> [Double] {
        stride(from: 0, to: samples.count, by: length).compactMap { start in
            let end = min(start + length, samples.count)
            guard end - start == length || start == 0 else { return nil }
            var sum = 0.0
            for index in start..<end { sum += Double(samples[index]) * Double(samples[index]) }
            return sum / Double(end - start)
        }
    }

    static func mean<Values: Collection>(_ values: Values) -> Double where Values.Element == Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    /// The loudest point on or between samples. A converter rebuilds the wave between samples,
    /// so a clip can overshoot full scale even when no sample does. Oversampled four times with
    /// a 12-tap windowed sinc, as ITU-R BS.1770 describes.
    static func truePeak(_ samples: [Float], samplePeak: Float) -> Float {
        guard samples.count > 1 else { return samplePeak }
        var peak = samplePeak
        // Only the neighbors of loud samples can overshoot the sample peak. Skipping the rest
        // keeps a long take fast.
        let loud = samplePeak / 2
        for index in 0..<(samples.count - 1) where max(abs(samples[index]), abs(samples[index + 1])) >= loud {
            for kernel in interpolationKernels {
                var value: Float = 0
                for tap in 0..<kernel.count {
                    let position = index + tap - 5
                    if position >= 0, position < samples.count { value += samples[position] * kernel[tap] }
                }
                peak = max(peak, abs(value))
            }
        }
        return peak
    }

    /// One kernel for each point a quarter, a half, and three quarters of the way to the next
    /// sample. Tap 0 weighs the sample five before, tap 11 the sample six after.
    static let interpolationKernels: [[Float]] = (1...3).map { phase in
        (-5...6).map { tap in
            let distance = Double(tap) - Double(phase) / 4
            let window = 0.5 + 0.5 * cos(.pi * distance / 6)
            return Float(sin(.pi * distance) / (.pi * distance) * window)
        }
    }
}
