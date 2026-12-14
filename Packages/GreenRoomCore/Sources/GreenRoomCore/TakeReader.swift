import AVFoundation
import Foundation

/// Reads a recorded take back from its file: the sound as one channel of samples, and a few
/// frames of the picture. Works on anything AVFoundation opens, which leaves out OBS's MKV.
public enum TakeReader {
    /// Sound past this isn't measured. Ten minutes says how a take sounds, and an hour of
    /// samples in memory would not fit comfortably.
    static let mostSeconds = 600.0

    public static func evaluate(_ url: URL) async throws -> TakeReport {
        guard FileManager.default.fileExists(atPath: url.path) else { throw TakeError.notFound(url.path) }
        if let problem = TakeFiles.readProblem(url) { throw problem }
        let asset = AVURLAsset(url: url)
        do {
            let audio = try await audioMetrics(asset)
            let video = try await videoMetrics(asset)
            guard audio != nil || video != nil else { throw TakeError.unreadable(url.lastPathComponent) }
            return TakeReport.evaluate(audio: audio, video: video)
        } catch let error as TakeError {
            throw error
        } catch {
            throw TakeError.unreadable(url.lastPathComponent)
        }
    }

    /// The take with its report, or with the reason there isn't one. The recording exists
    /// either way, so this never throws.
    public static func take(_ url: URL, recorder: TakeSource?) async -> Take {
        do {
            return Take(file: url.path, recorder: recorder, report: try await evaluate(url))
        } catch {
            return Take(file: url.path, recorder: recorder, report: nil, evaluationError: error.localizedDescription)
        }
    }

    /// Nil when the file has no audio track.
    static func audioMetrics(_ asset: AVURLAsset) async throws -> AudioMetrics? {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        // Decoded to 32-bit floats at the file's own sample rate and channel count.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw TakeError.unreadable(asset.url.lastPathComponent) }
        reader.add(output)
        guard reader.startReading() else { throw TakeError.unreadable(asset.url.lastPathComponent) }
        var mix = MonoMix()
        var rate = 0.0
        var frames = 0
        while let buffer = output.copyNextSampleBuffer() {
            guard let format = CMSampleBufferGetFormatDescription(buffer),
                  let layout = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  let samples = samples(buffer) else { continue }
            let channels = max(1, Int(layout.mChannelsPerFrame))
            rate = layout.mSampleRate
            mix.append(samples, channels: channels)
            frames += samples.count / channels
            if Double(frames) >= rate * mostSeconds {
                reader.cancelReading()
                break
            }
        }
        guard reader.status != .failed else { throw TakeError.unreadable(asset.url.lastPathComponent) }
        return AudioAnalysis.metrics(mix.samples, sampleRate: rate)
    }

    /// One buffer's samples, every channel's side by side.
    static func samples(_ buffer: CMSampleBuffer) -> [Float]? {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return nil }
        var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size)
        let status = samples.withUnsafeMutableBytes { bytes -> OSStatus in
            guard let start = bytes.baseAddress else { return kCMBlockBufferNoErr }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: start)
        }
        return status == kCMBlockBufferNoErr ? samples : nil
    }

    /// Nil when the file has no video track, or none of its frames could be read.
    static func videoMetrics(_ asset: AVURLAsset) async throws -> TakeVideoMetrics? {
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else { return nil }
        let duration = try await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        // Upright, as the person saw it, so faces are found. Small is plenty to judge light.
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        // Any frame within a second will do, which lets it decode from the nearest keyframe.
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        var frames: [(brightness: Double, face: Double?)] = []
        for seconds in TakeFiles.frameTimes(duration: duration) {
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            guard let image = try? await generator.image(at: time).image else { continue }
            let shot = ShotAnalyzer.measure(image)
            frames.append((shot.brightness, shot.faceCount > 0 ? shot.faceBrightness : nil))
        }
        return TakeVideoMetrics.average(frames)
    }
}
