import Foundation
@testable import GreenRoomCore
import Testing

struct LightTunerTests {
    /// A frame with one face at `face` brightness and skin `warmth` stops warmer than expected.
    static func shot(face: Double?, warmth: Double = 0) -> ShotMeasurement {
        // Red over blue is spread around a middle level, and green keeps skin's usual tint.
        let spread = pow(2, (ColorCast.skinWarmth + warmth) / 2)
        let color = PictureColor(red: 0.45 * spread, green: 0.45 * pow(2, ColorCast.skinTint), blue: 0.45 / spread)
        return ShotMeasurement(
            brightness: 0.35, faceBrightness: face, faceCount: face == nil ? 0 : 1, color: color, advice: nil
        )
    }

    static func light(_ brightness: Int, _ temperature: Int? = 222, isOn: Bool = true) -> ElgatoLightState {
        ElgatoLightState(isOn: isOn, brightness: brightness, temperature: temperature)
    }

    static func changed(_ decision: LightTuner.Decision) -> ElgatoLightState? {
        if case .change(let state) = decision { return state }
        return nil
    }

    /// A room where the face follows the light: `gain` of face brightness for each percent,
    /// and `mired` stops of warmth for each mired. Runs the tuner until it stops.
    static func run(
        _ tuner: inout LightTuner, from start: ElgatoLightState, base: Double = 0.1, gain: Double = 0.006,
        warmthAt222: Double = 0
    ) -> (stop: LightTuner.Stop, light: ElgatoLightState) {
        var light = start
        for _ in 0..<60 {
            let face = min(max(base + gain * Double(light.brightness), 0), 1)
            let warmth = warmthAt222 + Double((light.temperature ?? 222) - 222) / 100
            switch tuner.next(measurement: shot(face: face, warmth: warmth), light: light) {
            case .change(let next): light = next
            case .measureAgain: continue
            case .stop(let stop): return (stop, light)
            }
        }
        return (.maxSteps, light)
    }

    @Test func leavesAWellLitFaceAlone() {
        var tuner = LightTuner()
        #expect(tuner.next(measurement: Self.shot(face: 0.5), light: Self.light(40)) == .stop(.targetReached))
        #expect(tuner.steps.isEmpty)
    }

    @Test func bothEdgesOfTheTargetCountAsWellLitAndJustOutsideDoesNot() {
        for face in [0.45, 0.6] {
            var tuner = LightTuner()
            #expect(tuner.next(measurement: Self.shot(face: face), light: Self.light(40)) == .stop(.targetReached))
        }
        var dark = LightTuner()
        #expect(Self.changed(dark.next(measurement: Self.shot(face: 0.449), light: Self.light(40)))?.brightness == 48)
        var bright = LightTuner()
        #expect(Self.changed(bright.next(measurement: Self.shot(face: 0.601), light: Self.light(40)))?.brightness == 32)
    }

    @Test func aDarkFaceBrightensTheLightAndABrightFaceDimsIt() {
        var dark = LightTuner()
        // 0.325 under the middle of the target is more than the 25 points allowed in one change.
        #expect(Self.changed(dark.next(measurement: Self.shot(face: 0.2), light: Self.light(30)))?.brightness == 55)
        #expect(dark.steps.first?.reason == "Your face was dark.")
        var bright = LightTuner()
        // 0.183 over the middle.
        #expect(Self.changed(bright.next(measurement: Self.shot(face: 0.708), light: Self.light(30)))?.brightness == 12)
        #expect(bright.steps.first?.reason == "Your face was too bright.")
        // Only brightness moved either time.
        #expect(dark.steps.first?.after.kelvin == dark.steps.first?.before.kelvin)
    }

    @Test func stopsAtEitherEndOfTheLightsRangeButNotOnePointShort() {
        var top = LightTuner()
        #expect(top.next(measurement: Self.shot(face: 0.2), light: Self.light(100)) == .stop(.lightAtLimit))
        var nearTop = LightTuner()
        #expect(Self.changed(nearTop.next(measurement: Self.shot(face: 0.2), light: Self.light(99)))?.brightness == 100)
        var bottom = LightTuner()
        #expect(bottom.next(measurement: Self.shot(face: 0.9), light: Self.light(3)) == .stop(.lightAtLimit))
        var nearBottom = LightTuner()
        #expect(Self.changed(nearBottom.next(measurement: Self.shot(face: 0.9), light: Self.light(4)))?.brightness == 3)
        // Being at the top only matters when the light needs to go up.
        var dimming = LightTuner()
        #expect(Self.changed(dimming.next(measurement: Self.shot(face: 0.9), light: Self.light(100)))?.brightness == 75)
    }

    @Test func aWarmPictureCoolsTheLightAndACoolPictureWarmsIt() {
        var warm = LightTuner()
        // Half a stop warm: 30 mireds cooler, which is a lower number.
        let cooler = Self.changed(warm.next(measurement: Self.shot(face: 0.5, warmth: 0.5), light: Self.light(40)))
        #expect(cooler == Self.light(40, 192))
        #expect(warm.steps.first?.reason == "The picture looked warm.")
        var cool = LightTuner()
        // A whole stop cool would be 60, but one change moves 50 at most.
        let warmer = Self.changed(cool.next(measurement: Self.shot(face: 0.5, warmth: -1), light: Self.light(40)))
        #expect(warmer == Self.light(40, 272))
        #expect(cool.steps.first?.reason == "The picture looked cool.")
    }

    @Test func colorInsideTheBandIsLeftAloneAndJustOutsideIsNot() {
        for warmth in [0.24, -0.24] {
            var tuner = LightTuner()
            let decision = tuner.next(measurement: Self.shot(face: 0.5, warmth: warmth), light: Self.light(40))
            #expect(decision == .stop(.targetReached))
        }
        var warm = LightTuner()
        #expect(Self.changed(warm.next(measurement: Self.shot(face: 0.5, warmth: 0.3), light: Self.light(40)))
            == Self.light(40, 204))
        var cool = LightTuner()
        #expect(Self.changed(cool.next(measurement: Self.shot(face: 0.5, warmth: -0.3), light: Self.light(40)))
            == Self.light(40, 240))
    }

    @Test func brightnessIsFixedBeforeColor() {
        var tuner = LightTuner()
        let first = Self.changed(tuner.next(measurement: Self.shot(face: 0.2, warmth: 1), light: Self.light(30)))
        #expect(first == Self.light(55, 222))
    }

    @Test func temperatureStopsAtItsEndsAndIsSkippedWhenAskedOrMissing() {
        var coolest = LightTuner()
        #expect(coolest.next(measurement: Self.shot(face: 0.5, warmth: 1), light: Self.light(40, 143))
            == .stop(.lightAtLimit))
        var warmest = LightTuner()
        #expect(warmest.next(measurement: Self.shot(face: 0.5, warmth: -1), light: Self.light(40, 344))
            == .stop(.lightAtLimit))
        // At the cool end, a cool picture can still be warmed.
        var free = LightTuner()
        #expect(Self.changed(free.next(measurement: Self.shot(face: 0.5, warmth: -1), light: Self.light(40, 143)))
            == Self.light(40, 193))
        var settings = LightTuner.Settings()
        settings.brightnessOnly = true
        var brightnessOnly = LightTuner(settings: settings)
        #expect(brightnessOnly.next(measurement: Self.shot(face: 0.5, warmth: 1), light: Self.light(40))
            == .stop(.targetReached))
        // A light showing a color has no temperature to change.
        var strip = LightTuner()
        #expect(strip.next(measurement: Self.shot(face: 0.5, warmth: 1), light: Self.light(40, nil))
            == .stop(.targetReached))
    }

    @Test func turnsOnALightThatIsOffBeforeJudgingIt() {
        var tuner = LightTuner()
        let decision = tuner.next(measurement: Self.shot(face: 0.2), light: Self.light(30, isOn: false))
        #expect(decision == .change(Self.light(30)))
        #expect(tuner.steps.first?.before.text == "Off")
    }

    @Test func oneFrameWithoutAFaceIsForgivenAndTwoAreNot() {
        var tuner = LightTuner()
        #expect(tuner.next(measurement: Self.shot(face: nil), light: Self.light(30)) == .measureAgain)
        #expect(tuner.next(measurement: Self.shot(face: nil), light: Self.light(30)) == .stop(.noFace))
        var glance = LightTuner()
        #expect(glance.next(measurement: Self.shot(face: nil), light: Self.light(30)) == .measureAgain)
        #expect(Self.changed(glance.next(measurement: Self.shot(face: 0.2), light: Self.light(30))) != nil)
        // The count starts over once a face is back.
        #expect(glance.next(measurement: Self.shot(face: nil), light: Self.light(55)) == .measureAgain)
    }

    @Test func stopsWhenTwoChangesInARowDoNotMoveThePicture() {
        // The camera's auto exposure holds the face at 0.2 whatever the light does.
        var tuner = LightTuner()
        #expect(Self.changed(tuner.next(measurement: Self.shot(face: 0.2), light: Self.light(20))) != nil)
        #expect(Self.changed(tuner.next(measurement: Self.shot(face: 0.2), light: Self.light(45))) != nil)
        #expect(tuner.next(measurement: Self.shot(face: 0.205), light: Self.light(70)) == .stop(.noProgress))
        #expect(tuner.steps.count == 2)
    }

    @Test func oneChangeThatDidNothingIsNotEnoughToStop() {
        var tuner = LightTuner()
        #expect(Self.changed(tuner.next(measurement: Self.shot(face: 0.2), light: Self.light(20))) != nil)
        #expect(Self.changed(tuner.next(measurement: Self.shot(face: 0.2), light: Self.light(45))) != nil)
        // The second change worked, so the count starts over.
        #expect(Self.changed(tuner.next(measurement: Self.shot(face: 0.3), light: Self.light(70))) != nil)
        #expect(Self.changed(tuner.next(measurement: Self.shot(face: 0.3), light: Self.light(92))) != nil)
    }

    @Test func movingTheWrongWayCountsAsNoProgress() {
        // Dimming made the face brighter twice, as when the camera overcorrects.
        var tuner = LightTuner()
        #expect(Self.changed(tuner.next(measurement: Self.shot(face: 0.8), light: Self.light(90))) != nil)
        #expect(Self.changed(tuner.next(measurement: Self.shot(face: 0.85), light: Self.light(65))) != nil)
        #expect(tuner.next(measurement: Self.shot(face: 0.9), light: Self.light(40)) == .stop(.noProgress))
    }

    @Test func autoWhiteBalanceThatUndoesEveryChangeEndsTheRun() {
        var tuner = LightTuner()
        #expect(Self.changed(tuner.next(measurement: Self.shot(face: 0.5, warmth: 0.6), light: Self.light(40))) != nil)
        #expect(Self.changed(tuner.next(measurement: Self.shot(face: 0.5, warmth: 0.6), light: Self.light(40, 186)))
            != nil)
        #expect(tuner.next(measurement: Self.shot(face: 0.5, warmth: 0.6), light: Self.light(40, 150))
            == .stop(.noProgress))
    }

    @Test func closesInFromEitherSideInAFewChanges() {
        var fromDark = LightTuner()
        let dark = Self.run(&fromDark, from: Self.light(10))
        #expect(dark.stop == .targetReached && fromDark.steps.count <= 4)
        #expect((59...83).contains(dark.light.brightness))
        var fromBright = LightTuner()
        let bright = Self.run(&fromBright, from: Self.light(100))
        #expect(bright.stop == .targetReached && fromBright.steps.count <= 4)
        #expect((59...83).contains(bright.light.brightness))
    }

    @Test func fixesColorAfterBrightnessWhenBothAreOff() {
        var tuner = LightTuner()
        // Three quarters of a stop warm at the starting temperature.
        let result = Self.run(&tuner, from: Self.light(10), warmthAt222: 0.75)
        #expect(result.stop == .targetReached)
        let temperature = result.light.temperature ?? 0
        #expect(temperature < 222 && abs(0.75 + Double(temperature - 222) / 100) <= 0.25)
        #expect(tuner.steps.last?.reason == "The picture looked warm.")
    }

    @Test func overshootingHalvesTheNextStepInsteadOfSwingingForever() {
        // A strong light close to the face: every point moves it a lot.
        var tuner = LightTuner()
        let result = Self.run(&tuner, from: Self.light(10), base: 0, gain: 0.03)
        #expect(result.stop == .targetReached)
        #expect((15...20).contains(result.light.brightness))
        let sizes = zip(tuner.steps, tuner.steps.dropFirst()).map { abs($1.after.brightness - $1.before.brightness) }
        #expect(sizes == sizes.sorted(by: >))
    }

    @Test func settlesWhenTheTargetFallsBetweenTwoSteps() {
        // One point of light moves the face from 0.42, under the target, to 0.62, over it.
        var tuner = LightTuner()
        let result = Self.run(&tuner, from: Self.light(12), base: -1.58, gain: 0.2)
        #expect(result.stop == .settled)
        #expect([10, 11].contains(result.light.brightness))
        #expect(tuner.steps.count < 12)
    }

    @Test func stopsAfterTheMostChangesAllowed() {
        var settings = LightTuner.Settings()
        settings.maxSteps = 2
        var tuner = LightTuner(settings: settings)
        // A weak light: each change helps a little, never enough.
        let result = Self.run(&tuner, from: Self.light(3), base: 0.1, gain: 0.001)
        #expect(result.stop == .maxSteps)
        #expect(tuner.steps.count == 2 && result.light.brightness == 53)
    }

    @Test func recordsEachChangeForThePanelAndJSON() throws {
        var tuner = LightTuner()
        _ = tuner.next(measurement: Self.shot(face: 0.2), light: Self.light(30))
        let step = try #require(tuner.steps.first)
        #expect(step.number == 1 && step.faceBrightness == 0.2)
        #expect(step.before.text == "On · 30% · 4500 K" && step.after.text == "On · 55% · 4500 K")
        let report = LightTuningReport(
            light: "Desk left", stopped: .lightAtLimit, tuner: tuner, started: Self.light(30), ended: Self.light(55),
            measurement: Self.shot(face: 0.2)
        )
        let json = try #require(String(bytes: JSONEncoder().encode(report), encoding: .utf8))
        #expect(json.contains(#""stopped":"lightAtLimit""#) && json.contains(#""light":"Desk left""#))
        #expect(report.message == LightTuner.Stop.lightAtLimit.message)
    }
}
