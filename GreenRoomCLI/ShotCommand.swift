import AVFoundation
import Foundation
import GreenRoomCore

/// `greenroom shot`: opens the camera for a moment, measures one frame, and says how the
/// picture looks, so an agent can change a light and look again. Nothing is kept.
enum ShotCommand {
    static func run(_ arguments: [String], json: Bool, camera: Device?) async {
        let shot = await ShotCamera.open(camera)
        let measurement = await shot.measure()
        shot.stop()
        guard let measurement else {
            fail("\(shot.name) didn't send a picture. Check that it's on and no other app has it to itself.")
        }
        if json {
            printJSON(ShotOutput(camera: shot.name, measurement: measurement))
        } else {
            print(shot.name)
            measurement.lines.forEach { print("  \($0)") }
        }
    }
}

/// The measurement's fields at the top level, with the camera's name beside them.
struct ShotOutput: Encodable {
    let camera: String
    let measurement: ShotMeasurement

    enum CodingKeys: String, CodingKey {
        case camera
    }

    func encode(to encoder: Encoder) throws {
        try measurement.encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(camera, forKey: .camera)
    }
}

/// The camera, open for as long as a command needs frames from it. Each frame asked for is
/// measured as it arrives and dropped.
final class ShotCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// One request for a measurement, waiting for a frame that's new enough.
    private struct Waiting {
        let id: Int
        let notBefore: Date
        let continuation: CheckedContinuation<ShotMeasurement?, Never>
    }

    let name: String
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.greenroomformac.shot")
    private let orientation: PictureOrientation
    private let lock = NSLock()
    private var waiting: Waiting?
    private var requests = 0
    private var firstFrame: Date?

    private init(name: String) {
        self.name = name
        // The same turn and mirror as the app's Record Preview, so a camera mounted sideways
        // is read upright and left and right mean what they do there.
        let defaults = UserDefaults(suiteName: Storage.defaultsDomain)
        orientation = PictureOrientation(
            quarterTurns: defaults?.integer(forKey: "previewTurns") ?? 0,
            mirrored: defaults?.object(forKey: "previewMirrored") as? Bool ?? true
        )
    }

    /// Opens the camera, or ends the command with what to fix.
    static func open(_ camera: Device?) async -> ShotCamera {
        guard let camera, let capture = Cameras.captureDevice(for: camera) else {
            fail("No camera connected.")
        }
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            fail("Camera access is off. Allow your terminal app in System Settings › Privacy & Security › Camera.")
        }
        guard let input = try? AVCaptureDeviceInput(device: capture) else {
            fail("Couldn't open \(camera.name). Another app may have it to itself.")
        }
        let shot = ShotCamera(name: camera.name)
        guard shot.start(input) else { fail("Couldn't read pictures from \(camera.name).") }
        return shot
    }

    private func start(_ input: AVCaptureDeviceInput) -> Bool {
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        // Small frames are plenty to find a face and judge light, the same as the app uses.
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(output) else { return false }
        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        // `startRunning` blocks until the camera is up.
        queue.async { [self] in session.startRunning() }
        return true
    }

    func stop() {
        queue.sync { session.stopRunning() }
    }

    /// A frame from at least `delay` seconds from now, once the camera's exposure has had
    /// time to settle after starting. Nil when the camera sends nothing.
    func measure(after delay: TimeInterval = 0) async -> ShotMeasurement? {
        await withCheckedContinuation { continuation in
            let id = lock.withLock {
                requests += 1
                waiting = Waiting(
                    id: requests, notBefore: Date.now.addingTimeInterval(delay), continuation: continuation
                )
                return requests
            }
            // A camera that never sends a frame shouldn't leave the command waiting forever.
            let patience = delay + ShotAnalyzer.warmUp + 5
            queue.asyncAfter(deadline: .now() + patience) { [self] in finish(id, nil) }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        let now = Date.now
        let due: Int? = lock.withLock {
            let first = firstFrame ?? now
            firstFrame = first
            guard let waiting, now.timeIntervalSince(first) >= ShotAnalyzer.warmUp, now >= waiting.notBefore else {
                return nil
            }
            return waiting.id
        }
        guard let due, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        finish(due, ShotAnalyzer.measure(pixels, orientation: orientation))
    }

    private func finish(_ id: Int, _ measurement: ShotMeasurement?) {
        let continuation = lock.withLock { () -> CheckedContinuation<ShotMeasurement?, Never>? in
            guard let current = waiting, current.id == id else { return nil }
            waiting = nil
            return current.continuation
        }
        continuation?.resume(returning: measurement)
    }
}
