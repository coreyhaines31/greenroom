import Foundation
@testable import GreenRoomCore
import Testing

struct LightTuningSessionTests {
    /// A light that does what it's told, up to a ceiling, and can be made to stop answering.
    final class FakeLight: ElgatoLightClient, @unchecked Sendable {
        private let lock = NSLock()
        private var current: ElgatoLightState
        private var sets = 0
        private let ceiling: Int
        private let failsAfter: Int

        init(_ state: ElgatoLightState, ceiling: Int = 100, failsAfter: Int = .max) {
            current = state
            self.ceiling = ceiling
            self.failsAfter = failsAfter
        }

        var now: ElgatoLightState { lock.withLock { current } }
        var setCount: Int { lock.withLock { sets } }

        func info() async throws -> ElgatoAccessoryInfo {
            ElgatoAccessoryInfo(productName: "Elgato Key Light", displayName: "")
        }

        func state() async throws -> ElgatoLightState { now }

        func set(_ state: ElgatoLightState) async throws -> ElgatoLightState {
            try lock.withLock {
                guard sets < failsAfter else { throw ElgatoError.timedOut }
                sets += 1
                current = state
                current.brightness = min(state.brightness, ceiling)
                return current
            }
        }
    }

    static func connected(_ name: String, _ light: FakeLight) -> ConnectedLight {
        ConnectedLight(name: name, model: "Elgato Key Light", state: light.now, client: light)
    }

    /// A room where the face's brightness is the sum of what each light adds.
    static func session(_ lights: [FakeLight], gain: Double = 0.006, base: Double = 0.1) -> LightTuningSession {
        LightTuningSession(measure: {
            let light = lights.reduce(0.0) { $0 + ($1.now.isOn ? gain * Double($1.now.brightness) : 0) }
            return LightTunerTests.shot(face: min(base + light, 1))
        })
    }

    @Test func tunesALightUntilTheFaceIsWellLit() async {
        let light = FakeLight(ElgatoLightState(isOn: true, brightness: 10, temperature: 222))
        let reports = await Self.session([light]).run([Self.connected("Desk left", light)])
        #expect(reports.map(\.stopped) == [.targetReached])
        #expect(reports.first?.light == "Desk left")
        #expect(reports.first?.started.brightness == 10)
        #expect(reports.first?.ended.brightness == light.now.brightness)
        #expect((59...83).contains(light.now.brightness))
        #expect(reports.first?.steps.count == light.setCount)
        #expect(reports.first?.measurement?.faceBrightness.map { (0.45...0.6).contains($0) } == true)
    }

    @Test func aSecondLightOnlyGetsATurnWhenTheFirstRunsOut() async {
        // Each light alone tops out at a face of 0.4, under the target.
        let first = FakeLight(ElgatoLightState(isOn: true, brightness: 80, temperature: 222))
        let second = FakeLight(ElgatoLightState(isOn: true, brightness: 3, temperature: 222))
        let lights = [Self.connected("Key", first), Self.connected("Fill", second)]
        let reports = await Self.session([first, second], gain: 0.003).run(lights)
        #expect(reports.map(\.stopped) == [.lightAtLimit, .targetReached])
        #expect(first.now.brightness == 100 && second.now.brightness > 3)
        // When the first light is enough, the second is left alone.
        let enough = FakeLight(ElgatoLightState(isOn: true, brightness: 10, temperature: 222))
        let spare = FakeLight(ElgatoLightState(isOn: true, brightness: 50, temperature: 222))
        let both = [Self.connected("Key", enough), Self.connected("Fill", spare)]
        let one = await Self.session([enough], gain: 0.006).run(both)
        #expect(one.map(\.light) == ["Key"] && spare.setCount == 0)
    }

    @Test func judgesTheNextFrameAgainstWhatTheLightReallyDid() async {
        // The light is in a mode that holds it at 40%, whatever it's asked for.
        let light = FakeLight(ElgatoLightState(isOn: true, brightness: 40, temperature: 222), ceiling: 40)
        let reports = await Self.session([light]).run([Self.connected("Key", light)])
        #expect(reports.map(\.stopped) == [.noProgress])
        #expect(reports.first?.ended.brightness == 40)
    }

    @Test func aLightThatStopsAnsweringEndsItsTurnWithoutAStepItNeverTook() async {
        let light = FakeLight(ElgatoLightState(isOn: true, brightness: 10, temperature: 222), failsAfter: 1)
        let reports = await Self.session([light]).run([Self.connected("Key", light)])
        #expect(reports.map(\.stopped) == [.lightUnreachable])
        #expect(reports.first?.steps.count == 1 && light.setCount == 1)
    }

    @Test func endsWhenTheCameraHasNoMoreFrames() async {
        let light = FakeLight(ElgatoLightState(isOn: true, brightness: 10, temperature: 222))
        let reports = await LightTuningSession(measure: { nil }).run([Self.connected("Key", light)])
        #expect(reports.map(\.stopped) == [.interrupted])
        #expect(light.setCount == 0 && reports.first?.measurement == nil)
    }

    @Test func reportsEachChangeAsItHappens() async {
        actor Seen {
            var names: [String] = []
            var numbers: [Int] = []
            func add(_ name: String, _ step: LightTuner.Step) {
                names.append(name)
                numbers.append(step.number)
            }
        }
        let seen = Seen()
        let light = FakeLight(ElgatoLightState(isOn: false, brightness: 10, temperature: 222))
        var session = Self.session([light])
        session.onStep = { name, step in await seen.add(name, step) }
        let reports = await session.run([Self.connected("Key", light)])
        #expect(reports.first?.steps.first?.reason == "The light was off.")
        #expect(await seen.numbers == reports.first?.steps.map(\.number))
        #expect(await Set(seen.names) == ["Key"])
    }

    @Test func asksALightWhoItIsWhenConnecting() async throws {
        let light = FakeLight(ElgatoLightState(isOn: true, brightness: 25, temperature: 200))
        let connected = try await ConnectedLight.connect(light)
        #expect(connected.name == "Elgato Key Light" && connected.model == "Elgato Key Light")
        #expect(connected.listing == LightListing(name: connected.name, model: connected.model, state: light.now))
        // Two of the same model that nobody has named.
        let pair = ConnectedLight.distinctlyNamed([connected, connected])
        #expect(pair.map(\.name) == ["Elgato Key Light", "Elgato Key Light 2"])
    }
}
