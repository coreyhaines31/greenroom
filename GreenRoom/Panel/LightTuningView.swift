import GreenRoomCore
import SwiftUI

/// "Tune my lights" at the top of the Record Preview, beside the advice about light. A popover
/// like the Monitor tools, so it stays open while the lights change and each change shows as
/// it's made. Nothing looks for lights until the button inside is clicked.
struct LightTuningView: View {
    let tuning: LightTuning
    let camera: CameraSession
    @Binding var isPresented: Bool
    /// A light's address typed by hand, kept for next time. Only asked for when no light is found.
    @AppStorage("lightHost") private var host = ""

    var body: some View {
        Button { isPresented.toggle() } label: {
            Label("Tune my lights", systemImage: "light.panel").pill()
        }
        .buttonStyle(.plain)
        .help("Adjusts Elgato Key Lights until your face is well lit")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) { panel }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tune my lights").font(.headline)
            note("Finds Elgato Key Lights on your network and adjusts one while watching your face "
                + "in the preview. Sit where you'll record and look at the camera.")
            HStack(spacing: 8) {
                if tuning.phase == .searching || tuning.phase == .tuning {
                    Button("Stop") { tuning.stop() }
                } else {
                    Button("Tune my lights") { tuning.start(camera: camera, host: host) }
                        .disabled(tuning.isRunning)
                }
                if tuning.canRestore {
                    Button("Put lights back") { tuning.restore() }
                        .disabled(tuning.isRunning)
                        .help("Sets each light back to how it was before Green Room changed it")
                }
                if tuning.isRunning {
                    ProgressView().controlSize(.small)
                }
            }
            if let status = tuning.status {
                Text(status)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if tuning.needsAddress || !host.isEmpty {
                TextField("Light's address, like 192.168.1.20", text: $host)
                    .textFieldStyle(.roundedBorder)
                    .disabled(tuning.isRunning)
                note("Only needed when the light isn't found on its own. Elgato's Control Center shows the address.")
            }
            if !tuning.changes.isEmpty {
                Divider()
                changes
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    /// What was changed, in order, with why.
    private var changes: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(tuning.changes) { change in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(change.id). \(change.text)")
                            .font(.callout.monospacedDigit())
                        Text(change.step.reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 220)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
