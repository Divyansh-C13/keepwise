import SwiftUI
import KeepwiseCore

/// Only group visible matches. A cover is a visual preference, independent of Keep or Cleanup.
struct StackGrid: View {
    @Environment(LibraryStore.self) private var store
    let thumbSize: Double
    @State private var groups: [StackGroup] = []
    @State private var focusedGroupID: Int?
    @State private var gridWidth: CGFloat = 800
    @FocusState private var gridFocused: Bool

    private struct StackGroup: Identifiable {
        let id: Int
        let items: [MediaItem]
    }

    private var colMin: CGFloat { max(Theme.sz(180), thumbSize) }
    private var columnCount: Int { max(1, Int((gridWidth - 36 + 16) / (colMin + 16))) }

    private func coverKey(for id: Int) -> String { "stack.\(store.db.url.path).\(id)" }

    private func preferredCover(for group: StackGroup, preferred: String) -> MediaItem {
        group.items.first { $0.path == preferred }
            ?? group.items.first { $0.verdict == .keep }
            ?? group.items.first { $0.bestOfGroup == true }
            ?? group.items[0]
    }

    private func openGroup(_ group: StackGroup, cover: MediaItem) {
        focusedGroupID = group.id
        let live = group.items.filter { !$0.missing && !$0.moved }
        if live.count > 1 {
            let anchor = live.contains(where: { $0.path == cover.path }) ? cover : live[0]
            let paths = [anchor.path] + live.filter { $0.path != anchor.path }.map(\.path)
            store.comparison = ComparisonRequest(paths: paths, group: group.id)
        } else {
            let target = live.first ?? cover
            store.selection = [target.path]
            NotificationCenter.default.post(name: .showDetails, object: nil)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: colMin), spacing: 16)], spacing: 18) {
                    ForEach(groups) { group in
                        StackCard(
                            groupID: group.id,
                            items: group.items,
                            coverKey: coverKey(for: group.id),
                            isFocused: focusedGroupID == group.id
                        ) { cover in
                            openGroup(group, cover: cover)
                        }
                        .id(group.id)
                    }
                }
                .padding(18)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            .focusable()
            .focused($gridFocused)
            .focusEffectDisabled()
            .accessibilityLabel("Similar photo stacks")
            .accessibilityHint("Use arrow keys to move between stacks, and Return or Space to compare.")
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                guard !groups.isEmpty else { return .ignored }
                let delta: Int
                switch press.key {
                case .leftArrow: delta = -1
                case .rightArrow: delta = 1
                case .upArrow: delta = -columnCount
                case .downArrow: delta = columnCount
                default: return .ignored
                }
                let nextIndex: Int
                if let current = focusedGroupID, let idx = groups.firstIndex(where: { $0.id == current }) {
                    nextIndex = min(max(idx + delta, 0), groups.count - 1)
                } else {
                    nextIndex = 0
                }
                let nextGroup = groups[nextIndex]
                focusedGroupID = nextGroup.id
                proxy.scrollTo(nextGroup.id)
                let pref = UserDefaults.standard.string(forKey: coverKey(for: nextGroup.id)) ?? ""
                let cover = preferredCover(for: nextGroup, preferred: pref)
                VoiceOver.announce("\(cover.filename), \(nextGroup.items.count) similar photos")
                return .handled
            }
            .onKeyPress(keys: [.return, .space]) { _ in
                guard let id = focusedGroupID ?? groups.first?.id,
                      let group = groups.first(where: { $0.id == id }) else { return .ignored }
                let pref = UserDefaults.standard.string(forKey: coverKey(for: group.id)) ?? ""
                let cover = preferredCover(for: group, preferred: pref)
                openGroup(group, cover: cover)
                return .handled
            }
            .onAppear { gridFocused = true }
            .task(id: store.revision) {
                var grouped: [Int: [MediaItem]] = [:]
                var order: [Int] = []
                for item in store.items {
                    guard let key = item.nearGroup else { continue }
                    if grouped[key] == nil { order.append(key) }
                    grouped[key, default: []].append(item)
                }
                groups = order.compactMap { id in grouped[id].map { StackGroup(id: id, items: $0) } }
                if let id = focusedGroupID, !groups.contains(where: { $0.id == id }) {
                    focusedGroupID = groups.first?.id
                }
            }
        }
    }
}

private struct StackCard: View {
    let groupID: Int
    let items: [MediaItem]
    let isFocused: Bool
    let onOpen: (MediaItem) -> Void
    @AppStorage private var preferred: String

    init(groupID: Int, items: [MediaItem], coverKey: String, isFocused: Bool, onOpen: @escaping (MediaItem) -> Void) {
        self.groupID = groupID
        self.items = items
        self.isFocused = isFocused
        self.onOpen = onOpen
        _preferred = AppStorage(wrappedValue: "", coverKey)
    }

    var body: some View {
        let cover = items.first { $0.path == preferred }
            ?? items.first { $0.verdict == .keep }
            ?? items.first { $0.bestOfGroup == true }
            ?? items[0]
        VStack(alignment: .leading, spacing: 8) {
            Button {
                onOpen(cover)
            } label: {
                Tile(item: cover, selected: isFocused)
                    .overlay(alignment: .bottomTrailing) {
                        Label(items.count.formatted(), systemImage: "square.stack.3d.up.fill")
                            .font(.system(size: Theme.sz(12), weight: .semibold)).monospacedDigit()
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                            .padding(6)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(items.count > 1 ? "\(cover.filename), \(items.count) similar photos. Compare" : "\(cover.filename). Show photo")
            .accessibilityAddTraits(isFocused ? .isSelected : [])

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text(cover.filename).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    coverMenu(cover: cover)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(cover.filename).lineLimit(2).truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                    coverMenu(cover: cover)
                }
            }
        }
    }

    @ViewBuilder private func coverMenu(cover: MediaItem) -> some View {
        if items.count > 1 {
            Menu("Cover") {
                ForEach(items) { item in
                    Button { preferred = item.path } label: {
                        Label(item.filename, systemImage: item.path == cover.path ? "checkmark" : "photo")
                    }.help(item.path)
                }
                Divider()
                Button("Use Suggested Cover") { preferred = "" }
            }
            .fixedSize()
            .help("Change the cover without changing your decisions.")
        }
    }
}
