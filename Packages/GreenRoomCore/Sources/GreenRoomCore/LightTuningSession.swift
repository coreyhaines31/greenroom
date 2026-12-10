import Foundation

/// Runs the tuner against real lights: measure, change one thing, wait, measure again. The
/// command and the panel both use it, each with its own way of getting a frame.
///
/// With more than one light it works through them in order. The next light gets a turn only
/// when the one before ran out of range or stopped answering, so a second light adds to a key
/// light that's already as bright as it goes.
public struct LightTuningSession: Sendable {
    public var settings: LightTuner.Settings
    /// A frame measured after the last change has settled. Nil when there's no camera to ask
    /// any more, which ends the run.
    public var measure: @Sendable () async -> ShotMeasurement?
    /// Called after each change the light accepted, with the light's name.
    public var onStep: @Sendable (String, LightTuner.Step) async -> Void

    public init(
        settings: LightTuner.Settings = LightTuner.Settings(),
        measure: @escaping @Sendable () async -> ShotMeasurement?,
        onStep: @escaping @Sendable (String, LightTuner.Step) async -> Void = { _, _ in }
    ) {
        self.settings = settings
        self.measure = measure
        self.onStep = onStep
    }

    /// One report for each light that got a turn.
    public func run(_ lights: [ConnectedLight]) async -> [LightTuningReport] {
        var reports: [LightTuningReport] = []
        for light in lights {
            let report = await tune(light)
            reports.append(report)
            guard report.stopped == .lightAtLimit || report.stopped == .lightUnreachable else { break }
        }
        return reports
    }

    func tune(_ light: ConnectedLight) async -> LightTuningReport {
        var tuner = LightTuner(settings: settings)
        var state = light.state
        var last: ShotMeasurement?
        var stopped: LightTuner.Stop?
        while stopped == nil {
            guard !Task.isCancelled, let measurement = await measure() else {
                stopped = .interrupted
                break
            }
            last = measurement
            switch tuner.next(measurement: measurement, light: state) {
            case .change(let wanted):
                do {
                    // What the light says it did, which is what the next frame is judged against.
                    state = try await light.client.set(wanted)
                    if let step = tuner.steps.last { await onStep(light.name, step) }
                } catch {
                    tuner.forgetLastStep()
                    stopped = .lightUnreachable
                }
            case .measureAgain: continue
            case .stop(let stop): stopped = stop
            }
        }
        return LightTuningReport(
            light: light.name, stopped: stopped ?? .interrupted, tuner: tuner, started: light.state, ended: state,
            measurement: last
        )
    }
}
