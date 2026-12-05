#if DEBUG
import AppKit
import GreenRoomCore
import SwiftUI

@MainActor
enum MicFallbackSample {
    /// Renders without starting device monitoring, opening audio inputs, or changing defaults.
    static func runIfRequested() -> Bool {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--render-mic-fallback"), index + 1 < arguments.count else {
            return false
        }
        let folder = arguments[index + 1]
        DispatchQueue.main.async {
            write(to: folder)
            NSApp.terminate(nil)
        }
        return true
    }

    private static func write(to folder: String) {
        let camera = Device(id: "camera", name: "Cam Link 4K · Teleprompter", kind: .microphone, transport: .usb)
        let mac = Device(id: "mac", name: "MacBook Pro Microphone", kind: .microphone, transport: .builtIn)
        for dark in [false, true] {
            let theme = dark ? "dark" : "light"
            PanelSample.render(MicFallbackNotice(source: camera, fallback: mac, failure: nil, dismiss: {}),
                               dark: dark, to: "\(folder)/switched-\(theme).png")
            PanelSample.render(MicFallbackNotice(source: mac, fallback: camera, failure: nil,
                                                 restored: true, dismiss: {}),
                               dark: dark, to: "\(folder)/restored-\(theme).png")
            let failure = "The built-in microphone didn't provide an audio signal, so the input was left unchanged. "
                + "Check its mute switch and input volume."
            PanelSample.render(MicFallbackNotice(source: camera, fallback: mac, failure: failure, dismiss: {}),
                               dark: dark, to: "\(folder)/unavailable-\(theme).png")
            PanelSample.render(MicSettingsSample(watch: MicWatch(monitor: DeviceMonitor())),
                               dark: dark, to: "\(folder)/settings-\(theme).png")
        }
    }
}

private struct MicSettingsSample: View {
    let watch: MicWatch

    var body: some View {
        Form {
            MicWatchSection(watch: watch)
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 600)
    }
}
#endif
