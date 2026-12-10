import Foundation
import GreenRoomCore
import Observation

/// "Tune my lights" in the Record Preview: finds Elgato lights, then changes one setting at a
/// time while watching the face in the running preview, until it's well lit. Nothing here
/// touches the network until `start` is called, which only happens on a click.
@MainActor
@Observable
final class LightTuning {
    enum Phase: Equatable {
        case idle, searching, tuning, restoring
    }

    /// One change made to a light, for the list in the popover.
    struct Change: Identifiable, Equatable {
        let id: Int
        let light: String
        let step: LightTuner.Step

        var text: String { "\(light): \(step.before.text) → \(step.after.text)" }
    }

    private(set) var phase = Phase.idle
    /// One line about what's happening, or how the last run ended.
    private(set) var status: String?
    /// Every change made in the last run, oldest first.
    private(set) var changes: [Change] = []
    /// The lights found in the last run.
    private(set) var lights: [LightListing] = []
    /// No light announced itself, so the popover offers a place to type an address.
    private(set) var needsAddress = false
    /// Whether a light has been changed and not yet put back.
    private(set) var canRestore = false
    /// Lights as they were before Green Room first changed them, by name.
    @ObservationIgnored private var originals: [String: ConnectedLight] = [:]
    @ObservationIgnored private var found: [ConnectedLight] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastChange: Date?
    @ObservationIgnored private var lastRead = Date.distantPast

    /// How long a light takes to fade to a new setting and a camera on auto exposure takes to
    /// react. Measuring sooner would judge a change by a picture that's still moving.
    static let settle: TimeInterval = 1.2
    /// How long to wait for the preview to measure a frame before deciding it isn't running.
    static let patience: TimeInterval = 6
    /// While macOS is still asking about the local network, or was told no, the search can
    /// come back empty instead of refused, so the message covers both.
    static let noLights = "No Elgato lights found. Check that the light is on and on the same network as this Mac, "
        + "and that Green Room is on in System Settings › Privacy & Security › Local Network."

    var isRunning: Bool { phase != .idle }

    /// Looks for lights and tunes them against the frames `camera` measures.
    /// - Parameter host: a light's address typed by hand. Empty to find lights on their own.
    func start(camera: CameraSession, host: String = "") {
        guard !isRunning else { return }
        var address: ElgatoAddress?
        if !host.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let typed = ElgatoAddress(host) else {
                status = "That doesn't look like an address. Try one like 192.168.1.20."
                return
            }
            address = typed
        }
        changes = []
        phase = .searching
        status = "Looking for lights…"
        task = Task { [weak self] in await self?.run(camera: camera, address: address) }
    }

    /// Ends the run after the change in progress. Lights stay as they are; `restore` puts them back.
    func stop() {
        guard phase == .searching || phase == .tuning else { return }
        task?.cancel()
    }

    /// Sets every light Green Room changed back to how it was before the first change.
    func restore() {
        guard !isRunning, canRestore else { return }
        let lights = originals.values.sorted { $0.name < $1.name }
        phase = .restoring
        status = "Putting your lights back…"
        task = Task { [weak self] in
            var failed: [String] = []
            for light in lights {
                do {
                    _ = try await light.client.set(light.state)
                } catch {
                    failed.append(light.name)
                }
            }
            self?.restored(failed: failed)
        }
    }

    private func restored(failed: [String]) {
        originals = originals.filter { failed.contains($0.key) }
        canRestore = !originals.isEmpty
        changes = []
        finish(failed.isEmpty
            ? "Your lights are back as they were."
            : "Couldn't reach \(failed.joined(separator: ", ")) to put it back.")
    }

    private func run(camera: CameraSession, address: ElgatoAddress?) async {
        do {
            found = try await ElgatoNetwork.lights(at: address)
        } catch ElgatoNetwork.DiscoveryError.denied {
            needsAddress = true
            return finish("Green Room isn't allowed to look for lights. Allow it in System Settings › "
                + "Privacy & Security › Local Network.")
        } catch {
            needsAddress = true
            return finish((error as? ElgatoError)?.message ?? Self.noLights)
        }
        guard !Task.isCancelled else { return finish("Stopped.") }
        guard let first = found.first else {
            needsAddress = true
            return finish(Self.noLights)
        }
        needsAddress = false
        lights = found.map(\.listing)
        phase = .tuning
        status = "Watching your face and adjusting \(first.name)…"
        lastChange = nil
        lastRead = .now
        let session = LightTuningSession(
            measure: { [weak self] in await self?.measurement(from: camera) },
            onStep: { [weak self] name, step in await self?.record(name, step) }
        )
        let reports = await session.run(found)
        finish(Self.summary(reports, cancelled: Task.isCancelled))
    }

    /// The next frame the preview measures, once the last change has had time to settle. Nil
    /// when the run was stopped or the preview isn't measuring.
    private func measurement(from camera: CameraSession) async -> ShotMeasurement? {
        let earliest = max(lastChange?.addingTimeInterval(Self.settle) ?? .distantPast, lastRead)
        let deadline = max(earliest, .now).addingTimeInterval(Self.patience)
        while !Task.isCancelled, Date.now < deadline {
            if let reading = camera.reading(after: earliest) {
                lastRead = reading.time
                return reading.measurement
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    private func record(_ name: String, _ step: LightTuner.Step) {
        lastChange = .now
        // Kept from the first change only, so tuning twice still goes back to the start.
        if originals[name] == nil, let light = found.first(where: { $0.name == name }) {
            originals[name] = light
            canRestore = true
        }
        changes.append(Change(id: changes.count + 1, light: name, step: step))
        status = "Watching your face and adjusting \(name)…"
    }

    private func finish(_ message: String) {
        phase = .idle
        status = message
        task = nil
    }

    /// How the run ended, from the last light that had a turn.
    static func summary(_ reports: [LightTuningReport], cancelled: Bool) -> String {
        guard let last = reports.last else { return noLights }
        if last.stopped == .interrupted {
            return cancelled ? "Stopped." : "The camera preview isn't sending a picture to measure."
        }
        let changed = reports.filter { !$0.steps.isEmpty }.map { "\($0.light): \($0.ended.text)." }
        return ([last.message] + changed).joined(separator: " ")
    }
}
