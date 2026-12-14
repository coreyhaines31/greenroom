import AVFoundation
import Foundation
import GreenRoomCore

/// `greenroom camera`: reads and changes a USB webcam's own settings, like exposure and white
/// balance, which macOS doesn't offer for external cameras. They go to the camera over USB, so
/// they apply in every app until the camera is unplugged or another app changes them.
enum CameraCommand {
    static let usage = """
        Usage: greenroom camera [--camera NAME] [--json]
               greenroom camera set CONTROL VALUE [--camera NAME] [--json]

          Controls   brightness, contrast, saturation, gain (numbers on the camera's own scale)
                     white-balance (Kelvin) and white-balance-auto (on or off)
                     exposure (milliseconds) and exposure-mode (auto or manual)

        """

    struct Output: Encodable {
        let camera: String
        let controls: [UVCControlReading]
    }

    /// A camera's name and its controls.
    struct Opened {
        let name: String
        let controls: UVCCameraControls
    }

    static func run(_ arguments: [String], json: Bool) {
        switch arguments.first {
        case "set": set(Array(arguments.dropFirst()), json: json)
        case nil, "--camera": show(open(arguments), json: json)
        default: fail(usage)
        }
    }

    static func show(_ camera: Opened, json: Bool) {
        let readings = camera.controls.readings()
        guard !readings.isEmpty else { fail("\(camera.name) didn't answer for any of its settings.") }
        write(readings, for: camera, json: json)
    }

    static func set(_ arguments: [String], json: Bool) {
        guard arguments.count >= 2, let control = UVCControl(rawValue: arguments[0]) else { fail(usage) }
        let camera = open(arguments)
        do {
            write([try camera.controls.set(control, to: arguments[1])], for: camera, json: json)
        } catch {
            fail((error as? UVCSetError)?.message ?? "The camera didn't accept the change.")
        }
    }

    static func write(_ readings: [UVCControlReading], for camera: Opened, json: Bool) {
        if json {
            printJSON(Output(camera: camera.name, controls: readings))
        } else {
            print(camera.name)
            readings.forEach { print("  \($0.text)") }
        }
    }

    /// The camera named with --camera, or else the one macOS suggests to apps when it's a USB
    /// webcam, or else the first USB webcam. Ends the command when there's none.
    static func open(_ arguments: [String]) -> Opened {
        let cameras = Cameras.captureDevices()
        if let wanted = option("--camera", in: arguments) {
            guard let match = cameras.first(where: { $0.localizedName.lowercased() == wanted.lowercased() }) else {
                fail("No camera named \"\(wanted)\". Run `greenroom devices` to see them.")
            }
            guard let usb = UVCCamera(match) else {
                fail("\(match.localizedName) doesn't offer its settings over USB. Only USB webcams do.")
            }
            return Opened(name: match.localizedName, controls: usb.controls)
        }
        let preferred = AVCaptureDevice.systemPreferredCamera
        let ordered = (preferred.map { [$0] } ?? []) + cameras.filter { $0.uniqueID != preferred?.uniqueID }
        for camera in ordered {
            if let usb = UVCCamera(camera) { return Opened(name: camera.localizedName, controls: usb.controls) }
        }
        fail("No USB webcam found. Built-in cameras and iPhones don't offer these settings.")
    }
}
