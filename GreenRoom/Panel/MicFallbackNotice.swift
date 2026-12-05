import GreenRoomCore
import SwiftUI

struct MicFallbackNotice: View {
    let source: Device
    let fallback: Device?
    let failure: String?
    var restored = false
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title,
                  systemImage: failure == nil ? "mic.fill" : "mic.slash.fill")
                .font(.headline)
                .foregroundStyle(failure == nil ? .green : .orange)
            Text(restored ? "\(fallback?.name ?? "Your original microphone") is sending audio again."
                 : "No audio signal could be read from \(source.name).")
            if let failure {
                Text(failure).foregroundStyle(.secondary)
            } else if let fallback {
                Text("Switched your Mac's default input \(restored ? "back " : "")to \(fallback.name) "
                     + "after checking its audio signal.")
                if !restored {
                    Text("Green Room will switch back when \(source.name) has a steady signal again.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Restart dictation if needed. "
                     + "Apps with their own mic setting may need you to select it there too.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Dismiss", action: dismiss)
            }
        }
        .padding(20)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var title: String {
        if failure != nil { return restored ? "Couldn't restore your microphone" : "No working microphone fallback" }
        return restored ? "Microphone restored automatically" : "Microphone switched automatically"
    }
}
