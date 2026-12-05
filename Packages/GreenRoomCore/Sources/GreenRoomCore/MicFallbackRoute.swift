import Foundation

public struct MicFallbackRoute: Codable, Equatable, Sendable {
    public let sourceID: String
    public let fallbackID: String
    private static let key = "micFallbackRoute"

    public init(sourceID: String, fallbackID: String) {
        self.sourceID = sourceID
        self.fallbackID = fallbackID
    }

    public func isActive(in snapshot: Snapshot) -> Bool {
        snapshot.active(.microphone)?.id == fallbackID && snapshot.contains(fallbackID, kind: .microphone)
    }

    public static func load(_ defaults: UserDefaults) -> Self? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    public static func save(_ route: Self?, to defaults: UserDefaults) {
        guard let route else { defaults.removeObject(forKey: key); return }
        if let data = try? JSONEncoder().encode(route) { defaults.set(data, forKey: key) }
    }
}

/// Recovery must last through several reads, so one stray sample cannot switch the mic back.
public struct MicRecoveryCheck {
    private var signalSince: TimeInterval?

    public init() {}

    public mutating func observe(hasSignal: Bool?, now: TimeInterval) -> Bool {
        guard hasSignal == true else { signalSince = nil; return false }
        if signalSince == nil { signalSince = now }
        return signalSince.map { now - $0 >= 2 } ?? false
    }
}
