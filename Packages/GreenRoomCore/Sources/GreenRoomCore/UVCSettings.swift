import Foundation

/// Sends one control request to a camera. The real one goes over USB; tests use a fake.
public protocol UVCTransport {
    /// The bytes the camera answered with, or empty data after a write it accepted. Nil when
    /// the camera refused the request or didn't answer.
    func send(_ request: UVCRequest) -> Data?
}

/// One camera control as `greenroom camera` shows it, in everyday units.
public struct UVCControlReading: Codable, Sendable, Equatable {
    public var name: String
    /// Milliseconds for exposure, Kelvin for white balance, the camera's own scale for the rest.
    public var value: Double?
    public var minimum: Double?
    public var maximum: Double?
    public var step: Double?
    public var unit: String?
    /// For the two switches: whether the camera is choosing for itself.
    public var automatic: Bool?

    /// "exposure: 15.6 ms (0.1 to 500)" or "exposure-mode: auto".
    public var text: String {
        if let automatic {
            let exposure = name == UVCControl.exposureMode.rawValue
            return "\(name): \(automatic ? (exposure ? "auto" : "on") : (exposure ? "manual" : "off"))"
        }
        let unitText = unit.map { " \($0)" } ?? ""
        var line = "\(name): \(value.map(Self.plain) ?? "?")\(unitText)"
        if let minimum, let maximum { line += " (\(Self.plain(minimum)) to \(Self.plain(maximum)))" }
        return line
    }

    /// Whole numbers without a trailing ".0".
    static func plain(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}

public enum UVCSetError: Error, Sendable, Equatable {
    /// The camera doesn't have this control.
    case unsupported(UVCControl)
    case badValue(UVCControl)
    /// The camera has the control but didn't take the change.
    case refused(UVCControl)

    public var message: String {
        switch self {
        case .unsupported(let control): "This camera doesn't offer \(control.rawValue)."
        case .refused(let control): "The camera didn't accept the change to \(control.rawValue)."
        case .badValue(.exposureMode): "exposure-mode takes auto or manual."
        case .badValue(.whiteBalanceAuto): "white-balance-auto takes on or off."
        case .badValue(.exposure): "exposure takes milliseconds, like 16.7."
        case .badValue(.whiteBalance): "white-balance takes Kelvin, like 4500."
        case .badValue(let control): "\(control.rawValue) takes a whole number."
        }
    }
}

/// Reads and changes one camera's controls through a transport. All the deciding happens
/// here, so the part that touches USB only has to carry bytes.
public struct UVCCameraControls {
    public let topology: UVCTopology
    let transport: any UVCTransport

    public init(topology: UVCTopology, transport: any UVCTransport) {
        self.topology = topology
        self.transport = transport
    }

    /// Every control the camera says it has and answers for.
    public func readings() -> [UVCControlReading] {
        topology.controls.compactMap(read)
    }

    public func read(_ control: UVCControl) -> UVCControlReading? {
        guard let current = get(.getCurrent, control) else { return nil }
        var reading = UVCControlReading(name: control.rawValue)
        switch control {
        case .exposureMode: reading.automatic = UVCExposureMode.isAutomatic(current)
        case .whiteBalanceAuto: reading.automatic = current != 0
        default:
            reading.value = Self.shown(current, control)
            if let range = range(control) {
                reading.minimum = Self.shown(range.minimum, control)
                reading.maximum = Self.shown(range.maximum, control)
                reading.step = range.step > 0 ? Self.shown(range.step, control) : nil
            }
            reading.unit = control == .exposure ? "ms" : control == .whiteBalance ? "K" : nil
        }
        return reading
    }

    /// Changes a control to what the person typed, and returns what the camera then reports.
    /// Setting exposure or white balance by hand first turns off the camera's own choosing,
    /// or the camera would change it straight back.
    public func set(_ control: UVCControl, to text: String) throws -> UVCControlReading {
        guard read(control) != nil else { throw UVCSetError.unsupported(control) }
        let value = try rawValue(control, from: text)
        if let auto = control.automaticSwitch, read(auto)?.automatic == true {
            try write(auto, rawValue(auto, from: "off"))
        }
        try write(control, value)
        guard let after = read(control) else { throw UVCSetError.refused(control) }
        return after
    }

    /// Exposure is shown in milliseconds; everything else as the camera counts it.
    static func shown(_ value: Int, _ control: UVCControl) -> Double {
        control == .exposure ? UVCExposureTime.milliseconds(units: value) : Double(value)
    }

    /// "auto", "on", "manual", "off", and the like.
    static func flag(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "auto", "on", "true", "1": true
        case "manual", "off", "false", "0": false
        default: nil
        }
    }

    func rawValue(_ control: UVCControl, from text: String) throws -> Int {
        switch control {
        case .exposureMode:
            guard let automatic = Self.flag(text) else { throw UVCSetError.badValue(control) }
            // GET_RES on this control answers with the modes the camera has, as bits.
            guard let supported = get(.getResolution, control),
                  let mode = UVCExposureMode.mode(automatic: automatic, supported: supported) else {
                throw UVCSetError.unsupported(control)
            }
            return mode
        case .whiteBalanceAuto:
            guard let automatic = Self.flag(text) else { throw UVCSetError.badValue(control) }
            return automatic ? 1 : 0
        case .exposure:
            guard let milliseconds = Double(text), milliseconds > 0 else { throw UVCSetError.badValue(control) }
            return clamped(UVCExposureTime.units(milliseconds: milliseconds), control)
        default:
            guard let value = Int(text) else { throw UVCSetError.badValue(control) }
            return clamped(value, control)
        }
    }

    private func clamped(_ value: Int, _ control: UVCControl) -> Int {
        range(control)?.clamp(value) ?? value
    }

    func range(_ control: UVCControl) -> UVCRange? {
        guard let minimum = get(.getMinimum, control), let maximum = get(.getMaximum, control) else { return nil }
        return UVCRange(minimum: minimum, maximum: maximum, step: get(.getResolution, control) ?? 0)
    }

    /// Nil when the camera doesn't list the control or doesn't answer for it.
    func get(_ code: UVCRequestCode, _ control: UVCControl) -> Int? {
        guard let entity = topology.entity(for: control), entity.has(bit: control.descriptorBit) else { return nil }
        let request = UVCRequest.read(code, control, entity: entity.id, interface: topology.interface)
        return transport.send(request).flatMap(control.decode)
    }

    private func write(_ control: UVCControl, _ value: Int) throws {
        guard let entity = topology.entity(for: control),
              transport.send(.set(control, to: value, entity: entity.id, interface: topology.interface)) != nil else {
            throw UVCSetError.refused(control)
        }
    }
}
