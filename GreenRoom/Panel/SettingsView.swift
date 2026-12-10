import GreenRoomCore
import SwiftUI

/// Everything that used to crowd the gear menu, in one window.
struct SettingsView: View {
    let monitor: DeviceMonitor
    let updater: Updater
    let callWatcher: CallWatcher
    let hotKey: HotKey
    let holdCalls: HoldCalls
    let micWatch: MicWatch

    @State private var openAtLogin = LoginItem.isEnabled
    @State private var useHotKey = HotKey.isEnabled
    @State private var alerts = Alerts.isEnabled
    @State private var keepSetup = KeepSetup.isEnabled
    @State private var usePriority = UsePriority.isEnabled
    @State private var checkCalls = CallWatcher.isEnabled && CallWatcher.hasAccess
    @State private var autoUpdate = true
    @State private var forgetting: Setup?

    var body: some View {
        Form {
            Section("General") {
                Toggle("Open at login", isOn: $openAtLogin)
                Toggle(isOn: $useHotKey) {
                    Text("Open the panel with \(HotKey.label)")
                    if hotKey.isTaken {
                        Text("Another app already uses this shortcut.").foregroundStyle(.orange)
                    }
                }
            }
            Section("Alerts") {
                Toggle(isOn: $alerts) {
                    Text("Alert me when devices change")
                    Text("A device unplugs, your setup stops matching, a headset drops to call quality, "
                         + "or a recording app starts with something off.")
                }
                Toggle(isOn: $keepSetup) {
                    Text("Switch back when AirPods take over")
                    Text(usePriority ? "Your priority order handles this while it's on."
                         : "Only devices that just connected. Anything you pick yourself stays.")
                }
                .disabled(usePriority)
                Toggle(isOn: $checkCalls) {
                    Text("Check before calendar calls")
                    Text("Two minutes before events with a Zoom, Meet, or Teams link. Needs calendar access.")
                }
            }
            MicWatchSection(watch: micWatch)
            HoldCallsSection(hold: holdCalls)
            TakeSettingsSection()
            Section("Setups") {
                if monitor.setups.isEmpty {
                    Text("No setups yet. Save one from the panel.").foregroundStyle(.secondary)
                }
                ForEach(monitor.setups, id: \.name) { setup in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(setup.name)
                            Text(DeviceKind.allCases.compactMap { monitor.names.apply(setup).devices[$0]?.name }
                                .joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if setup.name == monitor.setup?.name {
                            Text("In use").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("Apply") { monitor.apply(setup) }
                        }
                        Button("Forget…", role: .destructive) { forgetting = setup }
                    }
                }
            }
            Section {
                Toggle(isOn: $usePriority) {
                    Text("Switch to the highest device that's connected")
                    Text("When something connects or disconnects. A device you pick yourself stays "
                         + "until the next change.")
                }
                ForEach([DeviceKind.microphone, .speaker, .camera], id: \.self) { kind in
                    PriorityList(kind: kind, monitor: monitor)
                }
            } header: {
                Text("Priority")
            }
            Section {
                ForEach(uniqueDevices) { device in
                    DeviceNameRow(device: device, monitor: monitor)
                }
            } header: {
                Text("Devices")
            } footer: {
                Text("Your names show everywhere in Green Room. Hidden devices leave the pickers.")
            }
            if !monitor.ignoredApps.isEmpty {
                Section {
                    ForEach(monitor.ignoredApps.sorted(), id: \.self) { app in
                        HStack {
                            Text(app)
                            Spacer()
                            Button("Stop Ignoring") { monitor.stopIgnoring(app: app) }
                        }
                    }
                } header: {
                    Text("Ignored apps")
                } footer: {
                    Text("Ignored apps don't show as live or trigger startup warnings. "
                         + "Automatic microphone fallback checks the default input independently.")
                }
            }
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $autoUpdate)
                Button("Check Now") { updater.checkForUpdates() }
            }
        }
        .formStyle(.grouped)
        // A grouped form scrolls, so it has no height of its own; give the window one.
        .frame(width: 480, height: 640)
        .confirmationDialog(
            "Forget \(forgetting?.name ?? "this setup")?",
            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
            presenting: forgetting
        ) { setup in
            Button("Forget", role: .destructive) { monitor.forget(setup) }
        } message: { _ in
            Text("Green Room stops checking for this setup's devices. This can't be undone.")
        }
        .onAppear { autoUpdate = updater.checksAutomatically }
        .onChange(of: openAtLogin) { openAtLogin = LoginItem.set(openAtLogin) }
        .onChange(of: useHotKey) {
            HotKey.isEnabled = useHotKey
            hotKey.apply()
        }
        .onChange(of: alerts) { Alerts.isEnabled = alerts }
        .onChange(of: keepSetup) { KeepSetup.isEnabled = keepSetup }
        .onChange(of: usePriority) {
            if usePriority { monitor.adoptShownPriorities() }
            UsePriority.isEnabled = usePriority
        }
        .onChange(of: checkCalls) {
            guard checkCalls != (CallWatcher.isEnabled && CallWatcher.hasAccess) else { return }
            Task { checkCalls = await callWatcher.setEnabled(checkCalls) }
        }
        .onChange(of: autoUpdate) { updater.checksAutomatically = autoUpdate }
    }

    /// A USB mic with a headphone jack is a mic and a speaker with one ID; it gets one row.
    private var uniqueDevices: [Device] {
        var seen = Set<String>()
        return monitor.systemDevices.filter { seen.insert($0.id).inserted }
    }
}

/// Rename a device, or hide it from the pickers.
struct DeviceNameRow: View {
    let device: Device
    let monitor: DeviceMonitor

    var body: some View {
        let nickname = monitor.names.nicknames[device.id]
        let hidden = monitor.names.isHidden(device)
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(nickname ?? device.name)
                Text(caption(renamed: nickname != nil, hidden: hidden))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .opacity(hidden ? 0.5 : 1)
            Spacer()
            Menu {
                Button("Rename…") {
                    if let name = NamePrompt.ask(
                        title: "Rename \(device.name)", info: "Green Room shows this name everywhere.",
                        suggestion: nickname ?? device.name
                    ) {
                        monitor.rename(device, to: name)
                    }
                }
                if nickname != nil {
                    Button("Use “\(device.name)”") { monitor.rename(device, to: "") }
                }
                Button(hidden ? "Show in Lists" : "Hide from Lists") { monitor.setHidden(device, !hidden) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Options for \(nickname ?? device.name)")
        }
    }

    private func caption(renamed: Bool, hidden: Bool) -> String {
        var parts = [device.kind.title, device.transport.label]
        if renamed { parts.append(device.name) }
        if hidden { parts.append("Hidden") }
        return parts.joined(separator: " · ")
    }
}

/// Your order for one kind of device, top first. Includes devices that aren't plugged in, so a
/// travel mic can sit below the desk mic before you've packed it.
struct PriorityList: View {
    let kind: DeviceKind
    let monitor: DeviceMonitor

    var body: some View {
        let devices = monitor.prioritized(kind)
        VStack(alignment: .leading, spacing: 6) {
            Text(kind.title).font(.caption).foregroundStyle(.secondary)
            if devices.isEmpty {
                Text("None seen yet").foregroundStyle(.secondary)
            }
            ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                HStack(spacing: 8) {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 16)
                    Text(device.name).lineLimit(1)
                    if !monitor.snapshot.contains(device.id, kind: kind) {
                        Text("Not connected").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { monitor.movePriority(device, by: -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0)
                        .accessibilityLabel("Move \(device.name) up")
                    Button { monitor.movePriority(device, by: 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(index == devices.count - 1)
                        .accessibilityLabel("Move \(device.name) down")
                }
                .buttonStyle(.borderless)
            }
        }
    }
}
