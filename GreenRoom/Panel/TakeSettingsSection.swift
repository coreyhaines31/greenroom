import GreenRoomCore
import SwiftUI

/// Settings for "Record a take": which recorder makes it, and the password OBS asks for.
struct TakeSettingsSection: View {
    @AppStorage(TakeRecording.obsKey) private var usesOBS = false
    @State private var password = ""
    @State private var status = ""

    var body: some View {
        Section {
            Toggle(isOn: $usesOBS) {
                Text("Record takes with OBS")
                Text("OBS records its own scene. When this is off, Green Room records your camera and mic "
                     + "to Movies › Green Room.")
            }
            if usesOBS {
                SecureField("WebSocket password", text: $password)
                    .onSubmit { save() }
                HStack {
                    Button("Save Password") { save() }
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                Text("In OBS, open Tools › WebSocket Server Settings and turn on Enable WebSocket server. "
                     + "Leave the password empty if OBS has authentication off. It's kept in your Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("OBS needs to record MP4 or MOV for Green Room to check a take "
                     + "(Settings › Output › Recording Format).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Takes")
        }
        .onAppear { password = OBSPassword.saved() ?? "" }
        .onChange(of: password) { status = "" }
    }

    private func save() {
        if OBSPassword.save(password) {
            status = password.isEmpty ? "No password saved." : "Saved."
        } else {
            status = "The Keychain didn't save it."
        }
    }
}
