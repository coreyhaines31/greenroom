import GreenRoomCore

@MainActor
final class MicRecoveryWatch {
    struct Outcome {
        let previous: Device
        let restored: Device
        let failure: String?
    }

    private let monitor: DeviceMonitor
    private var source: Device?
    private var tap: InputTap?
    private var check = MicRecoveryCheck()
    private var attempted = false

    init(monitor: DeviceMonitor) { self.monitor = monitor }

    func stop() {
        tap?.stop()
        tap = nil
        source = nil
        check = MicRecoveryCheck()
        attempted = false
    }

    func tick(now: Double) -> Outcome? {
        guard let route = monitor.micFallback, monitor.isMicFallbackProtected,
              let original = monitor.snapshot.device(route.sourceID, kind: .microphone),
              !monitor.names.isHidden(original),
              let current = monitor.snapshot.active(.microphone) else { stop(); return nil }
        if source?.id != original.id {
            stop()
            source = original
        }
        if tap == nil { tap = InputTap(original) }
        let signal = tap?.readInputSample()?.hasSignal
        if signal != true { attempted = false }
        guard check.observe(hasSignal: signal, now: now), !attempted,
              AudioHardware.micProblem(original) == nil else { return nil }
        attempted = true
        let restored = monitor.restoreMicFallback(to: original)
        return Outcome(previous: current, restored: original, failure: restored ? nil
                       : "The input changed or macOS refused the switch back. Choose your microphone in Green Room.")
    }
}
