import SwiftUI
import TranscriberCore

/// The Recent card under the drop zone: icon, name, time and word count, hover ×.
struct RecentsList: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Recent").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.top, 8)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.recents) { item in
                        RecentRow(item: item, open: { model.openRecent(item.id) },
                                  remove: { model.removeRecent(item.id) })
                    }
                }
            }
        }
        .padding(.bottom, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct RecentRow: View {
    let item: HistorySummary
    let open: () -> Void
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 8) {
                    Image(systemName: isLinkSource(item.source) ? "link" : "doc")
                        .foregroundStyle(.secondary).frame(width: 18)
                    Text(item.name).lineLimit(1).truncationMode(.middle).help(item.name)
                    Spacer(minLength: 8)
                    Text(recentMeta(item)).font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: remove) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.borderless)
                .opacity(hovering ? 1 : 0)
                .help("Remove from recents")
                .accessibilityLabel("Remove from recents")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(hovering ? Color.primary.opacity(0.06) : .clear)
        .onHover { hovering = $0 }
    }
}
