import SwiftUI
import TranscriberCore

/// The segments as whisper writes them, newest last, capped at the reading width.
struct LivePreview: View {
    let segments: [Segment]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if segments.isEmpty {
                    Text("Listening… the first lines appear after about 30 seconds of audio.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(segments.enumerated()), id: \.offset) { i, segment in
                            Text(segment.text).textSelection(.enabled).id(i)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .onChange(of: segments.count) { _, count in
                if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
        }
        .frame(maxWidth: readingWidth)
        .frame(maxWidth: .infinity)
    }
}

let readingWidth: CGFloat = 720
