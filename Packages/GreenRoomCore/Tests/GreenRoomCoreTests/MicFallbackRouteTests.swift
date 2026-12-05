import Foundation
@testable import GreenRoomCore
import Testing

struct MicFallbackRouteTests {
    let camera = Device(id: "camera", name: "Cam Link", kind: .microphone, transport: .usb)
    let mac = Device(id: "mac", name: "Mac microphone", kind: .microphone, transport: .builtIn)
    let route = MicFallbackRoute(sourceID: "camera", fallbackID: "mac")

    @Test func protectsTheFallbackEvenWhenTheCameraDisconnects() {
        let snapshot = Snapshot(devices: [.microphone: [mac]], active: [.microphone: mac])
        #expect(route.isActive(in: snapshot))
    }

    @Test func anotherInputChoiceOrFallbackDisconnectEndsProtection() {
        let chosen = Snapshot(devices: [.microphone: [camera, mac]], active: [.microphone: camera])
        #expect(!route.isActive(in: chosen))
        #expect(!route.isActive(in: Snapshot(devices: [.microphone: [camera]], active: [.microphone: mac])))
    }

    @Test func remembersTheSourceAcrossRestartsAndClearsOnExplicitChoice() throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        MicFallbackRoute.save(route, to: defaults)
        #expect(MicFallbackRoute.load(defaults) == route)
        MicFallbackRoute.save(nil, to: defaults)
        #expect(MicFallbackRoute.load(defaults) == nil)
    }

    @Test func recoveryMustBeSustainedBeforeRestoring() {
        var check = MicRecoveryCheck()
        #expect(check.observe(hasSignal: true, now: 0) == false)
        #expect(check.observe(hasSignal: true, now: 1.9) == false)
        #expect(check.observe(hasSignal: true, now: 2) == true)
    }

    @Test func zeroesOrMissingCallbacksCancelRecovery() {
        for signal: Bool? in [false, nil] {
            var check = MicRecoveryCheck()
            #expect(check.observe(hasSignal: true, now: 0) == false)
            #expect(check.observe(hasSignal: signal, now: 1.5) == false)
            #expect(check.observe(hasSignal: true, now: 2) == false)
            #expect(check.observe(hasSignal: true, now: 3.9) == false)
            #expect(check.observe(hasSignal: true, now: 4) == true)
        }
    }
}
