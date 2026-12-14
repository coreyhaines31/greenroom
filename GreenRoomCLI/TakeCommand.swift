import Foundation
import GreenRoomCore

/// `greenroom take`: records a take and says how it came out, so an agent can adjust the mic
/// or the lights and try again. Recording only ever starts from `take record`.
enum TakeCommand {
    static let usage = """
        Usage: greenroom take record --seconds N [--obs] [--no-camera] [--json]
               greenroom take evaluate FILE [--json]

          record     Records N seconds of your camera and mic to Movies › Green Room, then checks the take
                     --obs records with OBS instead; --no-camera records the mic alone
          evaluate   Checks a recording you already have (MP4 or MOV)

        """

    static func run(_ arguments: [String], json: Bool, snapshot: Snapshot) async {
        switch arguments.first {
        case "record":
            await record(Array(arguments.dropFirst()), json: json, snapshot: snapshot)
        case "evaluate":
            await evaluate(Array(arguments.dropFirst()), json: json)
        default:
            fail(usage)
        }
    }

    static func record(_ arguments: [String], json: Bool, snapshot: Snapshot) async {
        guard let raw = option("--seconds", in: arguments), let seconds = Double(raw), seconds >= 1 else {
            fail("take record needs --seconds with a number of 1 or more, like --seconds 10.")
        }
        let take: Take
        do {
            if arguments.contains("--obs") {
                try await OBSSession.startRecording()
                await wait(seconds, json: json, recorder: .obs)
                let path = try await OBSSession.stopRecording()
                take = await TakeReader.take(URL(fileURLWithPath: path), recorder: .obs)
            } else {
                let camera = arguments.contains("--no-camera")
                    ? nil : snapshot.active(.camera) ?? snapshot.devices(.camera).first
                let recorder = TakeRecorder(microphone: snapshot.active(.microphone), camera: camera)
                let file = try await recorder.start()
                await wait(seconds, json: json, recorder: .greenRoom)
                try await recorder.stop()
                take = await TakeReader.take(file, recorder: .greenRoom)
            }
        } catch {
            fail(error.localizedDescription)
        }
        show(take, json: json)
    }

    static func evaluate(_ arguments: [String], json: Bool) async {
        guard let path = arguments.first(where: { !$0.hasPrefix("--") }) else {
            fail("take evaluate needs a file, like `greenroom take evaluate ~/Movies/take.mp4`.")
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        do {
            show(Take(file: url.path, recorder: nil, report: try await TakeReader.evaluate(url)), json: json)
        } catch {
            fail(error.localizedDescription)
        }
    }

    static func show(_ take: Take, json: Bool) {
        if json {
            printJSON(take)
        } else {
            print(take.text)
        }
    }

    /// Waits out the take. Control-C ends it early rather than quitting, so OBS isn't left
    /// recording and the file is finished properly.
    static func wait(_ seconds: Double, json: Bool, recorder: TakeSource) async {
        if !json {
            // On stderr, so stdout holds only the result.
            let count = Int(seconds.rounded())
            let length = count == 1 ? "1 second" : "\(count) seconds"
            let line = "Recording \(length) with \(recorder.title). Control-C stops early.\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        let sleeper = Task { try? await Task.sleep(for: .seconds(seconds)) }
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        interrupt.setEventHandler { sleeper.cancel() }
        interrupt.resume()
        _ = await sleeper.value
        interrupt.cancel()
        signal(SIGINT, SIG_DFL)
    }
}
