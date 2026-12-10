import Foundation
import GreenRoomCore

/// `greenroom mic-test`: records the same speech on several mics and saves the clips with
/// their measurements, so you or an AI can compare them. `list` and `show` only read files.
enum MicTestCommand {
    static let usage = """
        Usage: greenroom mic-test <command> [--json]

          record     Records every mic at once and saves the clips, their measurements, and a
                     prompt to paste into an AI chat
                     --seconds N      how long to record (default \(MicTestSession.defaultSeconds))
                     --mics a,b,c     only these mics, by name. Naming a Bluetooth or iPhone mic
                                      is the only way to record it, and it gets a take of its own
                     --sequential     one mic at a time; you repeat the phrase for each
          list       Saved tests, newest first
          show NAME  One test's measurements and files. NAME is from `list`, or `latest`

        """

    static func run(_ arguments: [String], json: Bool, snapshot: Snapshot, names: DeviceNames) async {
        switch arguments.first {
        case "record":
            await record(Array(arguments.dropFirst()), json: json, snapshot: snapshot, names: names)
        case "list":
            list(json: json)
        case "show":
            show(Array(arguments.dropFirst()), json: json)
        case nil, "help", "--help", "-h":
            print(usage, terminator: "")
        default:
            fail("Unknown mic-test command: \(arguments[0])\n\n\(usage)")
        }
    }

    // MARK: record

    static func record(_ arguments: [String], json: Bool, snapshot: Snapshot, names: DeviceNames) async {
        let seconds = seconds(in: arguments)
        let plan = plan(arguments, snapshot: snapshot, names: names)
        guard await MicClipRecorder.requestAccess() else {
            fail("""
                Green Room can't use the microphone from here. Allow it for your terminal app in \
                System Settings › Privacy & Security › Microphone, then run this again.
                """)
        }
        var takes: [MicTestRecording] = []
        for (index, devices) in plan.takes.enumerated() {
            let mics = devices.map(\.name).joined(separator: ", ")
            if plan.takes.count > 1 {
                note("Take \(index + 1) of \(plan.takes.count): \(mics)")
                if index > 0 { waitForReturn("Press Return when you're ready to say the same thing again.") }
            } else {
                note("Recording \(mics)")
            }
            note("Opening…")
            let recording = await MicClipRecorder.record(devices, seconds: Double(seconds), take: index + 1) {
                note("Talk now. Recording for \(seconds) seconds…")
            }
            for failure in recording.failures { note("Couldn't record \(failure.name): \(failure.reason)") }
            takes.append(recording)
        }
        let recording = MicTestRecording.joining(takes)
        guard !recording.clips.isEmpty else { fail("Nothing was recorded.") }
        do {
            let entry = try MicTestStore.standard.save(recording)
            if json { printJSON(MicTestListing(entry)) } else { print(text(entry)) }
        } catch {
            fail("Couldn't save the test: \(error.localizedDescription)")
        }
    }

    static func seconds(in arguments: [String]) -> Int {
        guard let raw = option("--seconds", in: arguments) else { return MicTestSession.defaultSeconds }
        let allowed = MicTestSession.secondsAllowed
        guard let value = Int(raw), allowed.contains(value) else {
            let range = "\(allowed.lowerBound) to \(allowed.upperBound)"
            fail("--seconds needs a whole number from \(range), like --seconds 10.")
        }
        return value
    }

    static func plan(_ arguments: [String], snapshot: Snapshot, names: DeviceNames) -> MicTestPlan {
        if arguments.contains("--mics"), option("--mics", in: arguments) == nil {
            fail("--mics needs names separated by commas, like --mics \"Shure MV7,MacBook Pro Microphone\".")
        }
        let requested = option("--mics", in: arguments)?.components(separatedBy: ",") ?? []
        do {
            return try MicTestPlan.make(
                mics: snapshot.devices(.microphone), hidden: names.hidden, requested: requested,
                sequential: arguments.contains("--sequential")
            )
        } catch MicTestPlan.Problem.unknown(let name, let connected) {
            fail("No mic named \"\(name)\". Connected: \(connected.joined(separator: ", ")).")
        } catch {
            fail("""
                No mic to record. Bluetooth and iPhone mics are only recorded when you name them, \
                like --mics "AirPods Pro", because opening one drops a headset to call quality or wakes the phone.
                """)
        }
    }

    /// Progress goes to stderr, so `--json` output stays clean for whatever reads it.
    static func note(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    /// Only waits when a person is at the keyboard. A script goes straight on.
    static func waitForReturn(_ message: String) {
        guard isatty(STDIN_FILENO) != 0 else { return }
        note(message)
        _ = readLine()
    }

    // MARK: list and show

    static func list(json: Bool) {
        let entries = MicTestStore.standard.list()
        if json {
            printJSON(entries.map(MicTestListing.init))
        } else if entries.isEmpty {
            print("No mic tests yet. Run `greenroom mic-test record`, or click Compare in Green Room.")
        } else {
            for entry in entries { print(line(entry)) }
        }
    }

    static func show(_ arguments: [String], json: Bool) {
        guard let name = arguments.first(where: { !$0.hasPrefix("--") }) else {
            fail("Which test? Run `greenroom mic-test show latest`, or pick a name from `greenroom mic-test list`.")
        }
        guard let entry = MicTestStore.standard.load(name) else {
            fail("No mic test named \"\(name)\". Run `greenroom mic-test list` to see them.")
        }
        if json { printJSON(MicTestListing(entry)) } else { print(text(entry)) }
    }

    static func line(_ entry: MicTestStore.Entry) -> String {
        guard let session = entry.session else { return "\(entry.name)  (session.json can't be read)" }
        let when = session.recordedAt.formatted(date: .abbreviated, time: .shortened)
        let takes = session.simultaneous ? "same take" : "separate takes"
        let mics = session.clips.map(\.name).joined(separator: ", ")
        return "\(entry.name)  \(when)  \(Int(session.seconds.rounded())) s  \(takes)  \(mics)"
    }

    static func text(_ entry: MicTestStore.Entry) -> String {
        guard let session = entry.session else {
            return "\(entry.name): session.json can't be read. The files are in \(entry.folder.path)"
        }
        var lines = [line(entry), ""]
        for clip in session.clips {
            let metrics = clip.metrics
            var parts = [
                "speech \(decibels(metrics.speechDBFS))", "noise \(decibels(metrics.noiseFloorDBFS))",
                "signal-to-noise \(decibels(metrics.snrDB))", "peak \(decibels(metrics.truePeakDBFS))"
            ]
            if metrics.clippedSamples > 0 { parts.append("clipped \(metrics.clippedSamples) samples") }
            lines.append("  \(clip.name) · \(clip.transport.label)")
            lines.append("    \(parts.joined(separator: ", "))")
            lines.append("    \(clip.file), \(clip.matchedFile)")
        }
        for failure in session.failures { lines.append("  ! \(failure.name): \(failure.reason)") }
        lines += [
            "", "Folder: \(entry.folder.path)",
            "To ask an AI: attach the \"matched\" clips to a chat and paste in \(MicTestStore.promptFile)."
        ]
        return lines.joined(separator: "\n")
    }

    static func decibels(_ value: Double) -> String {
        String(format: "%.1f dB", value)
    }
}
