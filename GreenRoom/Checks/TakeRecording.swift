import AppKit
import GreenRoomCore
import Observation

/// "Record a take": records with OBS or with Green Room's own recorder, then checks the file
/// and keeps the report. Nothing records until `start`, and the file stays where it was saved.
@MainActor
@Observable
final class TakeRecording {
    enum Phase: Equatable {
        case idle
        case starting
        case recording(since: Date)
        /// Stopping the recorder, then reading the file back.
        case finishing
    }

    static let obsKey = "takesUseOBS"

    /// Off by default: Green Room records the take itself.
    static var usesOBS: Bool {
        get { UserDefaults.standard.bool(forKey: obsKey) }
        set { UserDefaults.standard.set(newValue, forKey: obsKey) }
    }

    private(set) var phase = Phase.idle
    /// The last take: its file, and its report if the file could be read.
    private(set) var take: Take?
    /// Why the last take didn't start or didn't finish.
    private(set) var error: String?
    @ObservationIgnored private var recorder: TakeRecorder?
    @ObservationIgnored private var recording: URL?
    /// Stop was asked for before the recorder had started.
    @ObservationIgnored private var stopsOnceStarted = false

    var report: TakeReport? { take?.report }
    var file: URL? { take.map { URL(fileURLWithPath: $0.file) } }

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    func toggle(microphone: Device?, camera: Device?) {
        if phase == .idle {
            start(microphone: microphone, camera: camera)
        } else {
            stop()
        }
    }

    /// With OBS, the devices are whatever OBS's scene uses; these are for Green Room's recorder.
    func start(microphone: Device?, camera: Device?) {
        guard phase == .idle else { return }
        phase = .starting
        take = nil
        error = nil
        let recorder = Self.usesOBS ? nil : TakeRecorder(microphone: microphone, camera: camera)
        Task {
            do {
                if let recorder {
                    recording = try await recorder.start()
                } else {
                    try await OBSSession.startRecording()
                }
                self.recorder = recorder
                phase = .recording(since: .now)
                if stopsOnceStarted { stop() }
            } catch {
                self.error = error.localizedDescription
                phase = .idle
            }
            stopsOnceStarted = false
        }
    }

    /// Stops, then checks the take. Safe to call when the window closes, whatever the phase.
    func stop() {
        if phase == .starting { stopsOnceStarted = true }
        guard isRecording else { return }
        phase = .finishing
        let recorder = recorder
        let file = recording
        self.recorder = nil
        recording = nil
        Task {
            do {
                if let recorder, let file {
                    try await recorder.stop()
                    take = await TakeReader.take(file, recorder: .greenRoom)
                } else {
                    let path = try await OBSSession.stopRecording()
                    take = await TakeReader.take(URL(fileURLWithPath: path), recorder: .obs)
                }
            } catch {
                self.error = error.localizedDescription
            }
            phase = .idle
        }
    }

    func showInFinder() {
        guard let file else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}
