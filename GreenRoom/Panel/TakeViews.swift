import GreenRoomCore
import SwiftUI

/// "Record a take" at the top of the Record Preview, by the readiness check. Click to record, click again to stop;
/// the report opens when the take has been checked.
struct TakeControl: View {
    let takes: TakeRecording
    /// What Green Room's own recorder records. OBS records its own scene.
    let microphone: Device?
    let camera: Device?
    /// The preview keeps its controls up while this is showing.
    @Binding var showingReport: Bool
    @AppStorage(TakeRecording.obsKey) private var usesOBS = false

    var body: some View {
        HStack(spacing: 8) {
            Button { takes.toggle(microphone: microphone, camera: camera) } label: { label.pill() }
                .buttonStyle(.plain)
                .disabled(takes.phase == .starting || takes.phase == .finishing)
                .help(usesOBS ? "Starts and stops recording in OBS, then checks the take."
                      : "Records your camera and mic to Movies › Green Room, then checks the take.")
            if hasResult {
                Button { showingReport.toggle() } label: { resultLabel.pill() }
                    .buttonStyle(.plain)
                    .help("How the last take came out")
                    .accessibilityLabel("Last take")
            }
        }
        .popover(isPresented: $showingReport, arrowEdge: .bottom) {
            TakeReportView(takes: takes)
        }
        .onChange(of: takes.phase) {
            if hasResult { showingReport = true }
        }
    }

    /// A finished take, or the reason there isn't one.
    private var hasResult: Bool {
        takes.phase == .idle && (takes.take != nil || takes.error != nil)
    }

    @ViewBuilder private var label: some View {
        switch takes.phase {
        case .idle:
            Label("Record a take", systemImage: "record.circle")
        case .starting:
            Text("Starting…")
        case .recording(let since):
            TimelineView(.periodic(from: since, by: 1)) { context in
                Label {
                    Text("Stop · \(Self.elapsed(from: since, to: context.date))").monospacedDigit()
                } icon: {
                    Image(systemName: "stop.circle.fill").foregroundStyle(.red)
                }
            }
        case .finishing:
            Text("Checking…")
        }
    }

    @ViewBuilder private var resultLabel: some View {
        if let report = takes.report {
            Label {
                Text("\(report.score)").monospacedDigit()
            } icon: {
                Image(systemName: report.issues.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(report.issues.isEmpty ? .green : .orange)
            }
        } else {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    /// Minutes and seconds, like 0:07.
    static func elapsed(from start: Date, to now: Date) -> String {
        Duration.seconds(max(0, Int(now.timeIntervalSince(start)))).formatted(.time(pattern: .minuteSecond))
    }
}

/// How the last take came out: the score, what to fix, and where the file is.
struct TakeReportView: View {
    let takes: TakeRecording

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = takes.error {
                problem(error)
            }
            if let take = takes.take {
                if let report = take.report {
                    score(report)
                    issues(report)
                } else if let reason = take.evaluationError {
                    problem(reason)
                }
                Text(URL(fileURLWithPath: take.file).lastPathComponent)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Button("Show in Finder") { takes.showInFinder() }
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
    }

    private func score(_ report: TakeReport) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(report.score)").font(.system(size: 34, weight: .semibold)).monospacedDigit()
            Text("out of 100").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func issues(_ report: TakeReport) -> some View {
        if report.issues.isEmpty {
            Label {
                Text("Nothing to fix.").font(.callout)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }
        ForEach(report.issues, id: \.kind) { issue in
            problem(issue.message)
        }
    }

    private func problem(_ text: String) -> some View {
        Label {
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}
