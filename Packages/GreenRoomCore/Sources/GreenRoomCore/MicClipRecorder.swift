import AVFoundation
import CoreAudio
import os

/// Records several microphones at the same moment, so every clip is the same performance.
/// Each mic is opened the way `InputTap` opens it: straight from Core Audio, without becoming
/// the Mac's default. The clips come back mono, at one sample rate, and the same length.
public enum MicClipRecorder {
    /// How long a mic gets to start sending audio. A Bluetooth headset takes several seconds
    /// to switch into call mode, and an iPhone has to wake.
    static let openSeconds = 4.0
    static let slowOpenSeconds = 12.0
    /// A headset's sample rate changes as it drops into call mode, so it gets a moment
    /// between its first audio and the rate being read.
    static let settleSeconds = 1.0
    /// Mics deliver audio in bursts, so the last one needs a little longer than the take to finish it.
    static let graceSeconds = 2.0

    /// Asks for microphone access if macOS hasn't asked yet. Without it Core Audio hands
    /// over silence instead of failing, which would save a test of nothing.
    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// Records one take from every device at once.
    /// - Parameters:
    ///   - seconds: how long each clip should be.
    ///   - take: the number the clips carry, so a test with several takes can tell them apart.
    ///   - onStart: called once every mic is sending audio. That is the moment to start talking.
    /// - Returns: the clips, and the mics that couldn't be recorded. Empty when the task is cancelled.
    public static func record(
        _ devices: [Device], seconds: Double, take: Int = 1, onStart: @Sendable () async -> Void = {}
    ) async -> MicTestRecording {
        let opened = devices.map { MicCapture($0) }
        var failures = zip(devices, opened).filter { $0.1 == nil }.map {
            MicTestFailure(name: $0.0.name, reason: "macOS wouldn't open it.")
        }
        let captures = opened.compactMap { $0 }
        defer { captures.forEach { $0.stop() } }
        let isSlow = devices.contains { !$0.isSafeToOpenUnasked }
        _ = await wait(upTo: isSlow ? slowOpenSeconds : openSeconds) { captures.allSatisfy(\.isDelivering) }
        // Asked once each, so a mic that wakes a moment late isn't both kept and reported.
        let delivering = captures.map(\.isDelivering)
        let live = zip(captures, delivering).filter(\.1).map(\.0)
        for (capture, isDelivering) in zip(captures, delivering) where !isDelivering {
            capture.stop()
            failures.append(MicTestFailure(name: capture.device.name, reason: "It opened but sent no audio."))
        }
        guard !live.isEmpty, !Task.isCancelled else { return MicTestRecording(failures: failures) }
        if isSlow { try? await Task.sleep(for: .seconds(settleSeconds)) }
        live.forEach { $0.begin(seconds: seconds + graceSeconds) }
        await onStart()
        _ = await wait(upTo: seconds + graceSeconds) { hasEnough(live, seconds: seconds) }
        live.forEach { $0.stop() }
        guard !Task.isCancelled else { return MicTestRecording() }
        return clips(live.map { $0.taken() }, seconds: seconds, take: take, failures: failures)
    }

    /// Checks every 50 ms, which is finer than anyone can hear in where a take begins or ends.
    static func wait(upTo seconds: Double, until isDone: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !isDone() {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// True once every mic holds the whole take, counted from the moment the last mic started.
    static func hasEnough(_ captures: [MicCapture], seconds: Double) -> Bool {
        let progress = captures.map(\.progress)
        let starts = progress.compactMap(\.first)
        guard starts.count == captures.count else { return false }
        let skips = MicClipMath.framesToSkip(starts: starts, sampleRates: progress.map(\.sampleRate))
        return progress.indices.allSatisfy { index in
            progress[index].frames >= skips[index] + Int(seconds * progress[index].sampleRate)
        }
    }

    /// Lines the mics up, keeps one channel of each, and converts them all to one rate.
    /// Each device runs on its own clock, so the clips line up to within a few milliseconds,
    /// not to the sample.
    static func clips(
        _ taken: [MicTaken], seconds: Double, take: Int, failures: [MicTestFailure]
    ) -> MicTestRecording {
        let started = taken.filter(\.hasAudio)
        let silent = taken.filter { !$0.hasAudio }.map {
            MicTestFailure(name: $0.name, reason: MicTestRecording.stalled)
        }
        let skips = MicClipMath.framesToSkip(
            starts: started.compactMap(\.first), sampleRates: started.map(\.sampleRate)
        )
        let rate = MicTestSession.commonSampleRate
        let clips = zip(started, skips).map { capture, skip in
            let wanted = Int(seconds * capture.sampleRate)
            let from = min(skip * capture.channels, capture.frames.count)
            let end = min((skip + wanted) * capture.channels, capture.frames.count)
            let kept = MicClipMath.loudestChannel(Array(capture.frames[from..<end]), channels: capture.channels)
            return MicClip(
                name: capture.name, transport: capture.transport, nativeSampleRate: capture.sampleRate,
                channels: capture.channels, channelUsed: kept.channel, take: take,
                samples: resample(kept.samples, from: capture.sampleRate, to: rate) ?? []
            )
        }
        return MicTestRecording.aligned(clips, wanted: Int(seconds * rate), failures: failures + silent)
    }

    /// Converts a mono clip to another sample rate. Nil when the converter can't be built or fails.
    static func resample(_ samples: [Float], from rate: Double, to target: Double) -> [Float]? {
        guard rate != target else { return samples }
        guard !samples.isEmpty, rate > 0, let input = monoFormat(rate), let output = monoFormat(target),
              let converter = AVAudioConverter(from: input, to: output),
              let source = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = source.floatChannelData?[0] else { return nil }
        // Room for the whole clip at the new rate and the converter's tail, so one pass drains it.
        let room = AVAudioFrameCount((Double(samples.count) * target / rate).rounded(.up)) + 4096
        guard let result = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: room) else { return nil }
        samples.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress { channel.update(from: base, count: samples.count) }
        }
        source.frameLength = AVAudioFrameCount(samples.count)
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let once = OneBuffer(source)
        var error: NSError?
        let status = converter.convert(to: result, error: &error) { _, inputStatus in
            let next = once.take()
            inputStatus.pointee = next == nil ? .endOfStream : .haveData
            return next
        }
        guard status != .error, error == nil, let converted = result.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: converted, count: Int(result.frameLength)))
    }

    static func monoFormat(_ sampleRate: Double) -> AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
    }
}

extension MicTestStore {
    /// Where the app and the `greenroom` command keep mic tests: next to the history file.
    public static var standard: MicTestStore {
        MicTestStore(folder: Storage.historyURL.deletingLastPathComponent().appending(path: "Mic Tests"))
    }
}

/// Hands the converter its one input buffer, then says there is no more.
private final class OneBuffer: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

/// What one mic recorded, as Core Audio delivered it: every channel, at the mic's own rate.
struct MicTaken: Sendable {
    var name: String
    var transport: Transport
    var sampleRate: Double
    var channels: Int
    /// When the first frame was captured, in nanoseconds on the Mac's clock.
    var first: UInt64?
    /// Frames of `channels` samples each.
    var frames: [Float]

    var hasAudio: Bool { first != nil && sampleRate > 0 && channels > 0 }
}

/// One open microphone. Core Audio calls in on its own real-time thread with each burst of
/// audio; everything that thread touches sits behind one lock.
final class MicCapture: @unchecked Sendable {
    struct State: Sendable {
        var isKeeping = false
        var callbacks = 0
        var channels = 0
        var sampleRate = 0.0
        var first: UInt64?
        var frames: [Float] = []
    }

    struct Progress: Sendable {
        var first: UInt64?
        var frames: Int
        var sampleRate: Double
    }

    let device: Device
    private let deviceID: AudioObjectID
    private let procID: AudioDeviceIOProcID
    private let state: OSAllocatedUnfairLock<State>
    private let isStopped = OSAllocatedUnfairLock(initialState: false)

    init?(_ device: Device) {
        guard device.kind == .microphone,
              let id = AudioHardware.deviceIDs().first(where: { AudioHardware.uid($0) == device.id }) else {
            return nil
        }
        let state = OSAllocatedUnfairLock(initialState: State())
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, id, nil) { _, input, time, _, _ in
            let nanos = Self.nanoseconds(time)
            state.withLockUnchecked { Self.append(input, at: nanos, to: &$0) }
        }
        guard status == noErr, let procID else { return nil }
        guard AudioDeviceStart(id, procID) == noErr else {
            AudioDeviceDestroyIOProcID(id, procID)
            return nil
        }
        self.device = device
        self.deviceID = id
        self.procID = procID
        self.state = state
    }

    /// True once the mic has sent anything at all.
    var isDelivering: Bool { state.withLock { $0.callbacks > 0 } }

    var progress: Progress {
        state.withLock { state in
            let frames = state.channels > 0 ? state.frames.count / state.channels : 0
            return Progress(first: state.first, frames: frames, sampleRate: state.sampleRate)
        }
    }

    /// Starts keeping audio. The room for it is set aside here, so the real-time thread
    /// never has to stop and ask for memory in the middle of the take.
    func begin(seconds: Double) {
        let rate = Self.sampleRate(deviceID)
        state.withLock { state in
            state.frames = []
            state.frames.reserveCapacity(Int(seconds * rate) * max(state.channels, 1))
            state.first = nil
            state.sampleRate = rate
            state.isKeeping = true
        }
    }

    /// Takes the recording out. Call after `stop()`.
    func taken() -> MicTaken {
        let (name, transport) = (device.name, device.transport)
        return state.withLock { state in
            defer { state.frames = [] }
            return MicTaken(
                name: name, transport: transport, sampleRate: state.sampleRate, channels: state.channels,
                first: state.first, frames: state.frames
            )
        }
    }

    func stop() {
        let wasStopped = isStopped.withLock { stopped in
            defer { stopped = true }
            return stopped
        }
        guard !wasStopped else { return }
        AudioDeviceStop(deviceID, procID)
        AudioDeviceDestroyIOProcID(deviceID, procID)
    }

    static func sampleRate(_ id: AudioObjectID) -> Double {
        var addr = AudioHardware.address(kAudioDevicePropertyNominalSampleRate)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate) == noErr ? rate : 0
    }

    /// When the buffer's first frame was captured.
    static func nanoseconds(_ time: UnsafePointer<AudioTimeStamp>) -> UInt64 {
        let stamp = time.pointee
        let host = stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : AudioGetCurrentHostTime()
        return AudioConvertHostTimeToNanos(host)
    }

    /// Core Audio hands IO procs 32-bit float samples, one buffer per stream, and a stream can
    /// carry several channels side by side. They're stored as frames of every channel, so the
    /// channel to keep can be chosen once the whole take is in.
    static func append(_ list: UnsafePointer<AudioBufferList>, at nanos: UInt64, to state: inout State) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        var channels = 0
        var frames = Int.max
        for buffer in buffers where buffer.mData != nil && buffer.mNumberChannels > 0 {
            let width = Int(buffer.mNumberChannels)
            channels += width
            frames = min(frames, Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * width))
        }
        guard channels > 0, frames > 0, frames != .max else { return }
        guard state.isKeeping else {
            state.callbacks += 1
            state.channels = channels
            return
        }
        // A device that changes its layout mid-take can't be lined up with what came before.
        guard state.channels == channels else { return }
        if state.first == nil { state.first = nanos }
        for frame in 0..<frames {
            for buffer in buffers where buffer.mNumberChannels > 0 {
                guard let data = buffer.mData else { continue }
                let samples = data.assumingMemoryBound(to: Float32.self)
                let width = Int(buffer.mNumberChannels)
                for channel in 0..<width { state.frames.append(samples[frame * width + channel]) }
            }
        }
    }
}
