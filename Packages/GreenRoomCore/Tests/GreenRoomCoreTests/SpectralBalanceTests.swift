import Foundation
@testable import GreenRoomCore
import Testing

struct SpectralBalanceTests {
    func tone(_ frequency: Double, amplitude: Double = 0.5, rate: Double = 48_000) -> [Float] {
        AudioAnalysisTests.sine(frequency, amplitude: amplitude, seconds: 1, rate: rate)
    }

    func mix(_ first: [Float], _ second: [Float]) -> [Float] {
        zip(first, second).map { $0 + $1 }
    }

    @Test func transformPutsAToneInItsOwnBin() {
        let frame = (0..<64).map { cos(2 * .pi * 5 * Double($0) / 64) }
        let power = FourierTransform(length: 64).power(frame)
        #expect(power.count == 33)
        // A cosine of size 1 over 64 samples has a size of 32 in its bin.
        #expect(abs(power[5] - 1024) < 1e-6)
        #expect(power.enumerated().allSatisfy { $0.offset == 5 || $0.element < 1e-9 })
    }

    @Test func transformKeepsAllTheEnergy() {
        // Parseval: the sound's energy equals its spectrum's. The spectrum here is one half, so
        // the bins between the first and the last count twice.
        let frame = (0..<256).map { sin(Double($0) * 0.37) + 0.3 * cos(Double($0) * 1.91) + 0.1 }
        let power = FourierTransform(length: 256).power(frame)
        let spectrum = power[0] + power[128] + 2 * power[1..<128].reduce(0, +)
        let energy = frame.reduce(0) { $0 + $1 * $1 }
        #expect(abs(spectrum / 256 - energy) < 1e-6 * energy)
    }

    @Test func aLowToneIsAllLow() {
        let balance = SpectralBalance.measure(tone(100), sampleRate: 48_000)
        #expect(balance.lowDB > -0.1)
        #expect(balance.midDB < -40 && balance.highDB < -40 && balance.sibilanceDB < -40)
    }

    @Test func aMidToneIsAllMid() {
        let balance = SpectralBalance.measure(tone(1000), sampleRate: 48_000)
        #expect(balance.midDB > -0.1)
        #expect(balance.lowDB < -40 && balance.highDB < -40 && balance.sibilanceDB < -40)
    }

    @Test func anEssIsHighAndSibilant() {
        let balance = SpectralBalance.measure(tone(6500), sampleRate: 48_000)
        #expect(balance.highDB > -0.1 && balance.sibilanceDB > -0.1)
        #expect(balance.lowDB < -40 && balance.midDB < -40)
    }

    @Test func airAboveTheSibilanceBandIsHighOnly() {
        let balance = SpectralBalance.measure(tone(12_000), sampleRate: 48_000)
        #expect(balance.highDB > -0.1)
        #expect(balance.sibilanceDB < -40)
    }

    @Test func bandEdgesFallWhereTheNamesSay() {
        #expect(SpectralBalance.measure(tone(200), sampleRate: 48_000).lowDB > -0.1)
        #expect(SpectralBalance.measure(tone(300), sampleRate: 48_000).midDB > -0.1)
        #expect(SpectralBalance.measure(tone(3500), sampleRate: 48_000).midDB > -0.1)
        #expect(SpectralBalance.measure(tone(4500), sampleRate: 48_000).highDB > -0.1)
        #expect(SpectralBalance.measure(tone(4500), sampleRate: 48_000).sibilanceDB < -40)
    }

    @Test func theLouderBandWinsAMix() {
        // The 1 kHz tone is ten times the size of the others, so 20 dB above each of them.
        let sound = mix(mix(tone(1000, amplitude: 0.5), tone(100, amplitude: 0.05)), tone(7000, amplitude: 0.05))
        let balance = SpectralBalance.measure(sound, sampleRate: 48_000)
        #expect(balance.midDB > balance.lowDB && balance.midDB > balance.highDB)
        #expect(abs(balance.midDB - balance.lowDB - 20) < 0.5)
        #expect(abs(balance.midDB - balance.highDB - 20) < 0.5)
        #expect(abs(balance.highDB - balance.sibilanceDB) < 0.1)
    }

    @Test func aBoomyMicReadsLowerThanAThinOne() {
        let voice = tone(1000, amplitude: 0.2)
        let boomy = SpectralBalance.measure(mix(voice, tone(120, amplitude: 0.3)), sampleRate: 48_000)
        let thin = SpectralBalance.measure(mix(voice, tone(120, amplitude: 0.02)), sampleRate: 48_000)
        #expect(boomy.lowDB > thin.lowDB + 15)
        #expect(boomy.lowDB > boomy.midDB && thin.lowDB < thin.midDB)
    }

    @Test func bandsAreInHertzWhateverTheSampleRate() {
        let balance = SpectralBalance.measure(tone(6500, rate: 16_000), sampleRate: 16_000)
        #expect(balance.highDB > -0.1 && balance.sibilanceDB > -0.1)
        #expect(SpectralBalance.measure(tone(1000, rate: 44_100), sampleRate: 44_100).midDB > -0.1)
    }

    @Test func aSteadyOffsetIsNotBass() {
        // Some mics sit a little off zero. That isn't sound, so it mustn't count as low end.
        let offset = tone(1000, amplitude: 0.01).map { $0 + 0.5 }
        let balance = SpectralBalance.measure(offset, sampleRate: 48_000)
        #expect(balance.midDB > -0.1)
        #expect(balance.lowDB < -40)
    }

    @Test func describesTheVoiceAndNotThePauses() {
        // Two seconds of voice, then a second and a half of quiet hiss. Measured over the whole
        // take the hiss would read -41 dB. Measured over the louder half, it isn't there at all.
        let voice = tone(1000, amplitude: 0.3) + tone(1000, amplitude: 0.3)
        let hiss = tone(8000, amplitude: 0.003) + tone(8000, amplitude: 0.003).prefix(24_000)
        let balance = SpectralBalance.measure(voice + hiss, sampleRate: 48_000)
        #expect(balance.midDB > -0.1)
        #expect(balance.highDB < -60)
    }

    @Test func aClipShorterThanOneFrameStillMeasures() {
        let short = Array(tone(1000).prefix(1000))
        #expect(SpectralBalance.measure(short, sampleRate: 48_000).midDB > -0.5)
    }

    @Test func silenceAndEmptyClipsStayEncodable() throws {
        let quiet = AudioMetrics.silenceDBFS
        let empty = SpectralBalance.measure([], sampleRate: 48_000)
        #expect(empty == SpectralBalance(lowDB: quiet, midDB: quiet, highDB: quiet, sibilanceDB: quiet))
        let silent = SpectralBalance.measure(Array(repeating: 0, count: 48_000), sampleRate: 48_000)
        #expect(silent == empty)
        var broken = tone(1000)
        broken[10] = .nan
        #expect(SpectralBalance.measure(broken, sampleRate: 48_000).midDB > -0.1)
        // JSON has no infinity, so a silent clip must not produce one.
        _ = try JSONEncoder().encode(silent)
    }
}
