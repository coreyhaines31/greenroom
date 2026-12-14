import Foundation
@testable import GreenRoomCore
import Testing

struct UVCControlTests {
    /// A webcam's configuration: one VideoControl interface with a camera terminal (ID 1) and a
    /// processing unit (ID 3), then a VideoStreaming interface whose descriptors must be ignored.
    static let configuration: [UInt8] = [
        // Configuration.
        9, 0x02, 0, 0, 2, 1, 0, 0x80, 250,
        // Interface association.
        8, 0x0B, 0, 2, 0x0E, 0x03, 0, 0,
        // Interface 2: video class, VideoControl subclass.
        9, 0x04, 2, 0, 1, 0x0E, 0x01, 0, 0,
        // VideoControl header.
        13, 0x24, 0x01, 0x00, 0x01, 51, 0, 0x00, 0x6C, 0xDC, 0x02, 1, 3,
        // Input terminal 1, a camera (0x0201). Controls: auto exposure mode and exposure time.
        18, 0x24, 0x02, 1, 0x01, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0x0A, 0x00, 0x00,
        // Processing unit 3. Controls: brightness, contrast, saturation, white balance, gain, and auto white balance.
        11, 0x24, 0x05, 3, 1, 0, 0, 2, 0x4B, 0x12, 0,
        // Output terminal 4.
        9, 0x24, 0x03, 4, 0x01, 0x01, 0, 3, 0,
        // Interface 3: VideoStreaming. Its frame descriptors share subtype 5 with the processing unit.
        9, 0x04, 3, 0, 0, 0x0E, 0x02, 0, 0,
        11, 0x24, 0x05, 9, 0, 0, 0, 2, 0xFF, 0xFF, 0
    ]

    @Test func selectorsSizesAndSignsMatchTheSpecification() {
        // Camera Terminal.
        #expect(UVCControl.exposureMode.selector == 0x02 && UVCControl.exposureMode.length == 1)
        #expect(UVCControl.exposure.selector == 0x04 && UVCControl.exposure.length == 4)
        // Processing Unit.
        #expect(UVCControl.brightness.selector == 0x02 && UVCControl.brightness.length == 2)
        #expect(UVCControl.contrast.selector == 0x03 && UVCControl.contrast.length == 2)
        #expect(UVCControl.gain.selector == 0x04 && UVCControl.gain.length == 2)
        #expect(UVCControl.saturation.selector == 0x07 && UVCControl.saturation.length == 2)
        #expect(UVCControl.whiteBalance.selector == 0x0A && UVCControl.whiteBalance.length == 2)
        #expect(UVCControl.whiteBalanceAuto.selector == 0x0B && UVCControl.whiteBalanceAuto.length == 1)
        #expect(UVCControl.allCases.filter(\.isSigned) == [.brightness])
        #expect(UVCControl.allCases.filter { $0.entity == .cameraTerminal } == [.exposure, .exposureMode])
    }

    @Test func readsAreClassRequestsFromTheInterface() {
        let request = UVCRequest.read(.getCurrent, .exposure, entity: 1, interface: 2)
        #expect(request.requestType == 0xA1 && request.request == 0x81)
        // The selector in the high byte of wValue; the entity over the interface in wIndex.
        #expect(request.value == 0x0400 && request.index == 0x0102 && request.length == 4)
        #expect(request.isRead && request.payload.isEmpty)
        let codes: [UVCRequestCode] = [.getMinimum, .getMaximum, .getResolution, .getDefault]
        #expect(codes.map { UVCRequest.read($0, .gain, entity: 3, interface: 0).request } == [0x82, 0x83, 0x84, 0x87])
        #expect(UVCRequest.read(.getMaximum, .gain, entity: 3, interface: 0).index == 0x0300)
        // GET_INFO is one byte of flags, even for a four-byte control.
        let info = UVCRequest.read(.getInfo, .exposure, entity: 1, interface: 2)
        #expect(info.request == 0x86 && info.length == 1)
    }

    @Test func writesCarryTheValueLittleEndianAtTheControlsSize() {
        let exposure = UVCRequest.set(.exposure, to: 0x0102_0304, entity: 1, interface: 2)
        #expect(exposure.requestType == 0x21 && exposure.request == 0x01 && !exposure.isRead)
        #expect(exposure.value == 0x0400 && exposure.index == 0x0102 && exposure.length == 4)
        #expect([UInt8](exposure.payload) == [0x04, 0x03, 0x02, 0x01])
        let balance = UVCRequest.set(.whiteBalance, to: 4500, entity: 3, interface: 2)
        #expect(balance.value == 0x0A00 && balance.index == 0x0302)
        #expect([UInt8](balance.payload) == [0x94, 0x11])
        #expect([UInt8](UVCRequest.set(.whiteBalanceAuto, to: 1, entity: 3, interface: 2).payload) == [1])
    }

    @Test func onlyBrightnessReadsBelowZero() {
        #expect([UInt8](UVCControl.brightness.encode(-64)) == [0xC0, 0xFF])
        #expect(UVCControl.brightness.decode(Data([0xC0, 0xFF])) == -64)
        #expect(UVCControl.brightness.decode(Data([0x40, 0x00])) == 64)
        // The same bytes on an unsigned control are a large number.
        #expect(UVCControl.contrast.decode(Data([0xC0, 0xFF])) == 65_472)
        #expect(UVCControl.exposure.decode(Data([0xFF, 0xFF, 0xFF, 0xFF])) == 4_294_967_295)
        #expect(UVCControl.exposure.decode(Data([0x9C, 0x00, 0x00, 0x00])) == 156)
    }

    @Test func shortAnswersAreRejectedAndLongOnesTrimmed() {
        #expect(UVCControl.exposure.decode(Data([0x9C, 0x00])) == nil)
        #expect(UVCControl.gain.decode(Data()) == nil)
        #expect(UVCControl.whiteBalanceAuto.decode(Data([1, 0xFF])) == 1)
        // Data cut from a larger buffer keeps that buffer's indices.
        #expect(UVCControl.gain.decode(Data([9, 9, 0x10, 0x01]).dropFirst(2)) == 0x0110)
    }

    @Test func valuesAreHeldInsideTheCamerasLimitsAndOnItsSteps() {
        let range = UVCRange(minimum: 2800, maximum: 7500, step: 100)
        #expect(range.clamp(2000) == 2800 && range.clamp(9000) == 7500)
        #expect(range.clamp(4549) == 4500 && range.clamp(4551) == 4600)
        // Steps count from the minimum, not from zero.
        #expect(UVCRange(minimum: 3, maximum: 23, step: 10).clamp(17) == 13)
        // The top isn't a whole step from the bottom: stay on the last step inside.
        #expect(UVCRange(minimum: 0, maximum: 25, step: 10).clamp(25) == 20)
        #expect(UVCRange(minimum: -64, maximum: 64, step: 1).clamp(-100) == -64)
        // No step given means any value inside is fine.
        #expect(UVCRange(minimum: 0, maximum: 255, step: 0).clamp(77) == 77)
        #expect(UVCRange(minimum: 5, maximum: 5, step: 1).clamp(9) == 5)
    }

    @Test func exposureTimeIsCountedInTenthsOfAMillisecond() {
        #expect(UVCExposureTime.units(milliseconds: 16.7) == 167)
        #expect(UVCExposureTime.units(milliseconds: 0.01) == 1)
        #expect(UVCExposureTime.milliseconds(units: 156) == 15.6)
    }

    @Test func picksTheManualAndAutomaticModesTheCameraHas() {
        // Most webcams: manual and aperture priority.
        #expect(UVCExposureMode.mode(automatic: true, supported: 0b1001) == 8)
        #expect(UVCExposureMode.mode(automatic: false, supported: 0b1001) == 1)
        // Full auto wins over aperture priority when both exist.
        #expect(UVCExposureMode.mode(automatic: true, supported: 0b1010) == 2)
        #expect(UVCExposureMode.mode(automatic: false, supported: 0b1100) == 4)
        #expect(UVCExposureMode.mode(automatic: false, supported: 0b1010) == nil)
        #expect(UVCExposureMode.mode(automatic: true, supported: 0b0101) == nil)
        #expect(UVCExposureMode.isAutomatic(2) && UVCExposureMode.isAutomatic(8))
        #expect(!UVCExposureMode.isAutomatic(1) && !UVCExposureMode.isAutomatic(4))
    }

    @Test func findsTheInterfaceTerminalAndUnitInADescriptor() throws {
        let topology = try #require(UVCTopology(configuration: Data(Self.configuration)))
        #expect(topology.interface == 2)
        #expect(topology.cameraTerminal == UVCTopology.Entity(id: 1, controls: [0x0A, 0x00, 0x00]))
        // The streaming interface's subtype 5 descriptor, ID 9, didn't replace the real unit.
        #expect(topology.processingUnit == UVCTopology.Entity(id: 3, controls: [0x4B, 0x12]))
        #expect(topology.entity(for: .exposure)?.id == 1 && topology.entity(for: .gain)?.id == 3)
    }

    @Test func listsOnlyTheControlsTheCameraSaysItHas() throws {
        let topology = try #require(UVCTopology(configuration: Data(Self.configuration)))
        #expect(topology.controls == UVCControl.allCases)
        // The same camera without gain (bit 9) or exposure time (bit 3).
        var fewer = Self.configuration
        let terminal = try #require(fewer.firstIndex(of: 18))
        fewer[terminal + 15] = 0x02
        let unit = try #require(fewer.indices.first { fewer[$0] == 11 && fewer[$0 + 2] == 0x05 })
        fewer[unit + 9] = 0x10
        let limited = try #require(UVCTopology(configuration: Data(fewer)))
        #expect(!limited.controls.contains(.gain) && !limited.controls.contains(.exposure))
        #expect(limited.controls.contains(.exposureMode) && limited.controls.contains(.whiteBalanceAuto))
    }

    @Test func descriptorsThatAreNotCamerasOrAreCutShortDoNotCrash() throws {
        // A USB microphone: an audio interface and nothing else.
        let audio: [UInt8] = [9, 0x02, 0, 0, 1, 1, 0, 0x80, 50, 9, 0x04, 0, 0, 0, 0x01, 0x01, 0, 0]
        #expect(UVCTopology(configuration: Data(audio)) == nil)
        #expect(UVCTopology(configuration: Data()) == nil)
        // Cut off in the middle of the camera terminal: the interface is known, the rest isn't.
        let cut = try #require(UVCTopology(configuration: Data(Self.configuration.prefix(45))))
        #expect(cut.interface == 2 && cut.cameraTerminal == nil && cut.processingUnit == nil)
        // A zero length would loop forever if it were followed.
        let zero = Data(Self.configuration.prefix(26) + [0, 0x24, 0x02, 1])
        #expect(UVCTopology(configuration: zero)?.cameraTerminal == nil)
        // An input terminal that isn't a camera, like a composite jack, has no camera controls.
        var jack = Self.configuration
        let terminal = try #require(jack.firstIndex(of: 18))
        jack[terminal + 4] = 0x01
        jack[terminal + 5] = 0x04
        #expect(UVCTopology(configuration: Data(jack))?.cameraTerminal == nil)
        // A control size that claims more bytes than the descriptor has.
        var greedy = Self.configuration
        greedy[terminal + 14] = 200
        #expect(UVCTopology(configuration: Data(greedy))?.cameraTerminal?.controls.count == 3)
    }

    @Test func matchesACameraToItsUSBDeviceByModelAndPort() throws {
        let identity = try #require(UVCDeviceIdentity(modelID: "UVC Camera VendorID_4057 ProductID_148"))
        #expect(identity.vendorID == 4057 && identity.productID == 148)
        #expect(UVCDeviceIdentity(modelID: "FaceTime HD Camera") == nil)
        #expect(UVCDeviceIdentity(modelID: "UVC Camera VendorID_ ProductID_148") == nil)
        #expect(UVCDeviceIdentity.uniqueID("0x14200000FD90094", isAt: 0x1420_0000))
        #expect(!UVCDeviceIdentity.uniqueID("0x14200000FD90094", isAt: 0x1430_0000))
    }
}
