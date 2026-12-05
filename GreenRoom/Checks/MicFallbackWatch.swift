import AVFoundation
import GreenRoomCore
import Observation

@MainActor
@Observable
final class MicFallbackWatch {
    private(set) var isEnabled = UserDefaults.standard.bool(forKey: "autoMicFallback")
    private(set) var needsAccess = false
    private(set) var status = "Keeps checking the Mac's default input, even before dictation starts."
    @ObservationIgnored private let monitor: DeviceMonitor
    @ObservationIgnored private let recovery: MicRecoveryWatch
    @ObservationIgnored private let notice = MicWarningPanel()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var source: Device?
    @ObservationIgnored private var fallback: Device?
    @ObservationIgnored private var sourceTap: InputTap?
    @ObservationIgnored private var fallbackTap: InputTap?
    @ObservationIgnored private var check: MicFallbackCheck?
    @ObservationIgnored private var handledResult: MicFallbackCheck.Result?
    @ObservationIgnored private var lastFailedSourceID: String?
    @ObservationIgnored private var lastTick: TimeInterval?

    init(monitor: DeviceMonitor) {
        self.monitor = monitor
        recovery = MicRecoveryWatch(monitor: monitor)
    }

    func setEnabled(_ enabled: Bool) async {
        if enabled, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        needsAccess = enabled && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized
        isEnabled = enabled && !needsAccess
        if needsAccess { status = "Allow microphone access in System Settings → Privacy & Security." }
        UserDefaults.standard.set(isEnabled, forKey: "autoMicFallback")
        start()
    }

    func start() {
        stop()
        guard isEnabled else { monitor.cancelMicFallback(); return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.1
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        resetCheck()
        recovery.stop()
        lastTick = nil
        lastFailedSourceID = nil
        notice.close()
    }

    func handles(_ deviceID: String) -> Bool {
        isEnabled && (deviceID == source?.id || deviceID == lastFailedSourceID
                      || deviceID == monitor.micFallback?.sourceID)
    }

    private func resetCheck() {
        sourceTap?.stop()
        fallbackTap?.stop()
        sourceTap = nil
        fallbackTap = nil
        source = nil
        fallback = nil
        check = nil
        handledResult = nil
    }

    private func tick() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            resetCheck()
            recovery.stop()
            needsAccess = true
            status = "Allow microphone access in System Settings → Privacy & Security."
            return
        }
        needsAccess = false
        let now = ProcessInfo.processInfo.systemUptime
        if let lastTick, now - lastTick > 2 {
            resetCheck()
            recovery.stop()
        }
        lastTick = now
        if let outcome = recovery.tick(now: now) {
            status = outcome.failure ?? "Switched back to \(outcome.restored.name)."
            notice.showFallback(from: outcome.previous, to: outcome.restored, failure: outcome.failure,
                                restored: true) { [weak self] in self?.notice.close() }
            resetCheck()
            return
        }
        let snapshot = monitor.snapshot
        guard let current = snapshot.active(.microphone) else {
            resetCheck()
            status = "No microphone is selected. Choose one in Green Room."
            return
        }
        let candidate = MicFallbackCheck.candidate(in: snapshot, hidden: monitor.names.hidden)
        if source?.id != current.id || fallback?.id != candidate?.id {
            resetCheck()
            source = current
            fallback = candidate
            check = MicFallbackCheck(started: now, bluetooth: current.transport == .bluetooth)
        }
        if sourceTap == nil { sourceTap = InputTap(current) }
        let fallbackSignal = fallbackTap?.readInputSample()?.hasSignal
        let fallbackMuted = candidate.map { AudioHardware.micProblem($0) != nil } ?? false
        let result = check?.observe(
            sourceHasSignal: sourceTap?.readInputSample()?.hasSignal,
            fallbackHasSignal: fallbackMuted ? false : fallbackSignal,
            fallbackAvailable: candidate != nil, now: now
        )
        let needsFallback = result == .checkingFallback || result == .fallbackUnavailable
        if needsFallback, let candidate, fallbackTap == nil {
            fallbackTap = InputTap(candidate)
        } else if !needsFallback {
            fallbackTap?.stop()
            fallbackTap = nil
        }
        handle(result, source: current, fallback: candidate)
    }

    private func handle(_ result: MicFallbackCheck.Result?, source: Device, fallback: Device?) {
        if result == .monitoring {
            handledResult = nil
            status = "Monitoring \(source.name). Audio is never saved."
            return
        }
        if result == .checkingFallback {
            status = "No signal from \(source.name). Checking the built-in microphone…"
            return
        }
        guard let result, result != handledResult else { return }
        handledResult = result
        lastFailedSourceID = source.id
        let failure: String?
        switch result {
        case .ready:
            guard let fallback else { return }
            if AudioHardware.micProblem(fallback) != nil {
                failure = "The built-in microphone is muted or its input volume is zero. Check System Settings → Sound."
            } else if monitor.selectMicFallback(from: source, to: fallback) {
                failure = nil
            } else {
                failure = "The input changed or macOS refused the switch. Choose a working microphone in Green Room."
            }
        case .noFallback:
            failure = "No other visible built-in microphone is available. Check the camera's power, "
                + "or choose a working input in Green Room."
        default:
            failure = "The built-in microphone didn't provide an audio signal, so the input was left unchanged. "
                + "Check its mute switch and input volume."
        }
        status = failure ?? "Switched to \(fallback?.name ?? "the built-in microphone")."
        notice.showFallback(from: source, to: fallback, failure: failure) { [weak self] in self?.notice.close() }
    }
}
