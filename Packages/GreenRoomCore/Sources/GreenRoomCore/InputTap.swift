import CoreAudio
import os

/// Reads one microphone's level straight from Core Audio, without making it the default.
/// Each tap opens the device (and turns on the mic indicator); stop it when the check ends.
public final class InputTap: @unchecked Sendable {
    public struct Sample: Sendable {
        public let level: Float
        public let hasSignal: Bool
    }

    private let deviceID: AudioObjectID
    private let procID: AudioDeviceIOProcID
    private let peak: OSAllocatedUnfairLock<Sample?>

    public init?(_ device: Device) {
        guard device.kind == .microphone,
              let id = AudioHardware.deviceIDs().first(where: { AudioHardware.uid($0) == device.id }) else {
            return nil
        }
        let peak = OSAllocatedUnfairLock<Sample?>(initialState: nil)
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, id, nil) { _, input, _, _, _ in
            guard let sample = Self.sample(input) else { return }
            peak.withLock {
                $0 = Sample(level: max($0?.level ?? 0, sample.level),
                            hasSignal: ($0?.hasSignal ?? false) || sample.hasSignal)
            }
        }
        guard status == noErr, let procID else { return nil }
        guard AudioDeviceStart(id, procID) == noErr else {
            AudioDeviceDestroyIOProcID(id, procID)
            return nil
        }
        self.deviceID = id
        self.procID = procID
        self.peak = peak
    }

    /// The loudest moment since the last read: 0 is silence (-60 dB or quieter), 1 is full scale.
    public func read() -> Float {
        readSample() ?? 0
    }

    /// Nil means no callback arrived, which is different from audio frames containing silence.
    public func readSample() -> Float? {
        readInputSample()?.level
    }

    /// Preserves a signal below the meter's -60 dB floor, so a quiet room isn't a failed mic.
    public func readInputSample() -> Sample? {
        peak.withLock { peak in
            defer { peak = nil }
            return peak
        }
    }

    public func stop() {
        AudioDeviceStop(deviceID, procID)
        AudioDeviceDestroyIOProcID(deviceID, procID)
    }

    /// Core Audio hands IO procs 32-bit float samples, one buffer per stream.
    static func level(_ list: UnsafePointer<AudioBufferList>) -> Float {
        sample(list)?.level ?? 0
    }

    static func sample(_ list: UnsafePointer<AudioBufferList>) -> Sample? {
        var sum: Float = 0
        var total: Float = 0
        var hasSignal = false
        for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)) {
            guard let data = buffer.mData else { continue }
            let samples = data.assumingMemoryBound(to: Float32.self)
            let length = Int(buffer.mDataByteSize) / MemoryLayout<Float32>.size
            for index in 0..<length where samples[index].isFinite {
                sum += samples[index] * samples[index]
                total += 1
                hasSignal = hasSignal || samples[index] != 0
            }
        }
        guard total > 0 else { return nil }
        let decibels = 20 * log10(max((sum / total).squareRoot(), 0.000_001))
        return Sample(level: min(1, max(0, (decibels + 60) / 60)), hasSignal: hasSignal)
    }
}
