import AppKit
import GreenRoomCore
import Observation

/// "Record a test": records the same few seconds on every mic in the Compare list and saves
/// the clips with their measurements, so you can hear the difference or hand them to an AI.
/// Unlike Hear Yourself, this one keeps what it records: that's the point of it.
@MainActor
@Observable
final class MicTest {
    enum Phase: Equatable {
        case idle
        /// Waiting for the mics of this take to start sending audio.
        case opening(take: Int, total: Int, mics: String)
        case recording(secondsLeft: Int)
        case saving
    }

    private(set) var phase = Phase.idle
    /// The last test that finished, until the next one does.
    private(set) var result: MicTestStore.Entry?
    /// Why the last attempt saved nothing.
    private(set) var problem: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var countdown: Task<Void, Never>?

    nonisolated static let seconds = MicTestSession.defaultSeconds
    nonisolated static let pauseSeconds = 3

    var isRunning: Bool { phase != .idle }

    func start(_ plan: MicTestPlan) {
        guard phase == .idle else { return }
        problem = nil
        phase = .opening(take: 1, total: plan.takes.count, mics: Self.names(plan.takes.first ?? []))
        task = Task { [weak self] in await self?.run(plan) }
    }

    /// Stops a test in progress without saving it. The recorder closes its mics within a moment.
    func cancel() {
        task?.cancel()
        countdown?.cancel()
    }

    /// Opens the test's folder in Finder, ready to drag into a chat.
    func reveal() {
        guard let result else { return }
        NSWorkspace.shared.open(result.folder)
    }

    private func run(_ plan: MicTestPlan) async {
        defer {
            countdown?.cancel()
            phase = .idle
        }
        var takes: [MicTestRecording] = []
        for (index, devices) in plan.takes.enumerated() {
            phase = .opening(take: index + 1, total: plan.takes.count, mics: Self.names(devices))
            // A moment to read that the phrase needs saying again before the count restarts.
            if index > 0 { try? await Task.sleep(for: .seconds(Self.pauseSeconds)) }
            if Task.isCancelled { return }
            let seconds = Double(Self.seconds)
            let recording = await MicClipRecorder.record(devices, seconds: seconds, take: index + 1) { [weak self] in
                await self?.startCountdown()
            }
            takes.append(recording)
            countdown?.cancel()
            if Task.isCancelled { return }
        }
        let recording = MicTestRecording.joining(takes)
        guard !recording.clips.isEmpty else {
            problem = recording.failures.first.map { "Couldn't record \($0.name). \($0.reason)" }
                ?? "Nothing was recorded."
            return
        }
        phase = .saving
        // Measuring a few clips takes a moment, so it stays off the main thread.
        let saved = await Task.detached { try? MicTestStore.standard.save(recording) }.value
        if let saved {
            result = saved
        } else {
            problem = "Couldn't save the test."
        }
    }

    /// Called once every mic of the take is sending audio: the moment to start talking.
    private func startCountdown() {
        countdown?.cancel()
        countdown = Task { [weak self] in
            for left in stride(from: Self.seconds, to: 0, by: -1) {
                self?.phase = .recording(secondsLeft: left)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
        }
    }

    private static func names(_ devices: [Device]) -> String {
        devices.map(\.name).joined(separator: ", ")
    }
}

#if DEBUG
extension MicTest {
    /// A test that already finished, for `--render-compare`.
    static func finished(_ entry: MicTestStore.Entry) -> MicTest {
        let test = MicTest()
        test.result = entry
        return test
    }
}
#endif
