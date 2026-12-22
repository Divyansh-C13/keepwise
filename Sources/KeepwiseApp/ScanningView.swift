import SwiftUI
import KeepwiseCore

/// Shown instead of Home while the very first folder is read: how far it is, and the photos as they come in.
struct ScanningView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(JobRunner.self) private var jobs
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var latest: [MediaItem] = []
    @State private var columns = 7
    /// Three full rows.
    private var shown: Int { columns * 3 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(jobs.cancelling ? "Stopping…" : "Getting to know your photos").font(Theme.caption(30, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Keepwise reads dates, places, faces and text, and looks for copies. It all happens on this Mac, and nothing is moved or changed.")
                        .font(.system(size: Theme.sz(14))).foregroundStyle(.secondary)
                        .frame(maxWidth: 620, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    if jobs.indeterminate { ProgressView().progressViewStyle(.linear) }
                    else { ProgressView(value: jobs.fraction).progressViewStyle(.linear) }
                    HStack(spacing: 8) {
                        Text(status).monospacedDigit()
                        Spacer(minLength: 8)
                        Button(jobs.cancelling ? "Stopping…" : "Stop") { jobs.cancel() }.disabled(jobs.cancelling)
                            .help("What has been read so far is kept. Add the folder again to carry on from there.")
                    }
                    .font(.system(size: Theme.sz(13))).foregroundStyle(.secondary)
                }
                .tint(Theme.indigo)
                .accessibilityElement(children: .contain)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
                    ForEach(latest.prefix(shown)) { ScanTile(item: $0).transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity)) }
                    ForEach(min(latest.count, shown)..<shown, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)).aspectRatio(1, contentMode: .fit)
                    }
                }
                .accessibilityHidden(true)
                .onGeometryChange(for: Int.self) { max(3, Int($0.size.width / 140)) } action: { columns = $0 }
            }
            .padding(28)
            .frame(maxWidth: 1180, alignment: .leading)
        }
        .background(Theme.lightbox)
        .task {
            while !Task.isCancelled {
                let found = await store.counter.latestPhotos(shown)
                if found.map(\.path) != latest.map(\.path) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { latest = found }
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private var status: String {
        guard !jobs.indeterminate else { return "Looking for files…" }
        return "\(jobs.done.formatted()) of \(jobs.total.fileCountText)" + (jobs.etaText.map { " · \($0)" } ?? "")
    }
}

private struct ScanTile: View {
    let item: MediaItem
    @State private var image: NSImage?
    var body: some View {
        Color.primary.opacity(0.05).aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task { image = await ThumbnailStore.shared.thumbnail(path: item.path, sha: item.sha, kind: item.kind) }
    }
}
