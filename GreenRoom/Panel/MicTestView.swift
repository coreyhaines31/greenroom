import GreenRoomCore
import PanelKit
import SwiftUI

/// Under the Compare list: "Record a test", then what each mic measured and a button that
/// opens the saved clips in Finder, ready to drag into ChatGPT, Gemini, or Claude.
struct MicTestView: View {
    let test: MicTest
    /// Mics in the Compare list that the test leaves out.
    let skipped: [Device]
    let canRecord: Bool
    let record: () -> Void
    @Environment(\.panelTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Button(buttonTitle, action: record)
                    .buttonStyle(.panelCompact)
                    .disabled(!canRecord || test.isRunning)
                    .help("Records \(MicTest.seconds) seconds from every mic at once and saves the clips on "
                        + "your Mac, so you can compare them or ask an AI which sounds better.")
                caption(status)
            }
            if let problem = test.problem {
                caption(problem, color: theme.caution)
            }
            if let entry = test.result, let session = entry.session {
                results(session)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var buttonTitle: String {
        switch test.phase {
        case .idle: "Record a test"
        case .opening: "Opening…"
        case .recording(let left): "Talk… \(left)"
        case .saving: "Saving…"
        }
    }

    private var status: String {
        switch test.phase {
        case .idle:
            guard !skipped.isEmpty else { return "Say a sentence or two. Every mic records it at once." }
            let names = skipped.map(\.name).joined(separator: ", ")
            return "Every mic records at once, except \(names): switch to it first to include it."
        case .opening(let take, let total, let mics):
            return take > 1 ? "Take \(take) of \(total): say the same thing again for \(mics)." : "Opening \(mics)…"
        case .recording:
            return "Recording. Keep talking until the count ends."
        case .saving:
            return "Measuring the clips…"
        }
    }

    private func results(_ session: MicTestSession) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(session.clips.enumerated()), id: \.offset) { _, clip in
                // The numbers go under the name: side by side, a long name and they don't both fit.
                VStack(alignment: .leading, spacing: 1) {
                    Text(clip.name)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(Self.summary(clip))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(clip.metrics.clippedSamples > 0 ? theme.caution : theme.sub)
                }
                .accessibilityElement(children: .combine)
            }
            ForEach(session.failures, id: \.name) { failure in
                caption("\(failure.name) wasn't recorded. \(failure.reason)", color: theme.caution)
            }
            if !session.simultaneous {
                caption("These were separate takes, so small differences in level are you, not the mic.")
            }
            HStack(alignment: .center, spacing: 8) {
                Button("Reveal for AI") { test.reveal() }
                    .buttonStyle(.panelCompact)
                    .help("Opens the clips in Finder. Nothing is sent anywhere until you share them.")
                caption("Drag the “matched” clips and ai-prompt.md into ChatGPT, Gemini, or Claude.")
            }
            .padding(.top, 2)
        }
    }

    private func caption(_ text: String, color: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(color ?? theme.sub)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// "Voice −23 dB · noise −61 dB", and a warning when the mic clipped.
    static func summary(_ clip: MicTestSession.Clip) -> String {
        let levels = String(
            format: "Voice %.0f dB · noise %.0f dB", clip.metrics.speechDBFS, clip.metrics.noiseFloorDBFS
        )
        return clip.metrics.clippedSamples > 0 ? "Clipped · \(levels)" : levels
    }
}
