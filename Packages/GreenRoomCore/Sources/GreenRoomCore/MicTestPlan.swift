import Foundation

extension Device {
    /// Whether Green Room may open this mic without you picking it. Opening a Bluetooth headset's
    /// mic drops it into call quality, and the iPhone mic wakes the phone, so those are only
    /// opened when you choose them. The panel's Compare list and the mic test share this rule.
    public var isSafeToOpenUnasked: Bool {
        transport != .bluetooth && transport != .continuity
    }
}

/// Which mics a test records, and in how many takes. Mics in one take record at the same
/// moment, so they hear the identical performance. Each further take means saying it again.
public struct MicTestPlan: Sendable, Equatable {
    public var takes: [[Device]]

    public enum Problem: Error, Equatable {
        /// Nothing to record: no mic is connected, or every one is hidden, Bluetooth, or an iPhone.
        case noMics
        case unknown(name: String, connected: [String])
    }

    public init(takes: [[Device]]) {
        self.takes = takes
    }

    public var mics: [Device] { takes.flatMap { $0 } }

    /// - Parameters:
    ///   - mics: every connected mic, under the names you gave them.
    ///   - hidden: IDs of devices hidden from the pickers. They're left out unless named.
    ///   - requested: names to record instead of the default, matched without regard to case.
    ///     Naming a mic is the only way to record a hidden, Bluetooth, or iPhone mic.
    ///   - sequential: record every mic in its own take, for when each one needs to sit in
    ///     front of you in turn.
    public static func make(
        mics: [Device], hidden: Set<String> = [], requested: [String] = [], sequential: Bool = false
    ) throws -> MicTestPlan {
        let names = requested.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var chosen: [Device] = []
        if names.isEmpty {
            chosen = mics.filter { !hidden.contains($0.id) && $0.isSafeToOpenUnasked }
        } else {
            for name in names {
                let matches = mics.filter { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
                guard !matches.isEmpty else { throw Problem.unknown(name: name, connected: mics.map(\.name)) }
                chosen += matches.filter { !chosen.contains($0) }
            }
        }
        guard !chosen.isEmpty else { throw Problem.noMics }
        if sequential { return MicTestPlan(takes: chosen.map { [$0] }) }
        // The mics that are safe to open share the first take. A headset or phone mic gets a
        // take to itself, so its switch into call mode can't land in the middle of the others.
        let together = chosen.filter(\.isSafeToOpenUnasked)
        let alone = chosen.filter { !$0.isSafeToOpenUnasked }
        return MicTestPlan(takes: (together.isEmpty ? [] : [together]) + alone.map { [$0] })
    }
}
