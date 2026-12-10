import AVFoundation
import GreenRoomCore
import Observation

/// The live checks in the panel. They only run while the panel is open, so the camera
/// light and the mic indicator are never on in the background.
@MainActor
@Observable
final class Checks {
    let camera = CameraSession()
    let meter = MicMeter()
    let tone = TestTone()
    let playback = PlaybackTest()
    let inputs = InputMeters()
    let micTest = MicTest()
    private(set) var cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
    private(set) var micAccess = AVCaptureDevice.authorizationStatus(for: .audio)
    @ObservationIgnored private let monitor: DeviceMonitor
    @ObservationIgnored private var isRunning = false

    init(monitor: DeviceMonitor) {
        self.monitor = monitor
    }

    func start() {
        isRunning = true
        Task {
            if cameraAccess == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
            }
            if micAccess == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                micAccess = AVCaptureDevice.authorizationStatus(for: .audio)
            }
            guard isRunning else { return }
            restartCamera()
            restartMeter()
        }
    }

    /// The meter and the recording both want the mic, so the meter pauses for the test.
    func hearYourself() {
        // Its playback would be recorded by every mic in a test.
        guard !micTest.isRunning else { return }
        meter.stop()
        playback.start { [weak self] in self?.restartMeter() }
    }

    func stop() {
        isRunning = false
        playback.cancel()
        camera.stop()
        meter.stop()
        inputs.stop()
        micTest.cancel()
    }

    func toggleCompare() {
        if inputs.isOn {
            inputs.stop()
            micTest.cancel()
        } else if isRunning, micAccess == .authorized {
            inputs.start(comparableMics)
        }
    }

    /// Mics come and go while the comparison is open.
    func restartCompare() {
        guard inputs.isOn else { return }
        inputs.start(comparableMics)
    }

    var comparableMics: [Device] {
        monitor.snapshot.devices(.microphone).filter { !monitor.names.isHidden($0) }
    }

    /// What "Record a test" records: every mic in the Compare list that's safe to open, all at
    /// once. A Bluetooth or iPhone mic joins only while it's the mic in use, because then you
    /// chose it and the meter already has it open. It gets a take of its own.
    var micTestPlan: MicTestPlan? {
        let active = monitor.snapshot.active(.microphone)
        let together = comparableMics.filter(\.isSafeToOpenUnasked)
        let alone = comparableMics.filter { !$0.isSafeToOpenUnasked && $0.id == active?.id }
        let takes = (together.isEmpty ? [] : [together]) + alone.map { [$0] }
        return takes.isEmpty ? nil : MicTestPlan(takes: takes)
    }

    /// Mics in the Compare list that a test would leave out.
    var micTestSkipped: [Device] {
        let recorded = Set(micTestPlan?.mics.map(\.id) ?? [])
        return comparableMics.filter { !recorded.contains($0.id) }
    }

    /// The Compare meters stay on during a test. Core Audio lets the meters and the recorder
    /// each read the same mic, so you watch the levels while you talk.
    func recordMicTest() {
        guard isRunning, micAccess == .authorized, playback.phase == .idle, let plan = micTestPlan else { return }
        micTest.start(plan)
    }

    func restartCamera() {
        guard isRunning, cameraAccess == .authorized,
              let device = monitor.previewCamera.flatMap(Cameras.captureDevice(for:)) else {
            camera.stop()
            return
        }
        camera.start(device)
    }

    func restartMeter() {
        guard isRunning, micAccess == .authorized else { return }
        meter.stop()
        meter.start(bluetooth: monitor.snapshot.active(.microphone)?.transport == .bluetooth)
    }
}
