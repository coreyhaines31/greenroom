import Foundation

/// Tunes one light from what the camera sees: brightness until the face is well exposed, then
/// color temperature until skin looks neutral. One change at a time, so each change can be
/// checked against the next frame.
///
/// The camera's own auto exposure and auto white balance work against this: the light gets
/// brighter, the camera turns itself down, and the face reads the same. The tuner can't see
/// the camera's settings, so it watches for that instead: two changes in a row that don't move
/// the picture end the run with `noProgress`. Callers should also wait a moment after each
/// change before measuring, so the light and the camera have settled.
public struct LightTuner: Sendable {
    public struct Settings: Sendable, Equatable {
        /// Where the face's brightness should land, 0 to 1.
        public var faceTarget: ClosedRange<Double> = 0.45...0.6
        /// Changes to make before giving up.
        public var maxSteps = 12
        /// How far from expected skin color still counts as neutral, in stops of red over blue.
        public var warmthBand = ColorCast.warmthBand
        /// Leave the color temperature alone.
        public var brightnessOnly = false

        public init() {}
    }

    public enum Stop: String, Codable, Sendable {
        case targetReached, settled, lightAtLimit, noFace, noProgress, maxSteps
        /// Not the tuner's own endings: the run was stopped, or the light stopped answering.
        case interrupted, lightUnreachable

        /// One line for the person, like the advice under the preview.
        public var message: String {
            switch self {
            case .targetReached: "Your face is well lit."
            case .settled: "This is as close as the light gets. The best setting is between two of its steps."
            case .lightAtLimit: "The light is as far as it goes. Move it closer or farther, or add another."
            case .noFace: "No face in the picture. Sit in front of the camera and try again."
            case .noProgress:
                "Changing the light isn't changing the picture. The camera may be adjusting itself: "
                    + "turn off its auto exposure and auto white balance, and check the light points at you."
            case .maxSteps: "Stopped after the most changes allowed. Run it again to keep going."
            case .interrupted: "Stopped before it finished."
            case .lightUnreachable: "The light stopped answering."
            }
        }
    }

    public enum Decision: Sendable, Equatable {
        /// Set the light to this, wait for it to settle, and measure again.
        case change(ElgatoLightState)
        /// Nothing to change yet. Measure again.
        case measureAgain
        case stop(Stop)
    }

    /// One change, for the list in the panel and the command's JSON.
    public struct Step: Codable, Sendable, Equatable {
        public var number: Int
        /// What the camera saw before the change.
        public var faceBrightness: Double
        public var warmth: Double
        public var before: LightSetting
        public var after: LightSetting
        public var reason: String
    }

    private enum Knob: Sendable { case brightness, temperature }

    /// The last change, so the next frame can show whether it did anything.
    private struct Pending: Sendable {
        var knob: Knob
        /// +1 or -1 on the light's own scale.
        var direction: Int
        /// The reading the change was meant to move.
        var reading: Double
    }

    /// Changes smaller than this (percent, mireds) can be lost in the camera's noise, so they
    /// aren't held against the light when the picture doesn't move.
    private static let checkedSize: [Knob: Int] = [.brightness: 5, .temperature: 10]

    public let settings: Settings
    public private(set) var steps: [Step] = []
    private var pending: Pending?
    private var stalls = 0
    private var facelessFrames = 0
    private var lastDirection: [Knob: Int] = [:]
    /// Halves each time a knob overshoots and turns around, so it closes in instead of swinging.
    private var scale: [Knob: Double] = [:]
    private var lastSize: [Knob: Int] = [:]

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// What to do next, given a fresh frame and what the light reports it's set to.
    public mutating func next(measurement: ShotMeasurement, light: ElgatoLightState) -> Decision {
        guard let face = measurement.faceBrightness, measurement.faceCount > 0 else {
            // One frame without a face is a glance away, not an empty chair.
            facelessFrames += 1
            return facelessFrames >= 2 ? .stop(.noFace) : .measureAgain
        }
        facelessFrames = 0
        if !light.isOn {
            var turnedOn = light
            turnedOn.isOn = true
            return record(turnedOn, from: light, measurement: measurement, reason: "The light was off.")
        }
        let warmth = measurement.cast.warmth
        checkLastChange(face: face, warmth: warmth)
        let colorIsOff = !settings.brightnessOnly && light.temperature != nil && abs(warmth) > settings.warmthBand
        if settings.faceTarget.contains(face), !colorIsOff { return .stop(.targetReached) }
        if stalls >= 2 { return .stop(.noProgress) }

        if face < settings.faceTarget.lowerBound {
            return brightness(light, by: +1, face: face, measurement: measurement)
        }
        if face > settings.faceTarget.upperBound {
            return brightness(light, by: -1, face: face, measurement: measurement)
        }
        // Too warm a picture wants a cooler light, which is a lower number in mireds.
        return temperature(light, by: warmth > 0 ? -1 : +1, measurement: measurement)
    }

    /// Takes back the last change, for when the light never got it.
    public mutating func forgetLastStep() {
        if !steps.isEmpty { steps.removeLast() }
        pending = nil
    }

    /// Checks the last change against this frame, and counts it when it didn't move the picture.
    private mutating func checkLastChange(face: Double, warmth: Double) {
        guard let last = pending else { return }
        pending = nil
        let moved: Bool
        switch last.knob {
        case .brightness: moved = (face - last.reading) * Double(last.direction) >= 0.01
        // More mireds is a warmer light, so warmth should follow the direction.
        case .temperature: moved = (warmth - last.reading) * Double(last.direction) >= 0.02
        }
        stalls = moved ? 0 : stalls + 1
    }

    private mutating func brightness(
        _ light: ElgatoLightState, by direction: Int, face: Double, measurement: ShotMeasurement
    ) -> Decision {
        let range = ElgatoLightState.brightnessRange
        if light.brightness == (direction > 0 ? range.upperBound : range.lowerBound) { return .stop(.lightAtLimit) }
        let middle = (settings.faceTarget.lowerBound + settings.faceTarget.upperBound) / 2
        // A point of light for each point the face is off, between 2 and 25 at a time.
        let wanted = min(max(abs(middle - face) * 100, 2), 25)
        guard let size = stepSize(.brightness, direction: direction, wanted: wanted) else { return .stop(.settled) }
        var changed = light
        changed.brightness = ElgatoLightState.clamp(light.brightness + direction * size, to: range)
        if size >= Self.checkedSize[.brightness, default: 0] {
            pending = Pending(knob: .brightness, direction: direction, reading: face)
        }
        return record(changed, from: light, measurement: measurement,
                      reason: direction > 0 ? "Your face was dark." : "Your face was too bright.")
    }

    private mutating func temperature(
        _ light: ElgatoLightState, by direction: Int, measurement: ShotMeasurement
    ) -> Decision {
        let range = ElgatoLightState.temperatureRange
        guard let current = light.temperature else { return .stop(.targetReached) }
        if current == (direction > 0 ? range.upperBound : range.lowerBound) { return .stop(.lightAtLimit) }
        let warmth = measurement.cast.warmth
        // The light's whole range moves skin about two stops, so 60 mireds for each stop the
        // color is off falls short on purpose and closes in over a few changes.
        let wanted = min(max(abs(warmth) * 60, 5), 50)
        guard let size = stepSize(.temperature, direction: direction, wanted: wanted) else { return .stop(.settled) }
        var changed = light
        changed.temperature = ElgatoLightState.clamp(current + direction * size, to: range)
        if size >= Self.checkedSize[.temperature, default: 0] {
            pending = Pending(knob: .temperature, direction: direction, reading: warmth)
        }
        return record(changed, from: light, measurement: measurement,
                      reason: direction > 0 ? "The picture looked cool." : "The picture looked warm.")
    }

    /// How far to move a knob. Nil when it has turned around at the smallest step, which
    /// means the target sits between two settings and this is as close as it gets.
    private mutating func stepSize(_ knob: Knob, direction: Int, wanted: Double) -> Int? {
        if let last = lastDirection[knob], last != direction {
            if lastSize[knob] == 1 { return nil }
            scale[knob] = (scale[knob] ?? 1) / 2
        }
        let size = max(Int((wanted * (scale[knob] ?? 1)).rounded()), 1)
        lastDirection[knob] = direction
        lastSize[knob] = size
        return size
    }

    private mutating func record(
        _ changed: ElgatoLightState, from light: ElgatoLightState, measurement: ShotMeasurement, reason: String
    ) -> Decision {
        guard steps.count < settings.maxSteps else {
            pending = nil
            return .stop(.maxSteps)
        }
        steps.append(Step(
            number: steps.count + 1, faceBrightness: measurement.faceBrightness ?? measurement.brightness,
            warmth: measurement.cast.warmth, before: light.setting, after: changed.setting, reason: reason
        ))
        return .change(changed)
    }
}

/// How a tuning run ended, for the command's JSON and the panel.
public struct LightTuningReport: Codable, Sendable, Equatable {
    public var light: String
    public var stopped: LightTuner.Stop
    public var message: String
    public var steps: [LightTuner.Step]
    public var started: LightSetting
    public var ended: LightSetting
    /// The last frame measured.
    public var measurement: ShotMeasurement?

    public init(
        light: String, stopped: LightTuner.Stop, tuner: LightTuner, started: ElgatoLightState,
        ended: ElgatoLightState, measurement: ShotMeasurement?
    ) {
        self.light = light
        self.stopped = stopped
        message = stopped.message
        steps = tuner.steps
        self.started = started.setting
        self.ended = ended.setting
        self.measurement = measurement
    }
}
