import SwiftUI
import KeepwiseCore

struct RecentChanges: View {
    @Environment(LibraryStore.self) private var store
    @State private var changes: [DecisionChange] = []
    @State private var expanded = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recently Changed").font(Theme.caption(20, weight: .bold))
            if let error { Text(error).font(.system(size: Theme.sz(12))).foregroundStyle(Theme.brick) }
            if changes.isEmpty { Text("Your manual choices will appear here so you can undo any of them.").foregroundStyle(.secondary) }
            ForEach(changes.prefix(expanded ? 100 : 5)) { change in
                let details = Button {
                    store.filter = .all
                    store.selection = [change.path]
                    store.anchor = change.path
                    NotificationCenter.default.post(name: .showDetails, object: nil)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text((change.path as NSString).lastPathComponent)
                            .font(.system(size: Theme.sz(13), weight: .medium)).lineLimit(2).truncationMode(.middle)
                        Text("\(change.previous?.displayName ?? "Automatic") → \(change.choice?.displayName ?? "Automatic") · \(change.changed.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show \(change.path)")

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        details
                        if change.latest { undoButton(for: change) }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        details
                        if change.latest { undoButton(for: change) }
                    }
                }
                .padding(.vertical, 4)
            }
            if changes.count > 5 {
                Button(expanded ? "Show fewer" : "Show last \(changes.count)") { expanded.toggle() }.buttonStyle(.link)
            }
        }
        .task(id: store.revision) {
            do { changes = try await store.writer.history() }
            catch { self.error = Self.friendlyError(error) }
        }
    }

    private func undoButton(for change: DecisionChange) -> some View {
        Button("Undo") {
            Task {
                do {
                    try await store.writer.undoChoice(change)
                    store.reload()
                    error = nil
                    changes = try await store.writer.history()
                } catch {
                    self.error = Self.friendlyError(error)
                }
            }
        }
    }

    private static func friendlyError(_ err: Error) -> String {
        let raw = String(describing: err)
        if raw.contains("stale") || raw.contains("newer") {
            return "That choice was replaced by a newer change, so it can no longer be undone directly."
        }
        if raw.contains("changed") || raw.contains("digest") {
            return "That file changed on disk since you decided, so Keepwise left it alone."
        }
        return err.localizedDescription
    }
}
