@testable import GreenRoomCore
import Testing

struct MicFallbackCheckTests {
    @Test func poweredOffCameraRequiresAVerifiedFallback() {
        var check = MicFallbackCheck(started: 0)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: nil,
                              fallbackAvailable: true, now: 3.9) == .monitoring)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: nil,
                              fallbackAvailable: true, now: 4) == .checkingFallback)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: true,
                              fallbackAvailable: true, now: 4.5) == .ready)
    }

    @Test func noCallbacksCanTriggerFallbackToo() {
        var check = MicFallbackCheck(started: 0)
        #expect(check.observe(sourceHasSignal: nil, fallbackHasSignal: true,
                              fallbackAvailable: true, now: 4) == .ready)
    }

    @Test func ordinaryQuietAudioKeepsResettingTheDeadline() {
        var check = MicFallbackCheck(started: 0)
        for now in 1...100 {
            #expect(check.observe(sourceHasSignal: true, fallbackHasSignal: nil,
                                  fallbackAvailable: true, now: Double(now)) == .monitoring)
        }
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: nil,
                              fallbackAvailable: true, now: 103.9) == .monitoring)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: nil,
                              fallbackAvailable: true, now: 104) == .checkingFallback)
    }

    @Test func recoveryCancelsAPendingSwitchAndLaterLossStartsFresh() {
        var check = MicFallbackCheck(started: 0)
        check.observe(sourceHasSignal: false, fallbackHasSignal: nil, fallbackAvailable: true, now: 4)
        #expect(check.observe(sourceHasSignal: true, fallbackHasSignal: true,
                              fallbackAvailable: true, now: 5) == .monitoring)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: nil,
                              fallbackAvailable: true, now: 9) == .checkingFallback)
    }

    @Test func silentOrUnreadableFallbackNeverTriggersASwitch() {
        for signal: Bool? in [false, nil] {
            var check = MicFallbackCheck(started: 0)
            check.observe(sourceHasSignal: false, fallbackHasSignal: signal, fallbackAvailable: true, now: 4)
            #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: signal,
                                  fallbackAvailable: true, now: 8) == .fallbackUnavailable)
            #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: signal,
                                  fallbackAvailable: true, now: 9) == .fallbackUnavailable)
        }
    }

    @Test func fallbackCanRecoverWhileTheCameraStaysOff() {
        var check = MicFallbackCheck(started: 0)
        check.observe(sourceHasSignal: false, fallbackHasSignal: nil, fallbackAvailable: true, now: 4)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: false,
                              fallbackAvailable: true, now: 8) == .fallbackUnavailable)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: true,
                              fallbackAvailable: true, now: 20) == .ready)
    }

    @Test func missingFallbackReportsOnceUntilSourceRecovers() {
        var check = MicFallbackCheck(started: 0)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: nil,
                              fallbackAvailable: false, now: 4) == .noFallback)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: nil,
                              fallbackAvailable: false, now: 100) == .noFallback)
        #expect(check.observe(sourceHasSignal: true, fallbackHasSignal: nil,
                              fallbackAvailable: false, now: 101) == .monitoring)
    }

    @Test func bluetoothHasAWarmupGracePeriod() {
        var check = MicFallbackCheck(started: 0, bluetooth: true)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: true,
                              fallbackAvailable: true, now: 9.9) == .monitoring)
        #expect(check.observe(sourceHasSignal: false, fallbackHasSignal: true,
                              fallbackAvailable: true, now: 10) == .ready)
    }

    @Test func fallbackMustBeAnotherVisibleBuiltInMic() {
        let camera = Device(id: "camera", name: "Cam Link", kind: .microphone, transport: .usb)
        let mac = Device(id: "mac", name: "Mac microphone", kind: .microphone, transport: .builtIn)
        let pods = Device(id: "pods", name: "AirPods", kind: .microphone, transport: .bluetooth)
        var snapshot = Snapshot(devices: [.microphone: [pods, camera, mac]], active: [.microphone: camera])
        #expect(MicFallbackCheck.candidate(in: snapshot, hidden: []) == mac)
        #expect(MicFallbackCheck.candidate(in: snapshot, hidden: [mac.id]) == nil)
        snapshot.active[.microphone] = mac
        #expect(MicFallbackCheck.candidate(in: snapshot, hidden: []) == nil)
        snapshot.devices[.microphone] = [camera, pods]
        #expect(MicFallbackCheck.candidate(in: snapshot, hidden: []) == nil)
    }
}
