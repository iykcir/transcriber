import SwiftUI

/// A slim progress bar with its label and Cancel.
struct ProgressStrip: View {
    let label: String
    let fraction: Double
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ProgressView(value: fraction).progressViewStyle(.linear)
                .accessibilityLabel("Transcription progress")
            Text(label).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                .fixedSize()
            Button("Cancel", action: cancel).controlSize(.small)
        }
    }
}

#Preview {
    ProgressStrip(label: "Transcribing… 42%", fraction: 0.42, cancel: {}).padding().frame(width: 500)
}
