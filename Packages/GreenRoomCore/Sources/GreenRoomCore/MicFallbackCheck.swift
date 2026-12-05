import Foundation

/// Watches for complete signal loss, then requires a live alternate before allowing a switch.
public struct MicFallbackCheck {
    public enum Result: Equatable, Sendable {
        case monitoring, checkingFallback, ready, noFallback, fallbackUnavailable
    }

    public private(set) var result: Result = .monitoring
    private var lastSignal: TimeInterval
    private var checkingSince: TimeInterval?
    private let duration: TimeInterval

    public init(started: TimeInterval, bluetooth: Bool = false) {
        lastSignal = started
        duration = bluetooth ? 10 : 4
    }

    @discardableResult
    public mutating func observe(
        sourceHasSignal: Bool?, fallbackHasSignal: Bool?, fallbackAvailable: Bool, now: TimeInterval
    ) -> Result {
        if sourceHasSignal == true {
            lastSignal = now
            checkingSince = nil
            result = .monitoring
            return result
        }
        guard now - lastSignal >= duration else { return result }
        if result == .fallbackUnavailable, fallbackHasSignal == true {
            result = .ready
            return result
        }
        guard result == .monitoring || result == .checkingFallback else { return result }
        guard fallbackAvailable else { result = .noFallback; return result }
        if checkingSince == nil { checkingSince = now }
        if fallbackHasSignal == true {
            result = .ready
        } else if let checkingSince, now - checkingSince >= 4 {
            result = .fallbackUnavailable
        } else {
            result = .checkingFallback
        }
        return result
    }

    public static func candidate(in snapshot: Snapshot, hidden: Set<String>) -> Device? {
        snapshot.devices(.microphone).first {
            $0.transport == .builtIn && $0.id != snapshot.active(.microphone)?.id && !hidden.contains($0.id)
        }
    }
}
