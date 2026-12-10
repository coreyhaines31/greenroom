import Foundation

/// What an Elgato Key Light, Key Light Air, or Ring Light is set to, as its local API on port
/// 9123 sends and takes it. Field names match the `elgato` Python library and Home Assistant.
public struct ElgatoLightState: Codable, Sendable, Equatable {
    public var isOn: Bool
    /// Percent. The lights don't go below 3.
    public var brightness: Int
    /// Color temperature in mireds, 143 (about 7000 K) to 344 (about 2900 K). Nil for a Light
    /// Strip showing a color, which has a hue instead and is left alone.
    public var temperature: Int?

    public static let brightnessRange = 3...100
    public static let temperatureRange = 143...344

    public init(isOn: Bool, brightness: Int, temperature: Int?) {
        self.isOn = isOn
        self.brightness = brightness
        self.temperature = temperature
    }

    enum CodingKeys: String, CodingKey {
        case isOn = "on", brightness, temperature
    }

    /// The light sends and expects `on` as 0 or 1, not true or false.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isOn = try values.decode(Int.self, forKey: .isOn) != 0
        brightness = try values.decode(Int.self, forKey: .brightness)
        temperature = try values.decodeIfPresent(Int.self, forKey: .temperature)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(isOn ? 1 : 0, forKey: .isOn)
        try values.encode(brightness, forKey: .brightness)
        try values.encodeIfPresent(temperature, forKey: .temperature)
    }

    /// The same state with every value inside what the light accepts.
    public var clamped: ElgatoLightState {
        ElgatoLightState(
            isOn: isOn, brightness: Self.clamp(brightness, to: Self.brightnessRange),
            temperature: temperature.map { Self.clamp($0, to: Self.temperatureRange) }
        )
    }

    static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// Mireds are a million over Kelvin, so a higher Kelvin is a lower number here.
    public static func temperature(kelvin: Int) -> Int {
        guard kelvin > 0 else { return temperatureRange.upperBound }
        return clamp(Int((1_000_000 / Double(kelvin)).rounded()), to: temperatureRange)
    }

    /// Rounded to 50 K, the steps Elgato's own app shows, so 143 reads as 7000 K and 344 as 2900 K.
    public static func kelvin(temperature: Int) -> Int {
        let exact = 1_000_000 / Double(clamp(temperature, to: temperatureRange))
        return Int((exact / 50).rounded()) * 50
    }

    /// Brightness and color as people say them, for the command line and the panel.
    public var setting: LightSetting {
        LightSetting(isOn: isOn, brightness: brightness, kelvin: temperature.map(Self.kelvin(temperature:)))
    }
}

/// A light's state in everyday units: percent and Kelvin.
public struct LightSetting: Codable, Sendable, Equatable {
    public var isOn: Bool
    public var brightness: Int
    public var kelvin: Int?

    enum CodingKeys: String, CodingKey {
        case isOn = "on", brightness, kelvin
    }

    /// "On · 40% · 4500 K", or "Off".
    public var text: String {
        guard isOn else { return "Off" }
        return (["On", "\(brightness)%"] + (kelvin.map { ["\($0) K"] } ?? [])).joined(separator: " · ")
    }
}

/// The body of `GET` and `PUT /elgato/lights`. Every light Green Room controls reports one.
struct ElgatoLights: Codable, Equatable {
    var numberOfLights: Int
    var lights: [ElgatoLightState]

    init(_ state: ElgatoLightState) {
        numberOfLights = 1
        lights = [state]
    }
}

/// `GET /elgato/accessory-info`. The serial number and MAC address it also sends are never read.
public struct ElgatoAccessoryInfo: Decodable, Sendable, Equatable {
    /// The model, like "Elgato Key Light Air".
    public var productName: String
    /// The name given in Elgato's app. Empty until someone names the light.
    public var displayName: String

    public init(productName: String, displayName: String) {
        self.productName = productName
        self.displayName = displayName
    }

    enum CodingKeys: String, CodingKey {
        case productName, displayName
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        productName = try values.decodeIfPresent(String.self, forKey: .productName) ?? "Elgato light"
        displayName = try values.decodeIfPresent(String.self, forKey: .displayName) ?? ""
    }
}

public enum ElgatoError: Error, Sendable, Equatable {
    /// The light answered, but not with 200.
    case status(Int)
    /// The answer wasn't the JSON a light sends.
    case unreadable
    case timedOut
    case unreachable(String)

    public var message: String {
        switch self {
        case .status(let code): "The light answered with an error (HTTP \(code))."
        case .unreadable: "The light sent an answer Green Room couldn't read."
        case .timedOut: "The light didn't answer in time."
        case .unreachable(let reason): "Couldn't reach the light: \(reason)"
        }
    }
}

/// One light. The real client talks HTTP over the local network; tests use a fake.
public protocol ElgatoLightClient: Sendable {
    func info() async throws -> ElgatoAccessoryInfo
    func state() async throws -> ElgatoLightState
    /// Returns the state the light reports after the change, which is what it really did.
    func set(_ state: ElgatoLightState) async throws -> ElgatoLightState
}

/// Speaks the light's HTTP API through whatever sends one request and returns one response,
/// so the requests and the reading of answers are tested without a network.
public struct ElgatoHTTPClient: ElgatoLightClient {
    public typealias Send = @Sendable (HTTPRequest) async throws -> HTTPResponse

    let host: String
    let send: Send

    /// - Parameter host: goes in the Host header, like "192.168.1.20:9123".
    public init(host: String, send: @escaping Send) {
        self.host = host
        self.send = send
    }

    public func info() async throws -> ElgatoAccessoryInfo {
        let response = try await send(HTTPRequest(method: "GET", path: "/elgato/accessory-info", host: host))
        return try Self.decode(ElgatoAccessoryInfo.self, from: response)
    }

    public func state() async throws -> ElgatoLightState {
        let response = try await send(HTTPRequest(method: "GET", path: "/elgato/lights", host: host))
        return try Self.firstLight(response)
    }

    public func set(_ state: ElgatoLightState) async throws -> ElgatoLightState {
        let body = try JSONEncoder().encode(ElgatoLights(state.clamped))
        let request = HTTPRequest(
            method: "PUT", path: "/elgato/lights", host: host, body: body, contentType: "application/json"
        )
        let response = try await send(request)
        // Lights answer a change with their new state. If one ever doesn't, ask it.
        if response.status == 200, (try? Self.firstLight(response)) == nil { return try await self.state() }
        return try Self.firstLight(response)
    }

    static func firstLight(_ response: HTTPResponse) throws -> ElgatoLightState {
        guard let state = try decode(ElgatoLights.self, from: response).lights.first else {
            throw ElgatoError.unreadable
        }
        return state
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from response: HTTPResponse) throws -> Value {
        guard response.status == 200 else { throw ElgatoError.status(response.status) }
        guard let value = try? JSONDecoder().decode(type, from: response.body) else { throw ElgatoError.unreadable }
        return value
    }
}

/// Where a light is when Bonjour can't find it: `--host` on the command line.
public struct ElgatoAddress: Sendable, Equatable {
    public var host: String
    public var port: Int

    public static let defaultPort = 9123

    public init(host: String, port: Int = ElgatoAddress.defaultPort) {
        self.host = host
        self.port = port
    }

    /// Reads "192.168.1.20", "key-light.local:9123", or "[fe80::1]:9123". Nil when there's no
    /// host or the port isn't a port.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        var host = trimmed
        var portText: String?
        if trimmed.hasPrefix("[") {
            // IPv6 in brackets, so its colons aren't mistaken for the port.
            guard let close = trimmed.firstIndex(of: "]") else { return nil }
            host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else { return nil }
                portText = String(rest.dropFirst())
            }
        } else if trimmed.filter({ $0 == ":" }).count == 1, let colon = trimmed.firstIndex(of: ":") {
            host = String(trimmed[..<colon])
            portText = String(trimmed[trimmed.index(after: colon)...])
        }
        var port = Self.defaultPort
        if let portText {
            guard let value = Int(portText), (1...65_535).contains(value) else { return nil }
            port = value
        }
        guard !host.isEmpty, !host.contains(" "), !host.contains("/") else { return nil }
        self.init(host: host, port: port)
    }

    /// For the Host header. IPv6 goes in brackets, without the interface a link-local
    /// address carries after "%".
    public var authority: String {
        let bare = host.split(separator: "%").first.map(String.init) ?? host
        return bare.contains(":") ? "[\(bare)]:\(port)" : "\(bare):\(port)"
    }
}

/// One light as `greenroom lights` and the panel show it.
public struct LightListing: Codable, Sendable, Equatable {
    public var name: String
    public var model: String
    public var isOn: Bool
    public var brightness: Int
    public var kelvin: Int?

    enum CodingKeys: String, CodingKey {
        case name, model, isOn = "on", brightness, kelvin
    }

    public init(name: String, model: String, state: ElgatoLightState) {
        self.name = name
        self.model = model
        isOn = state.isOn
        brightness = state.brightness
        kelvin = state.setting.kelvin
    }

    public var setting: LightSetting { LightSetting(isOn: isOn, brightness: brightness, kelvin: kelvin) }

    /// The name given in Elgato's app, or else the model. The name a light announces on the
    /// network isn't used, because it ends in part of the light's hardware address.
    public static func name(info: ElgatoAccessoryInfo) -> String {
        let given = info.displayName.trimmingCharacters(in: .whitespaces)
        return given.isEmpty ? info.productName : given
    }

    /// Tells lights with the same name apart by adding 2, 3, and so on to the later ones.
    public static func distinct(_ names: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return names.map { name in
            let count = seen[name.lowercased(), default: 0] + 1
            seen[name.lowercased()] = count
            return count == 1 ? name : "\(name) \(count)"
        }
    }

    /// Whether a name typed on the command line means this light. "all" means every light.
    public static func name(_ name: String, matches typed: String) -> Bool {
        typed.lowercased() == "all" || name.lowercased() == typed.lowercased()
    }
}

/// A light that answered: what it's called, what it's set to, and how to reach it again.
public struct ConnectedLight: Sendable {
    public var name: String
    public let model: String
    public var state: ElgatoLightState
    public let client: any ElgatoLightClient

    public init(name: String, model: String, state: ElgatoLightState, client: any ElgatoLightClient) {
        self.name = name
        self.model = model
        self.state = state
        self.client = client
    }

    /// Asks a light who it is and what it's set to.
    public static func connect(_ client: any ElgatoLightClient) async throws -> ConnectedLight {
        let info = try await client.info()
        let state = try await client.state()
        return ConnectedLight(
            name: LightListing.name(info: info), model: info.productName, state: state, client: client
        )
    }

    /// The same lights, with any that share a name numbered so each can be asked for.
    public static func distinctlyNamed(_ lights: [ConnectedLight]) -> [ConnectedLight] {
        zip(lights, LightListing.distinct(lights.map(\.name))).map { light, name in
            var named = light
            named.name = name
            return named
        }
    }

    public var listing: LightListing { LightListing(name: name, model: model, state: state) }
}

/// What `greenroom lights set` was asked to change. Anything left nil stays as it is.
public struct LightChange: Sendable, Equatable {
    public var brightness: Int?
    public var kelvin: Int?
    public var isOn: Bool?

    public init(brightness: Int? = nil, kelvin: Int? = nil, isOn: Bool? = nil) {
        self.brightness = brightness
        self.kelvin = kelvin
        self.isOn = isOn
    }

    public var isEmpty: Bool { brightness == nil && kelvin == nil && isOn == nil }

    public func applied(to state: ElgatoLightState) -> ElgatoLightState {
        var changed = state
        if let brightness { changed.brightness = brightness }
        if let kelvin { changed.temperature = ElgatoLightState.temperature(kelvin: kelvin) }
        if let isOn { changed.isOn = isOn }
        return changed.clamped
    }
}
