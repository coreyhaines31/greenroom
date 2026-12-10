import Foundation
import GreenRoomCore

/// `greenroom lights`: lists, sets, and tunes Elgato Key Lights on the local network, so an
/// agent (or the command's own tuner) can fix the lighting while watching `greenroom shot`.
enum LightsCommand {
    static let usage = """
        Usage: greenroom lights [--host H] [--json]
               greenroom lights set <name|all> [--brightness N] [--kelvin K] [--on|--off] [--host H] [--json]
               greenroom lights tune [--light NAME] [--max-steps N] [--brightness-only] [--host H] [--json]

          lights   Each Elgato light's name, model, and setting
          set      Changes a light: --brightness 3 to 100, --kelvin 2900 to 7000
          tune     Watches your face through the camera and adjusts a light until it's well lit
                   --host is the light's address, for when it isn't found on its own

        """

    /// macOS doesn't say when it's still asking, or was told no: the search just comes back
    /// empty. The command inside Green Room.app is asked about as "Green Room".
    static let noLights = "No Elgato lights found. Check that the light is on and on the same network as this Mac. "
        + "macOS asks once whether Green Room may find devices on your network: answer Allow, or turn on "
        + "Green Room (or your terminal app) in System Settings › Privacy & Security › Local Network. "
        + "If it still isn't found, pass its address with --host, like --host 192.168.1.20."

    /// How long to wait after a change before measuring: the light fades to its new setting,
    /// and a camera on auto exposure takes about a second to react, which the tuner needs to see.
    static let settle: TimeInterval = 1.2

    struct TuneOutput: Encodable {
        let camera: String
        let lights: [LightTuningReport]
    }

    static func run(_ arguments: [String], json: Bool) async {
        switch arguments.first {
        case "set": await set(Array(arguments.dropFirst()), json: json)
        case "tune": await tune(Array(arguments.dropFirst()), json: json)
        case nil, "--host": show(await find(arguments), json: json)
        default: fail(usage)
        }
    }

    /// Every light that answers, or the command ends with what to check.
    static func find(_ arguments: [String]) async -> [ConnectedLight] {
        var address: ElgatoAddress?
        if let host = option("--host", in: arguments) {
            guard let parsed = ElgatoAddress(host) else {
                fail("--host needs an address, like --host 192.168.1.20 or --host key-light.local:9123.")
            }
            address = parsed
        }
        do {
            let found = try await ElgatoNetwork.lights(at: address)
            guard !found.isEmpty else { fail(noLights) }
            return found
        } catch ElgatoNetwork.DiscoveryError.denied {
            fail("macOS is keeping this command off your network. Turn on Green Room (or your terminal app) in "
                + "System Settings › Privacy & Security › Local Network.")
        } catch let error as ElgatoError {
            fail(error.message + (address == nil ? "" : " Check the address after --host."))
        } catch {
            fail(noLights)
        }
    }

    static func show(_ lights: [ConnectedLight], json: Bool) {
        if json {
            printJSON(lights.map(\.listing))
        } else {
            for light in lights { print("\(light.name) · \(light.model) · \(light.state.setting.text)") }
        }
    }

    static func set(_ arguments: [String], json: Bool) async {
        let name = arguments.prefix { !$0.hasPrefix("--") }.joined(separator: " ")
        guard !name.isEmpty else {
            fail("lights set needs a light's name or `all`, like `greenroom lights set all --brightness 40`.")
        }
        let change = requestedChange(arguments)
        guard !change.isEmpty else {
            fail("lights set needs something to change: --brightness, --kelvin, --on, or --off.")
        }
        var changed: [ConnectedLight] = []
        for var light in await find(arguments) where LightListing.name(light.name, matches: name) {
            do {
                // The light answers with what it's now set to.
                light.state = try await light.client.set(change.applied(to: light.state))
                changed.append(light)
            } catch {
                fail("\(light.name): \((error as? ElgatoError)?.message ?? "The light didn't take the change.")")
            }
        }
        guard !changed.isEmpty else { fail("No light named \"\(name)\". Run `greenroom lights` to see them.") }
        show(changed, json: json)
    }

    static func requestedChange(_ arguments: [String]) -> LightChange {
        var change = LightChange()
        if let raw = option("--brightness", in: arguments) {
            guard let value = Int(raw), ElgatoLightState.brightnessRange.contains(value) else {
                fail("--brightness needs a number from 3 to 100, like --brightness 40. Use --off to turn a light off.")
            }
            change.brightness = value
        }
        if let raw = option("--kelvin", in: arguments) {
            guard let value = Int(raw), (2900...7000).contains(value) else {
                fail("--kelvin needs a number from 2900 (warm) to 7000 (cool), like --kelvin 4500.")
            }
            change.kelvin = value
        }
        if arguments.contains("--on") { change.isOn = true }
        if arguments.contains("--off") { change.isOn = false }
        return change
    }

    static func tune(_ arguments: [String], json: Bool) async {
        var settings = LightTuner.Settings()
        if let raw = option("--max-steps", in: arguments) {
            guard let value = Int(raw), (1...50).contains(value) else {
                fail("--max-steps needs a number from 1 to 50, like --max-steps 12.")
            }
            settings.maxSteps = value
        }
        settings.brightnessOnly = arguments.contains("--brightness-only")
        var lights = await find(arguments)
        if let name = option("--light", in: arguments) {
            lights = lights.filter { LightListing.name($0.name, matches: name) }
            guard !lights.isEmpty else { fail("No light named \"\(name)\". Run `greenroom lights` to see them.") }
        }
        let camera = await ShotCamera.open(Cameras.preferred() ?? Cameras.devices().first)
        let session = LightTuningSession(
            settings: settings,
            measure: { await camera.measure(after: settle) },
            onStep: { name, step in
                guard !json else { return }
                print("\(step.number). \(name): \(step.before.text) → \(step.after.text). \(step.reason)")
            }
        )
        let reports = await session.run(lights)
        camera.stop()
        if json {
            printJSON(TuneOutput(camera: camera.name, lights: reports))
        } else {
            for report in reports { print("\(report.light): \(report.message) Now \(report.ended.text).") }
            if reports.last?.stopped == .noProgress {
                print("Try `greenroom camera set exposure-mode manual` and "
                    + "`greenroom camera set white-balance-auto off`, then tune again.")
            }
        }
        // Like `status`: 2 when it ended with something still to fix.
        let ended = reports.last?.stopped
        exit(ended == .targetReached || ended == .settled ? 0 : 2)
    }
}
