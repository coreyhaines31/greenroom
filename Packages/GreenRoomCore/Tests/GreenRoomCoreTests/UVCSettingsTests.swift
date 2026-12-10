import Foundation
@testable import GreenRoomCore
import Testing

struct UVCSettingsTests {
    struct Control {
        var current: Int
        var minimum = 0
        var maximum = 255
        var step = 1
    }

    /// A camera in memory: answers reads from its table, takes writes, and remembers them.
    final class FakeCamera: UVCTransport {
        var controls: [UVCControl: Control] = [
            .brightness: Control(current: 0, minimum: -64, maximum: 64),
            .gain: Control(current: 10, minimum: 0, maximum: 100),
            .whiteBalance: Control(current: 4000, minimum: 2800, maximum: 7500, step: 100),
            .whiteBalanceAuto: Control(current: 1),
            .exposure: Control(current: 156, minimum: 1, maximum: 5000),
            // Aperture priority now; manual and aperture priority offered.
            .exposureMode: Control(current: 8, step: 0b1001)
        ]
        var writes: [UVCControl] = []
        var refuses: Set<UVCControl> = []
        let topology: UVCTopology

        init() throws {
            topology = try #require(UVCTopology(configuration: Data(UVCControlTests.configuration)))
        }

        func send(_ request: UVCRequest) -> Data? {
            let entity = UInt8(request.index >> 8), selector = UInt8(request.value >> 8)
            guard UInt8(request.index & 0xFF) == topology.interface,
                  let control = UVCControl.allCases.first(where: {
                      $0.selector == selector && topology.entity(for: $0)?.id == entity
                  }), let known = controls[control] else { return nil }
            if !request.isRead {
                guard !refuses.contains(control), let value = control.decode(request.payload) else { return nil }
                controls[control]?.current = value
                writes.append(control)
                return Data()
            }
            switch UVCRequestCode(rawValue: request.request) {
            case .getCurrent: return control.encode(known.current)
            case .getMinimum: return control.encode(known.minimum)
            case .getMaximum: return control.encode(known.maximum)
            case .getResolution: return control.encode(known.step)
            default: return nil
            }
        }

        var settings: UVCCameraControls { UVCCameraControls(topology: topology, transport: self) }
    }

    @Test func readsEachControlInEverydayUnits() throws {
        let camera = try FakeCamera()
        let exposure = try #require(camera.settings.read(.exposure))
        #expect(exposure.value == 15.6 && exposure.minimum == 0.1 && exposure.maximum == 500)
        #expect(exposure.unit == "ms" && exposure.text == "exposure: 15.6 ms (0.1 to 500)")
        let balance = try #require(camera.settings.read(.whiteBalance))
        #expect(balance.value == 4000 && balance.step == 100 && balance.unit == "K")
        #expect(camera.settings.read(.brightness)?.text == "brightness: 0 (-64 to 64)")
        #expect(camera.settings.read(.exposureMode)?.text == "exposure-mode: auto")
        #expect(camera.settings.read(.whiteBalanceAuto)?.text == "white-balance-auto: on")
    }

    @Test func listsOnlyControlsThatAnswer() throws {
        let camera = try FakeCamera()
        // The descriptor lists contrast and saturation, but this camera doesn't answer for them.
        #expect(camera.settings.readings().map(\.name)
            == ["brightness", "gain", "white-balance", "white-balance-auto", "exposure", "exposure-mode"])
    }

    @Test func settingExposureByHandTurnsOffAutoExposureFirst() throws {
        let camera = try FakeCamera()
        let after = try camera.settings.set(.exposure, to: "33.3")
        #expect(after.value == 33.3)
        #expect(camera.writes == [.exposureMode, .exposure])
        // Manual is 1 on a camera that offers manual and aperture priority.
        #expect(camera.controls[.exposureMode]?.current == 1 && camera.controls[.exposure]?.current == 333)
        // Already manual: only the value is written.
        _ = try camera.settings.set(.exposure, to: "10")
        #expect(camera.writes == [.exposureMode, .exposure, .exposure])
    }

    @Test func settingWhiteBalanceTurnsOffAutoAndLandsOnAStep() throws {
        let camera = try FakeCamera()
        #expect(try camera.settings.set(.whiteBalance, to: "4549").value == 4500)
        #expect(camera.writes == [.whiteBalanceAuto, .whiteBalance])
        #expect(camera.controls[.whiteBalanceAuto]?.current == 0)
        #expect(try camera.settings.set(.whiteBalance, to: "9000").value == 7500)
        #expect(try camera.settings.set(.whiteBalance, to: "1000").value == 2800)
    }

    @Test func switchesTakeWordsAndPickTheCamerasOwnModeNumbers() throws {
        let camera = try FakeCamera()
        #expect(try camera.settings.set(.exposureMode, to: "manual").automatic == false)
        #expect(camera.controls[.exposureMode]?.current == 1)
        #expect(try camera.settings.set(.exposureMode, to: "AUTO").automatic == true)
        #expect(camera.controls[.exposureMode]?.current == 8)
        #expect(try camera.settings.set(.whiteBalanceAuto, to: "off").automatic == false)
        #expect(try camera.settings.set(.whiteBalanceAuto, to: "on").automatic == true)
        // A camera with no manual mode can't be switched to one.
        camera.controls[.exposureMode]?.step = 0b1000
        #expect(throws: UVCSetError.unsupported(.exposureMode)) {
            try camera.settings.set(.exposureMode, to: "manual")
        }
    }

    @Test func valuesAreHeldInsideTheCamerasRangeOnBothSides() throws {
        let camera = try FakeCamera()
        #expect(try camera.settings.set(.brightness, to: "-200").value == -64)
        #expect(try camera.settings.set(.brightness, to: "200").value == 64)
        #expect(try camera.settings.set(.gain, to: "55").value == 55)
        // No automatic switch belongs to these, so nothing else was written.
        #expect(camera.writes == [.brightness, .brightness, .gain])
    }

    @Test func refusesWordsThatAreNotValuesWithoutWritingAnything() throws {
        let camera = try FakeCamera()
        #expect(throws: UVCSetError.badValue(.gain)) { try camera.settings.set(.gain, to: "high") }
        #expect(throws: UVCSetError.badValue(.exposure)) { try camera.settings.set(.exposure, to: "-5") }
        #expect(throws: UVCSetError.badValue(.exposureMode)) { try camera.settings.set(.exposureMode, to: "fast") }
        #expect(throws: UVCSetError.badValue(.whiteBalanceAuto)) {
            try camera.settings.set(.whiteBalanceAuto, to: "maybe")
        }
        #expect(camera.writes.isEmpty)
        #expect(UVCSetError.badValue(.exposure).message == "exposure takes milliseconds, like 16.7.")
        #expect(UVCSetError.badValue(.gain).message == "gain takes a whole number.")
    }

    @Test func saysWhenTheCameraLacksAControlOrRefusesAChange() throws {
        let camera = try FakeCamera()
        #expect(throws: UVCSetError.unsupported(.contrast)) { try camera.settings.set(.contrast, to: "5") }
        camera.refuses = [.gain]
        #expect(throws: UVCSetError.refused(.gain)) { try camera.settings.set(.gain, to: "5") }
        // Auto exposure that can't be turned off stops the change before the value is written.
        camera.refuses = [.exposureMode]
        #expect(throws: UVCSetError.refused(.exposureMode)) { try camera.settings.set(.exposure, to: "10") }
        #expect(camera.writes.isEmpty)
    }

    @Test func readingsEncodeWithoutEmptyFields() throws {
        let camera = try FakeCamera()
        let mode = try #require(camera.settings.read(.exposureMode))
        let json = try #require(String(bytes: JSONEncoder().encode(mode), encoding: .utf8))
        #expect(json.contains(#""automatic":true"#) && !json.contains("value") && !json.contains("unit"))
    }
}
