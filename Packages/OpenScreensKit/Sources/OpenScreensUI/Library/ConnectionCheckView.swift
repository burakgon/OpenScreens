import OpenScreensCore
import SwiftUI

/// Tries a computer in each of its modes, one after another, and offers to
/// keep the first one that shows its screen.
struct ConnectionCheckView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var check: ConnectionCheck

    init(check: ConnectionCheck) {
        _check = State(initialValue: check)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(check.trials) { trial in
                        TrialRow(trial: trial, outcome: check.outcomes[trial.id] ?? .waiting)
                    }
                } header: {
                    Text(check.computer.displayName)
                } footer: {
                    Text("Each mode is tried with a connection that only watches: nothing is typed, clicked or shared, and the remote displays stay as they are. The computer keeps its settings unless you choose a mode here.")
                }

                if let interruption = check.interruption {
                    Section {
                        Text(interruption)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Check Connection")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Closing ends the try under way.
                    Button(check.isRunning ? "Stop" : "Done") { dismiss() }
                }
                if !check.isRunning, let trial = check.recommendation {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Use \(trial.title)") {
                            check.use(trial)
                            dismiss()
                        }
                        .disabled(check.isInUse(trial))
                    }
                }
            }
        }
        .task { await check.run() }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 400, idealHeight: 460)
        #endif
    }
}

private struct TrialRow: View {
    let trial: ConnectionCheck.Trial
    let outcome: ConnectionCheck.Outcome

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Label(trial.title, systemImage: trial.quality.symbolName)
                Spacer()
                indicator
            }
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var indicator: some View {
        switch outcome {
        case .waiting:
            EmptyView()
        case .trying:
            ProgressView()
                .controlSize(.small)
        case .works:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityLabel("Works")
        case .noPicture, .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
                .accessibilityLabel("Does not work")
        }
    }

    private var detail: String? {
        switch outcome {
        case .waiting, .trying:
            return nil
        case .works(let firstPicture, let kilobitsPerSecond):
            let seconds = Double(firstPicture.components.seconds)
                + Double(firstPicture.components.attoseconds) / 1e18
            var detail = "Picture after \(String(format: "%.1f", seconds)) s"
            if let kilobitsPerSecond {
                detail += ", then \(StatisticsOverlay.bitrate(kilobitsPerSecond))"
            }
            return detail
        case .noPicture(let reason), .failed(let reason):
            return reason
        }
    }
}
