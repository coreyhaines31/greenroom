import AVFoundation
import Foundation

/// Records a take when OBS isn't doing it: the camera and the mic, or the mic alone, into a
/// movie in `TakeFiles.folder`. It has its own capture session, so it works from the
/// `greenroom` command and next to the app's preview. Nothing is recorded until `start`.
public final class TakeRecorder: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    private let microphone: Device?
    private let camera: Device?
    private let session = AVCaptureSession()
    private let output = AVCaptureMovieFileOutput()
    /// `startRunning` blocks, so the session is set up, started, and stopped on its own queue.
    private let queue = DispatchQueue(label: "com.greenroomformac.take")
    private let lock = NSLock()
    /// Whoever is waiting for the recording to start or to finish.
    private var waiting: CheckedContinuation<Void, any Error>?
    /// How the recording ended, once it has.
    private var ended: Result<Void, any Error>?

    /// - Parameters:
    ///   - microphone: the mic to record. Nil records the Mac's default input.
    ///   - camera: the camera to record. Nil records sound only.
    public init(microphone: Device?, camera: Device?) {
        self.microphone = microphone
        self.camera = camera
        super.init()
    }

    /// Asks for access if macOS hasn't asked yet, then records. Returns the file once frames
    /// are really being written, so a take timed from here is as long as it says.
    @discardableResult
    public func start(at date: Date = .now) async throws -> URL {
        guard await Self.allowed(.audio) else { throw TakeError.microphoneDenied }
        if camera != nil {
            guard await Self.allowed(.video) else { throw TakeError.cameraDenied }
        }
        let url = TakeFiles.folder.appendingPathComponent(TakeFiles.name(date))
        do {
            try FileManager.default.createDirectory(at: TakeFiles.folder, withIntermediateDirectories: true)
        } catch {
            throw TakeError.recordingFailed("Green Room couldn't create \(TakeFiles.folder.path).")
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            lock.withLock { waiting = continuation }
            queue.async { self.begin(url) }
        }
        return url
    }

    /// Stops and returns once the file is complete on disk.
    public func stop() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let already: Result<Void, any Error>? = lock.withLock {
                if ended == nil { waiting = continuation }
                return ended
            }
            if let already {
                continuation.resume(with: already)
                return
            }
            queue.async {
                if self.output.isRecording {
                    self.output.stopRecording()
                } else {
                    self.finish(.failure(TakeError.recordingFailed("Nothing was recording.")))
                }
            }
        }
    }

    private func begin(_ url: URL) {
        session.beginConfiguration()
        do {
            try configure()
        } catch {
            session.commitConfiguration()
            return finish(.failure(error))
        }
        session.commitConfiguration()
        guard !output.connections.isEmpty else {
            return finish(.failure(TakeError.recordingFailed("macOS couldn't set up the recording.")))
        }
        session.startRunning()
        output.startRecording(to: url, recordingDelegate: self)
    }

    private func configure() throws {
        // On macOS an audio capture device's ID is its Core Audio UID, which is what `Device.id` holds.
        let chosen = microphone.flatMap { AVCaptureDevice(uniqueID: $0.id) } ?? AVCaptureDevice.default(for: .audio)
        guard let chosen, let sound = try? AVCaptureDeviceInput(device: chosen), session.canAddInput(sound) else {
            throw TakeError.noMicrophone
        }
        session.addInput(sound)
        if let camera {
            guard let device = Cameras.captureDevice(for: camera),
                  let picture = try? AVCaptureDeviceInput(device: device), session.canAddInput(picture) else {
                throw TakeError.recordingFailed("\(camera.name) couldn't be opened.")
            }
            session.addInput(picture)
        }
        guard session.canAddOutput(output) else {
            throw TakeError.recordingFailed("macOS couldn't set up the recording.")
        }
        session.addOutput(output)
    }

    public func fileOutput(
        _ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]
    ) {
        let starter: CheckedContinuation<Void, any Error>? = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        starter?.resume()
    }

    /// Called for every recording, whether it was stopped, failed part way, or never started.
    public func fileOutput(
        _ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection], error: (any Error)?
    ) {
        if let error, !Self.fileIsComplete(error) {
            finish(.failure(TakeError.recordingFailed(error.localizedDescription)))
        } else {
            finish(.success(()))
        }
        queue.async { self.session.stopRunning() }
    }

    private func finish(_ result: Result<Void, any Error>) {
        let waiter: CheckedContinuation<Void, any Error>? = lock.withLock {
            ended = result
            defer { waiting = nil }
            return waiting
        }
        waiter?.resume(with: result)
    }

    /// macOS reports some endings as errors though the file is whole, such as a full disk.
    static func fileIsComplete(_ error: any Error) -> Bool {
        (error as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
    }

    static func allowed(_ media: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: media)
        default: return false
        }
    }
}
