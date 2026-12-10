import Foundation

/// Where a clip's energy sits: each band's share of the whole, in dB (0 would be all of it).
/// Two mics that hear the same voice differ here when one is boomy, thin, dull, or harsh.
/// Never below `AudioMetrics.silenceDBFS`, so it always encodes as JSON.
public struct SpectralBalance: Codable, Sendable, Equatable {
    /// Below 250 Hz: chest, warmth, rumble, and the boom of a mic held close.
    public var lowDB: Double
    /// 250 Hz to 4 kHz: the body of the voice and most of what makes words clear.
    public var midDB: Double
    /// Above 4 kHz: consonants, air, and hiss.
    public var highDB: Double
    /// 5 to 9 kHz, part of the highs: where "s" sounds turn harsh.
    public var sibilanceDB: Double

    public init(lowDB: Double, midDB: Double, highDB: Double, sibilanceDB: Double) {
        self.lowDB = lowDB
        self.midDB = midDB
        self.highDB = highDB
        self.sibilanceDB = sibilanceDB
    }

    /// Anything under this is rumble no voice makes, and a mic's DC offset would swamp the rest.
    static let floorHz = 20.0
    static let lowEdgeHz = 250.0
    static let highEdgeHz = 4000.0
    static let sibilanceHz = 5000.0...9000.0
    /// 4096 samples is 85 ms at 48 kHz, which tells bands 12 Hz apart.
    static let frameLength = 4096

    /// Measures the louder half of the clip, the same half `AudioMetrics.speechDBFS` reads, so
    /// the balance describes the voice and not the pauses between words.
    public static func measure(_ samples: [Float], sampleRate: Double) -> SpectralBalance {
        let frames = frameEnergies(samples, sampleRate: sampleRate).sorted { $0.whole > $1.whole }
        var sum = BandEnergy()
        for frame in frames.prefix((frames.count + 1) / 2) {
            sum.low += frame.low
            sum.mid += frame.mid
            sum.high += frame.high
            sum.sibilance += frame.sibilance
        }
        func share(_ band: Double) -> Double {
            sum.whole > 0 ? AudioAnalysis.decibels(power: band / sum.whole) : AudioMetrics.silenceDBFS
        }
        return SpectralBalance(
            lowDB: share(sum.low), midDB: share(sum.mid), highDB: share(sum.high), sibilanceDB: share(sum.sibilance)
        )
    }

    struct BandEnergy {
        var low = 0.0
        var mid = 0.0
        var high = 0.0
        var sibilance = 0.0
        /// Low, mid, and high meet edge to edge, so together they are everything above the floor.
        var whole: Double { low + mid + high }
    }

    /// The energy in each band of every frame. Frames overlap by half and are faded in and out
    /// (a Hann window), so a sound cut off by a frame's edge doesn't smear across the bands.
    static func frameEnergies(_ samples: [Float], sampleRate: Double) -> [BandEnergy] {
        guard !samples.isEmpty, sampleRate > 0 else { return [] }
        let length = frameLength
        let transform = FourierTransform(length: length)
        let window = (0..<length).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(length)) }
        // A clip shorter than one frame is measured as one frame with silence after it.
        let last = max(0, samples.count - length)
        let starts = Array(stride(from: 0, through: last, by: length / 2))
        return starts.map { start in
            let frame = (0..<length).map { index -> Double in
                let position = start + index
                guard position < samples.count, samples[position].isFinite else { return 0 }
                return Double(samples[position]) * window[index]
            }
            var energy = BandEnergy()
            for (bin, power) in transform.power(frame).enumerated() {
                let frequency = Double(bin) * sampleRate / Double(length)
                guard frequency >= floorHz else { continue }
                if frequency < lowEdgeHz {
                    energy.low += power
                } else if frequency < highEdgeHz {
                    energy.mid += power
                } else {
                    energy.high += power
                }
                if sibilanceHz.contains(frequency) { energy.sibilance += power }
            }
            return energy
        }
    }
}

/// A fast Fourier transform for one frame length, which must be a power of two. It splits a
/// stretch of sound into how much of each frequency it holds.
struct FourierTransform {
    let length: Int
    /// Where each sample goes before the passes start: its index with the bits reversed.
    private let reversed: [Int]
    private let cosines: [Double]
    private let sines: [Double]

    init(length: Int) {
        precondition(length > 1 && length & (length - 1) == 0, "The frame length must be a power of two.")
        self.length = length
        let bits = length.trailingZeroBitCount
        reversed = (0..<length).map { index in
            (0..<bits).reduce(0) { $0 | ((index >> $1) & 1) << (bits - 1 - $1) }
        }
        cosines = (0..<length / 2).map { cos(2 * .pi * Double($0) / Double(length)) }
        sines = (0..<length / 2).map { sin(2 * .pi * Double($0) / Double(length)) }
    }

    /// The squared size of each frequency from 0 up to half the sample rate. Bin `k` is the
    /// frequency `k * sampleRate / length`.
    func power(_ frame: [Double]) -> [Double] {
        precondition(frame.count == length)
        var real = reversed.map { frame[$0] }
        var imaginary = [Double](repeating: 0, count: length)
        // Each pass joins pairs of half-size transforms into ones twice as long.
        var half = 1
        while half < length {
            let step = length / (2 * half)
            for start in stride(from: 0, to: length, by: 2 * half) {
                for offset in 0..<half {
                    let (upper, lower) = (start + offset, start + offset + half)
                    let (cosine, sine) = (cosines[offset * step], sines[offset * step])
                    let turnedReal = real[lower] * cosine + imaginary[lower] * sine
                    let turnedImaginary = imaginary[lower] * cosine - real[lower] * sine
                    real[lower] = real[upper] - turnedReal
                    imaginary[lower] = imaginary[upper] - turnedImaginary
                    real[upper] += turnedReal
                    imaginary[upper] += turnedImaginary
                }
            }
            half *= 2
        }
        return (0...length / 2).map { real[$0] * real[$0] + imaginary[$0] * imaginary[$0] }
    }
}
