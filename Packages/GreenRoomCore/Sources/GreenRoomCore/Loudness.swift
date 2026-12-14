import Foundation

/// Integrated loudness of a mono clip, the way ITU-R BS.1770 and EBU R 128 measure it: filter
/// the sound the way ears weigh it, then average the blocks loud enough to count. The clip is
/// measured as one channel, so the same voice played on both speakers reads 3 LU higher.
public enum Loudness {
    /// Nil when the clip is shorter than one 400 ms block, or all of it is below -70 LUFS.
    public static func integrated(_ samples: [Float], sampleRate: Double) -> Double? {
        // Blocks are 400 ms and overlap by three quarters, so each is four 100 ms steps.
        let step = Int(sampleRate * 0.1)
        guard step > 0, samples.count >= 4 * step else { return nil }
        let weighted = KWeighting(sampleRate: sampleRate).apply(samples.map(Double.init))
        let steps = stride(from: 0, to: weighted.count - step + 1, by: step).map { start in
            weighted[start..<start + step].reduce(0) { $0 + $1 * $1 }
        }
        let blocks = (0...(steps.count - 4)).map { steps[$0..<$0 + 4].reduce(0, +) / Double(4 * step) }
        let audible = blocks.filter { loudness(power: $0) > -70 }
        guard !audible.isEmpty else { return nil }
        // Pauses more than 10 LU under the rest don't count, so a take with silence around
        // the speech reads the same as the speech alone.
        let gate = loudness(power: AudioAnalysis.mean(audible)) - 10
        return loudness(power: AudioAnalysis.mean(audible.filter { loudness(power: $0) > gate }))
    }

    static func loudness(power: Double) -> Double {
        -0.691 + 10 * log10(power)
    }
}

/// BS.1770's two filters: a shelf that lifts the highs the way a head does, then a high-pass
/// that drops rumble. The standard gives coefficients for 48 kHz; these come from the same
/// filter designs, so other sample rates measure the same.
struct KWeighting {
    let shelf: Biquad
    let highPass: Biquad

    init(sampleRate: Double) {
        shelf = Self.shelf(sampleRate: sampleRate)
        highPass = Self.highPass(sampleRate: sampleRate)
    }

    func apply(_ samples: [Double]) -> [Double] {
        highPass.apply(shelf.apply(samples))
    }

    static func shelf(sampleRate: Double) -> Biquad {
        let gain = pow(10, 3.999843853973347 / 20)
        let band = pow(gain, 0.4996667741545416)
        let warped = tan(.pi * 1681.974450955533 / sampleRate)
        let damping = warped / 0.7071752369554196
        let squared = warped * warped
        let norm = 1 + damping + squared
        return Biquad(
            feedforward: [
                (gain + band * damping + squared) / norm, 2 * (squared - gain) / norm,
                (gain - band * damping + squared) / norm
            ],
            feedback: [2 * (squared - 1) / norm, (1 - damping + squared) / norm]
        )
    }

    static func highPass(sampleRate: Double) -> Biquad {
        let warped = tan(.pi * 38.13547087602444 / sampleRate)
        let damping = warped / 0.5003270373238773
        let squared = warped * warped
        let norm = 1 + damping + squared
        return Biquad(feedforward: [1, -2, 1], feedback: [2 * (squared - 1) / norm, (1 - damping + squared) / norm])
    }
}

/// A second-order filter. `feedforward` weighs this input and the two before it; `feedback`
/// weighs the two outputs before this one.
struct Biquad {
    let feedforward: [Double]
    let feedback: [Double]

    func apply(_ input: [Double]) -> [Double] {
        let (now, last, older) = (feedforward[0], feedforward[1], feedforward[2])
        let (lastOut, olderOut) = (feedback[0], feedback[1])
        var first = 0.0
        var second = 0.0
        return input.map { sample in
            let output = now * sample + first
            first = last * sample - lastOut * output + second
            second = older * sample - olderOut * output
            return output
        }
    }
}
