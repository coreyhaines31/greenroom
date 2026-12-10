import AVFoundation
import GreenRoomCore
import ImageIO

/// Looks at about one camera frame a second for faces and light, on the camera's own queue,
/// and reports one line of advice. The measuring itself is `ShotAnalyzer` in Core, which the
/// `greenroom` command shares. Frames are read and dropped; nothing is kept.
final class FrameAnalyzer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// One measured frame and when it was taken, so light tuning can wait for a frame newer
    /// than its last change.
    struct Reading: Sendable {
        let measurement: ShotMeasurement
        let time: Date
    }

    private let onAdvice: @Sendable (String?) -> Void
    private var last = Date.distantPast
    /// The first second or so after the camera starts is dark while exposure settles.
    private var startedAt = Date.distantPast
    static let warmUp = ShotAnalyzer.warmUp
    /// Analysis runs on its own queue so it never holds up starting or stopping the camera.
    let queue = DispatchQueue(label: "com.greenroomformac.framing", qos: .utility)
    private let lock = NSLock()
    private var shown = PictureOrientation()
    private var newest: Reading?

    /// The last frame measured since the camera started.
    var latest: Reading? { lock.withLock { newest } }

    /// How the picture is shown, so faces are found upright and left and right match the preview.
    var orientation: PictureOrientation {
        get { lock.withLock { shown } }
        set { lock.withLock { shown = newValue } }
    }

    /// Call when the camera starts, on `queue`.
    func reset() {
        startedAt = .now
        last = .now
        lock.withLock { newest = nil }
    }

    init(onAdvice: @escaping @Sendable (String?) -> Void) {
        self.onAdvice = onAdvice
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        guard Date.now.timeIntervalSince(startedAt) >= Self.warmUp, Date.now.timeIntervalSince(last) >= 1,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        last = .now
        let measurement = ShotAnalyzer.measure(pixels, orientation: orientation)
        lock.withLock { newest = Reading(measurement: measurement, time: .now) }
        onAdvice(measurement.advice)
    }

    /// The turn that makes the camera's frame upright. `.right` means turn it a quarter clockwise.
    static func vision(_ orientation: PictureOrientation) -> CGImagePropertyOrientation {
        ShotAnalyzer.vision(orientation)
    }

    /// Average of the luma plane, sampled on a grid. `rect` is normalized with its origin at
    /// the bottom left, as Vision reports faces.
    static func brightness(_ pixels: CVPixelBuffer, in rect: CGRect?) -> Double {
        ShotAnalyzer.brightness(pixels, in: rect)
    }
}
