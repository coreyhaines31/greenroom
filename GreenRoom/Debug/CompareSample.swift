#if DEBUG
import AppKit
import GreenRoomCore
import SwiftUI

/// `--render-compare <path>`: draws the mic comparison with sample levels, and the mic test
/// before and after a test, for checking their layout without mic access.
@MainActor
enum CompareSample {
    static func write(to path: String) {
        let mics = [
            Device(id: "lapel", name: "Lapel Mic", kind: .microphone, transport: .usb),
            Device(id: "display", name: "Studio Display Microphone", kind: .microphone, transport: .display),
            Device(id: "mac", name: "MacBook Pro Microphone", kind: .microphone, transport: .builtIn),
            Device(id: "pods", name: "AirPods Pro", kind: .microphone, transport: .bluetooth)
        ]
        let view = VStack(alignment: .leading, spacing: 10) {
            MicComparison(
                mics: mics, active: mics[0], levels: ["lapel": 0.62, "display": 0.31, "mac": 0.24]
            ) { _ in }
            MicTestView(test: MicTest(), skipped: [mics[3]], canRecord: true) {}
            if let entry = finishedTest() {
                Divider()
                MicTestView(test: .finished(entry), skipped: [], canRecord: true) {}
            }
        }
            .padding(16)
            .frame(width: 340)
            .background(Color(nsColor: .windowBackgroundColor))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }

    /// A made-up test saved to a temporary folder the real way, so the view shows real measurements:
    /// a clean mic, one that clips, and one that sent nothing.
    static func finishedTest() -> MicTestStore.Entry? {
        func voice(_ level: Float, hiss: Float) -> [Float] {
            (0..<96_000).map { index in
                let time = Double(index) / 48_000
                let talking = Int(time * 2).isMultiple(of: 2)
                let sample = (talking ? level * Float(sin(2 * .pi * 220 * time)) : 0) + Float.random(in: -hiss...hiss)
                return min(1, max(-1, sample))
            }
        }
        let clips = [
            MicClip(name: "Lapel Mic", transport: .usb, nativeSampleRate: 48_000, samples: voice(0.2, hiss: 0.000_5)),
            MicClip(name: "Studio Display Microphone", transport: .display, nativeSampleRate: 48_000,
                    samples: voice(1.3, hiss: 0.004))
        ]
        let failure = MicTestFailure(name: "MacBook Pro Microphone", reason: "It sent only silence.")
        let folder = FileManager.default.temporaryDirectory.appending(path: "greenroom-compare-sample")
        return try? MicTestStore(folder: folder).save(MicTestRecording(clips: clips, failures: [failure]))
    }
}
#endif
