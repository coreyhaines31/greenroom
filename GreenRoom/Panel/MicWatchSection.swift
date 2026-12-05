import SwiftUI

struct MicWatchSection: View {
    let watch: MicWatch
    @State private var changing = false

    var body: some View {
        Section("Microphone check") {
            Toggle(isOn: Binding(get: { watch.fallback.isEnabled }, set: { enabled in
                changing = true
                Task {
                    await watch.fallback.setEnabled(enabled)
                    changing = false
                }
            })) {
                Text("Automatically switch to a working mic")
                Text("Uses your built-in mic if the default input loses its signal, then switches back "
                     + "when it recovers. A notice appears for each switch.")
            }
            .disabled(changing)
            if watch.fallback.isEnabled || watch.fallback.needsAccess {
                Text(watch.fallback.status).font(.caption).foregroundStyle(.secondary)
            }
            Text("Checks continuously, even before dictation. The microphone indicator stays on; "
                 + "Bluetooth inputs may stay at call quality. No audio is saved.")
                .font(.caption).foregroundStyle(.secondary)
            if watch.fallback.needsAccess {
                Button("Open Microphone Settings") { PrivacySettings.open(.microphone) }
            }
            Toggle(isOn: Binding(get: { watch.isEnabled }, set: { enabled in
                changing = true
                Task {
                    await watch.setEnabled(enabled)
                    changing = false
                }
            })) {
                Text("Warn when an app starts with a silent mic")
                Text("Checks the mic an app opens for about four seconds (ten for Bluetooth). "
                     + "A warning stays visible during Focus without taking over your keyboard.")
            }
            .disabled(changing || !MicWatch.isSupported)
            Text(MicWatch.isSupported ? watch.status : "Requires macOS 14.2 or later.")
                .font(.caption).foregroundStyle(.secondary)
            if MicWatch.isSupported, watch.needsAccess {
                Button("Open Microphone Settings") { PrivacySettings.open(.microphone) }
            }
            Text("A quiet pause can trigger a startup warning. Apps that keep their mic open get one check "
                 + "until they release it. Ignored apps are skipped; automatic fallback checks the Mac's "
                 + "default input independently.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
