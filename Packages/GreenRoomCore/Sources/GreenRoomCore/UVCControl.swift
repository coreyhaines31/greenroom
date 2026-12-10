import Foundation

/// The camera settings Green Room reads and changes over USB. Webcams follow the USB Video
/// Class, which gives each setting a number on one of two parts of the camera: the Camera
/// Terminal (the lens and sensor) or the Processing Unit (the picture after it). Selectors,
/// sizes, and signs are from the UVC 1.5 specification, sections 4.2.2.1 and 4.2.2.3.
public enum UVCControl: String, CaseIterable, Codable, Sendable {
    case brightness, contrast, saturation, gain
    case whiteBalance = "white-balance"
    case whiteBalanceAuto = "white-balance-auto"
    case exposure
    case exposureMode = "exposure-mode"

    public enum Entity: Sendable, Equatable {
        case cameraTerminal, processingUnit
    }

    public var entity: Entity {
        switch self {
        case .exposure, .exposureMode: .cameraTerminal
        default: .processingUnit
        }
    }

    /// The control selector, which goes in the high byte of wValue.
    public var selector: UInt8 {
        switch self {
        case .exposureMode: 0x02
        case .exposure: 0x04
        case .brightness: 0x02
        case .contrast: 0x03
        case .gain: 0x04
        case .saturation: 0x07
        case .whiteBalance: 0x0A
        case .whiteBalanceAuto: 0x0B
        }
    }

    /// Bytes in the value.
    public var length: Int {
        switch self {
        case .exposure: 4
        case .exposureMode, .whiteBalanceAuto: 1
        default: 2
        }
    }

    /// Only brightness can go below zero.
    public var isSigned: Bool { self == .brightness }

    /// The bit in the entity's bmControls that says the camera has this control.
    public var descriptorBit: Int {
        switch self {
        case .exposureMode: 1
        case .exposure: 3
        case .brightness: 0
        case .contrast: 1
        case .saturation: 3
        case .whiteBalance: 6
        case .gain: 9
        case .whiteBalanceAuto: 12
        }
    }

    /// Whether the camera picks the value itself, rather than taking a number on a scale.
    public var isSwitch: Bool { self == .exposureMode || self == .whiteBalanceAuto }

    /// The switch that hands this control to the camera, which must be off before a value sticks.
    public var automaticSwitch: UVCControl? {
        switch self {
        case .exposure: .exposureMode
        case .whiteBalance: .whiteBalanceAuto
        default: nil
        }
    }

    /// Values on the wire are little-endian, like everything in USB.
    public func encode(_ value: Int) -> Data {
        var bytes = Data(count: length)
        for index in 0..<length { bytes[index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
        return bytes
    }

    /// Nil when the camera sent fewer bytes than the control has.
    public func decode(_ data: Data) -> Int? {
        guard data.count >= length else { return nil }
        var value = 0
        for (index, byte) in data.prefix(length).enumerated() { value |= Int(byte) << (8 * index) }
        let signBit = 1 << (8 * length - 1)
        return isSigned && value & signBit != 0 ? value - (signBit << 1) : value
    }
}

/// What to ask of a control: its value, its limits, or a new value.
public enum UVCRequestCode: UInt8, Sendable {
    case setCurrent = 0x01
    case getCurrent = 0x81
    case getMinimum = 0x82
    case getMaximum = 0x83
    case getResolution = 0x84
    case getInfo = 0x86
    case getDefault = 0x87
}

/// One USB control transfer to the camera's VideoControl interface, as its setup packet's fields.
public struct UVCRequest: Sendable, Equatable {
    /// Class request to an interface: 0x21 sends data to the camera, 0xA1 reads from it.
    public var requestType: UInt8
    public var request: UInt8
    /// The control selector in the high byte.
    public var value: UInt16
    /// The terminal or unit's ID in the high byte, the interface's number in the low byte.
    public var index: UInt16
    public var length: UInt16
    /// The bytes to send. Empty for a read.
    public var payload: Data

    public var isRead: Bool { requestType & 0x80 != 0 }

    public static func read(
        _ code: UVCRequestCode, _ control: UVCControl, entity: UInt8, interface: UInt8
    ) -> UVCRequest {
        // GET_INFO always answers with one byte of flags, whatever the control's size.
        UVCRequest(
            requestType: 0xA1, request: code.rawValue, value: UInt16(control.selector) << 8,
            index: UInt16(entity) << 8 | UInt16(interface), length: code == .getInfo ? 1 : UInt16(control.length),
            payload: Data()
        )
    }

    public static func set(_ control: UVCControl, to value: Int, entity: UInt8, interface: UInt8) -> UVCRequest {
        UVCRequest(
            requestType: 0x21, request: UVCRequestCode.setCurrent.rawValue, value: UInt16(control.selector) << 8,
            index: UInt16(entity) << 8 | UInt16(interface), length: UInt16(control.length),
            payload: control.encode(value)
        )
    }
}

/// The limits a camera reports for one control.
public struct UVCRange: Codable, Sendable, Equatable {
    public var minimum: Int
    public var maximum: Int
    /// The smallest change the camera makes. Zero when it doesn't say.
    public var step: Int

    public init(minimum: Int, maximum: Int, step: Int) {
        self.minimum = minimum
        self.maximum = maximum
        self.step = step
    }

    /// The nearest value the camera accepts: inside its limits and on one of its steps.
    public func clamp(_ value: Int) -> Int {
        guard maximum > minimum else { return minimum }
        let inside = min(max(value, minimum), maximum)
        guard step > 1 else { return inside }
        let steps = (Double(inside - minimum) / Double(step)).rounded()
        let snapped = minimum + Int(steps) * step
        // The top of the range isn't always a whole number of steps from the bottom.
        return snapped > maximum ? snapped - step : snapped
    }
}

/// Auto exposure modes, as bits (UVC 1.5, 4.2.2.1.2). Most webcams offer manual and one
/// automatic mode, and which automatic mode differs by camera.
public enum UVCExposureMode {
    public static let manual = 1
    public static let auto = 2
    public static let shutterPriority = 4
    public static let aperturePriority = 8

    /// The mode to set, picked from the ones the camera supports (what GET_RES returns).
    /// Nil when the camera has no mode of that kind.
    public static func mode(automatic: Bool, supported: Int) -> Int? {
        // In shutter priority the exposure time is still set by hand, so it counts as manual here.
        let wanted = automatic ? [auto, aperturePriority] : [manual, shutterPriority]
        return wanted.first { supported & $0 != 0 }
    }

    /// Whether the camera is choosing the exposure time itself.
    public static func isAutomatic(_ mode: Int) -> Bool {
        mode & (auto | aperturePriority) != 0
    }
}

/// Exposure time is counted in units of 100 microseconds.
public enum UVCExposureTime {
    public static func units(milliseconds: Double) -> Int {
        max(Int((milliseconds * 10).rounded()), 1)
    }

    public static func milliseconds(units: Int) -> Double {
        Double(units) / 10
    }
}

/// Where the controls live on one camera: which interface takes the requests, and the IDs of
/// the camera terminal and processing unit. Read from the camera's configuration descriptor.
public struct UVCTopology: Sendable, Equatable {
    public struct Entity: Sendable, Equatable {
        public var id: UInt8
        /// bmControls: one bit for each control the camera has.
        public var controls: [UInt8]

        public func has(bit: Int) -> Bool {
            bit / 8 < controls.count && controls[bit / 8] & (1 << (bit % 8)) != 0
        }
    }

    public var interface: UInt8
    public var cameraTerminal: Entity?
    public var processingUnit: Entity?

    private static let interfaceDescriptor: UInt8 = 0x04
    private static let classInterfaceDescriptor: UInt8 = 0x24
    private static let videoClass: UInt8 = 0x0E
    private static let videoControlSubclass: UInt8 = 0x01
    private static let inputTerminal: UInt8 = 0x02
    private static let processingUnitSubtype: UInt8 = 0x05
    /// wTerminalType for a camera sensor. Other input terminals, like a composite jack, have no controls here.
    private static let cameraTerminalType = 0x0201

    /// Walks a configuration descriptor to the VideoControl interface and reads the terminal
    /// and unit descriptors that follow it (UVC 1.5, 3.7.2). Nil when there's no such interface.
    public init?(configuration: Data) {
        let bytes = [UInt8](configuration)
        var offset = 0
        var interface: UInt8?
        var inVideoControl = false
        var terminal: Entity?
        var unit: Entity?
        while offset + 2 <= bytes.count {
            let length = Int(bytes[offset])
            // A zero length would never advance, and a length past the end is a cut-off descriptor.
            guard length >= 2, offset + length <= bytes.count else { break }
            let descriptor = Array(bytes[offset..<offset + length])
            offset += length
            if descriptor[1] == Self.interfaceDescriptor, length >= 9 {
                inVideoControl = descriptor[5] == Self.videoClass && descriptor[6] == Self.videoControlSubclass
                if inVideoControl, interface == nil { interface = descriptor[2] }
            } else if inVideoControl, descriptor[1] == Self.classInterfaceDescriptor, length >= 4 {
                terminal = terminal ?? Self.cameraTerminal(descriptor)
                unit = unit ?? Self.processingUnit(descriptor)
            }
        }
        guard let interface else { return nil }
        self.interface = interface
        cameraTerminal = terminal
        processingUnit = unit
    }

    /// bTerminalID at 3, wTerminalType at 4, bControlSize at 14, then bmControls.
    private static func cameraTerminal(_ descriptor: [UInt8]) -> Entity? {
        guard descriptor[2] == inputTerminal, descriptor.count >= 15,
              Int(descriptor[4]) | Int(descriptor[5]) << 8 == cameraTerminalType else { return nil }
        return Entity(id: descriptor[3], controls: controls(descriptor, sizeAt: 14))
    }

    /// bUnitID at 3, bControlSize at 7, then bmControls.
    private static func processingUnit(_ descriptor: [UInt8]) -> Entity? {
        guard descriptor[2] == processingUnitSubtype, descriptor.count >= 8 else { return nil }
        return Entity(id: descriptor[3], controls: controls(descriptor, sizeAt: 7))
    }

    private static func controls(_ descriptor: [UInt8], sizeAt index: Int) -> [UInt8] {
        let size = min(Int(descriptor[index]), descriptor.count - index - 1)
        return Array(descriptor[(index + 1)..<(index + 1 + size)])
    }

    public func entity(for control: UVCControl) -> Entity? {
        control.entity == .cameraTerminal ? cameraTerminal : processingUnit
    }

    /// The controls the camera says it has.
    public var controls: [UVCControl] {
        UVCControl.allCases.filter { entity(for: $0)?.has(bit: $0.descriptorBit) == true }
    }
}

/// Which USB device a camera is. macOS names USB cameras by where they're plugged in and what
/// they are, so a camera can be matched to its USB device without asking the device anything.
public struct UVCDeviceIdentity: Sendable, Equatable {
    public var vendorID: Int
    public var productID: Int

    /// Reads a model ID like "UVC Camera VendorID_4057 ProductID_148". Nil for cameras that
    /// aren't USB, like the built-in one on Apple silicon.
    public init?(modelID: String) {
        func number(after label: String) -> Int? {
            guard let range = modelID.range(of: label) else { return nil }
            return Int(modelID[range.upperBound...].prefix { $0.isNumber })
        }
        guard let vendor = number(after: "VendorID_"), let product = number(after: "ProductID_") else { return nil }
        vendorID = vendor
        productID = product
    }

    /// A USB camera's unique ID starts with its USB location in hex, like "0x14200000fd9...".
    public static func uniqueID(_ uniqueID: String, isAt locationID: Int) -> Bool {
        uniqueID.lowercased().hasPrefix("0x" + String(locationID, radix: 16))
    }
}
