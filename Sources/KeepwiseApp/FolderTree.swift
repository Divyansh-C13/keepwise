import SwiftUI
import AppKit
import KeepwiseCore

/// One row of the folder tree: a folder, its subfolders, and totals for everything under it.
struct FolderNode: Identifiable, Equatable {
    var id: String { path }
    let path: String
    /// What the row shows: the folder name, or several joined ("Photos › WhatsApp") when a chain of folders holds
    /// nothing but one subfolder.
    var label: String
    var children: [FolderNode] = []
    /// Totals for this folder and everything under it.
    var files = 0
    var bytes: Int64 = 0
    var toDecide = 0
    var newSinceReview = 0
    /// Folders with files under (and including) this one, and how many of those you've reviewed.
    var folders = 0
    var reviewedFolders = 0
    var lastReviewed: String?
    /// Has files of its own (not only in subfolders).
    var hasFiles = false
    /// Reviewed itself (its own files).
    var selfReviewed = false

    /// Folders with files, in the order the tree shows them.
    static func flatten(_ nodes: [FolderNode]) -> [FolderNode] {
        nodes.flatMap { n in (n.hasFiles ? [n] : []) + flatten(n.children) }
    }

    /// This folder without the unticked folders inside it, so its numbers match what the page below shows.
    func ticked(hiding hidden: [String]) -> FolderNode {
        guard hidden.contains(where: { FolderScope.isInside($0, path) }) else { return self }
        var n = self
        func add(_ c: FolderNode, _ sign: Int) {
            n.files += sign * c.files; n.bytes += Int64(sign) * c.bytes; n.toDecide += sign * c.toDecide
            n.newSinceReview += sign * c.newSinceReview; n.folders += sign * c.folders; n.reviewedFolders += sign * c.reviewedFolders
        }
        n.children = children.filter { c in !hidden.contains { FolderScope.isInside(c.path, $0) } }.map { $0.ticked(hiding: hidden) }
        children.forEach { add($0, -1) }
        n.children.forEach { add($0, 1) }
        return n
    }

    var isReviewed: Bool { folders > 0 && reviewedFolders == folders }
    var isPartlyReviewed: Bool { reviewedFolders > 0 && reviewedFolders < folders }

    /// Icon for the row: what you said it's for, or else a drive, your home folder, a phone backup or a plain folder.
    var symbol = "folder"
    /// What you said this very folder is for (not one above it).
    var purpose: FolderPurpose?

    /// Builds the tree from per-folder numbers, one row per real folder: drive → folder → subfolder → …
    static func build(_ stats: [FolderStat], reviews: [String: FolderReview], added: Set<String> = [], notes: FolderNotes = FolderNotes()) -> [FolderNode] {
        guard !stats.isEmpty else { return [] }
        final class Trie {
            var kids: [String: Trie] = [:]
            var stat: FolderStat?
        }
        let home = NSHomeDirectory()
        /// Where a path's tree starts: the drive it's on (/Volumes/Photos), your home folder, or the top folder.
        let chosen = added.sorted { $0.count < $1.count }
        func root(of p: String) -> (path: String, label: String, symbol: String) {
            if let root = chosen.first(where: { FolderScope.isInside(p, $0) }), !p.hasPrefix("/Volumes/"), root != "/" {
                return (root, (root as NSString).lastPathComponent, "folder")
            }
            if p == home || p.hasPrefix(home + "/") { return (home, "Home", "house") }
            let c = p.split(separator: "/").map(String.init)
            if c.first == "Volumes", c.count >= 2 { return ("/Volumes/" + c[1], c[1], "externaldrive") }
            return ("/" + (c.first ?? ""), c.first ?? "/", "internaldrive")
        }
        var roots: [String: (label: String, symbol: String, trie: Trie)] = [:]
        for s in stats {
            let r = root(of: s.path)
            if roots[r.path] == nil { roots[r.path] = (r.label, r.symbol, Trie()) }
            var t = roots[r.path]!.trie
            for c in s.path.dropFirst(r.path.count).split(separator: "/").map(String.init) {
                if t.kids[c] == nil { t.kids[c] = Trie() }
                t = t.kids[c]!
            }
            t.stat = s
        }
        func icon(_ name: String) -> String {
            let n = name.lowercased()
            if n.contains("iphone") || n.contains("android") || n.contains("phone") { return "iphone" }
            if n.contains("ipad") { return "ipad" }
            if n.contains("whatsapp") { return "message" }
            if n.contains("camera") || n == "dcim" || n.contains("recently added") { return "camera" }
            return "folder"
        }
        func node(_ t: Trie, path: String, label: String, symbol: String, isRoot: Bool) -> FolderNode {
            var n = FolderNode(path: path, label: label)
            n.purpose = notes[path]?.purpose
            // A drive still looks like a drive.
            n.symbol = isRoot ? symbol : n.purpose?.symbol ?? symbol
            n.children = t.kids.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { node(t.kids[$0]!, path: path == "/" ? "/" + $0 : path + "/" + $0, label: $0, symbol: icon($0), isRoot: false) }
            if let s = t.stat {
                n.files = s.files; n.bytes = s.bytes; n.toDecide = s.toDecide; n.newSinceReview = s.newSinceReview
                n.folders = 1; n.hasFiles = true
                if let r = reviews[s.path] { n.reviewedFolders = 1; n.lastReviewed = r.reviewedAt; n.selfReviewed = true }
            }
            for c in n.children {
                n.files += c.files; n.bytes += c.bytes; n.toDecide += c.toDecide; n.newSinceReview += c.newSinceReview
                n.folders += c.folders; n.reviewedFolders += c.reviewedFolders
                if let r = c.lastReviewed, r > (n.lastReviewed ?? "") { n.lastReviewed = r }
            }
            // Collapse empty single-child intermediate folders into joined path segments (e.g. "Archive / 2024 / Photos"),
            // while preserving root nodes (such as volume roots and Home) and explicitly added folders.
            if !isRoot, !n.hasFiles, n.children.count == 1, !added.contains(n.path), notes[n.path] == nil, var only = n.children.first {
                only.label = n.label + " / " + only.label
                return only
            }
            return n
        }
        return roots.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { k in
            let r = roots[k]!
            return node(r.trie, path: k, label: r.label, symbol: r.symbol, isRoot: true)
        }
    }

    /// The folders from the top of the tree down to `path` (for the "you are here" trail).
    static func trail(to path: String, in nodes: [FolderNode]) -> [FolderNode] {
        for n in nodes where FolderScope.isInside(path, n.path) {
            return n.path == path ? [n] : [n] + trail(to: path, in: n.children)
        }
        return []
    }

    /// The node for `path` anywhere in `nodes`.
    static func find(_ path: String, in nodes: [FolderNode]) -> FolderNode? {
        for n in nodes {
            if n.path == path { return n }
            if FolderScope.isInside(path, n.path), let f = find(path, in: n.children) { return f }
        }
        return nil
    }
}

/// Sidebar section: every scanned folder as a tree, one row per folder like Finder's list view. Click a folder to
/// see only its files (it opens to show its subfolders too); the arrow opens or closes it; ticks show what you've
/// reviewed.
struct FolderTreeSection: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        let tree = store.folderTree
        if !tree.isEmpty {
            Section {
                allFoldersRow(tree)
                ForEach(visibleRows(tree), id: \.node.path) { r in FolderRow(node: r.node, depth: r.depth) }
            } header: {
                SidebarHeader("Folders")
            }
        }
    }

    /// The rows currently showing: every top folder, and the insides of the open ones.
    private func visibleRows(_ nodes: [FolderNode], depth: Int = 0) -> [(node: FolderNode, depth: Int)] {
        nodes.flatMap { n in
            [(n, depth)] + (store.isFolderOpen(n, depth: depth) ? visibleRows(n.children, depth: depth + 1) : [])
        }
    }

    private func allFoldersRow(_ tree: [FolderNode]) -> some View {
        let total = tree.reduce(0) { $0 + $1.folders }, done = tree.reduce(0) { $0 + $1.reviewedFolders }
        let selected = store.scopeFolder == nil
        return VStack(alignment: .leading, spacing: 2) {
        Button { store.scopeFolder = nil } label: {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up").foregroundStyle(Theme.indigo).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.hiddenFolders.isEmpty ? "All folders" : "All ticked folders").font(.system(size: Theme.sz(13)))
                    if done > 0 { Text("\(done) of \(total) folders reviewed").font(.system(size: Theme.sz(11))).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 4)
            }
            .padding(.vertical, 3).padding(.horizontal, 6)
            .background(selected ? Theme.indigo.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show files from every ticked folder")
        hiddenSummary
        }
    }

    /// "2 folders hidden · 1 drive offline   Show All": always clear that something is left out.
    @ViewBuilder private var hiddenSummary: some View {
        let hidden = store.hiddenFolders
        if !hidden.isEmpty {
            let drives = hidden.filter { store.offlineDrives.contains($0) }.count
            let others = hidden.count - drives
            let parts = (others > 0 ? ["\(others) \(others == 1 ? "folder" : "folders") unticked"] : [])
                + (drives > 0 ? ["\(drives) \(drives == 1 ? "drive" : "drives") offline"] : [])
            let summaryText = parts.joined(separator: " · ")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash").foregroundStyle(.secondary)
                    Text(summaryText).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    showAllButton
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "eye.slash").foregroundStyle(.secondary)
                        Text(summaryText).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    showAllButton
                }
            }
            .font(.system(size: Theme.sz(11.5)))
            .padding(.horizontal, 6).padding(.bottom, 2)
        }
    }

    private var showAllButton: some View {
        Button("Show All") { store.showAllFolders() }
            .buttonStyle(.borderless).foregroundStyle(Theme.indigo)
            .help("Tick every folder again, offline drives too")
    }
}

struct FolderRow: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let node: FolderNode
    let depth: Int

    private var selected: Bool { store.scopeFolder == node.path }
    private var open: Bool { store.isFolderOpen(node, depth: depth) }

    var body: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(depth) * 12, height: 1)
            // A large target for the arrow: easy to hit, and it only opens or closes.
            Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { store.setFolderOpen(node.path, !open) } } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: Theme.sz(10), weight: .bold))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(node.children.isEmpty ? 0 : 1)
            .disabled(node.children.isEmpty)
            .accessibilityLabel(open ? "Close \(node.label)" : "Open \(node.label)")
            .help(open ? "Hide the folders inside" : "Show the folders inside")

            tickBox

            Button {
                store.scopeFolder = node.path
                if !node.children.isEmpty, !open { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { store.setFolderOpen(node.path, true) } }
            } label: {
                HStack(alignment: .center, spacing: 7) {
                    statusIcon.font(.system(size: Theme.sz(13))).frame(width: 22)
                    Text(Self.breakable(node.label))
                        .font(.system(size: Theme.sz(13), weight: selected ? .semibold : .regular))
                        .lineLimit(2).truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    badges
                }
                .padding(.vertical, 3).padding(.horizontal, 5)
                .background(selected ? Theme.indigo.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(tick == .off ? 0.45 : 1)
            .help(helpText)
            .accessibilityLabel("\(node.label), \(node.files.fileCountText)\(node.isReviewed ? ", reviewed" : "")\(node.toDecide > 0 ? ", \(node.toDecide.formatted()) to review" : "")")
            .accessibilityHint("Shows only this folder")
        }
        .contextMenu {
            Button("Show Only This Folder") { store.scopeFolder = node.path }
            Button(tick == .off ? "Tick (Show This Folder)" : "Untick (Hide This Folder)") { store.toggleFolderTick(node.path) }
            Divider()
            Button("What’s in This Folder…") { store.describing = FolderNoteRequest(path: node.path) }
            Divider()
            if node.isReviewed {
                Button("Mark as Not Reviewed") { store.unmarkFolderReviewed(node.path) }
            } else {
                Button("Mark as Reviewed") { store.markFolderReviewed(node.path, keepRest: false) }
            }
            if store.addedFolders.contains(node.path) {
                Divider()
                if store.journalFolders.contains(node.path) {
                    Button("Stop Keeping a Copy on the Drive") { store.setJournal(false, folder: node.path) }
                } else {
                    Button("Keep a Copy of AI Results on the Drive") { store.setJournal(true, folder: node.path) }
                        .disabled(offline)
                }
            }
            Divider()
            Button("Check for New Files") { store.jobs?.checkForNewFiles(in: node.path, store: store) }
                .disabled(offline || store.jobs?.running == true)
            Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: node.path) }
                .disabled(offline)
            Divider()
            Button("Remove from Library…") { store.confirmRemoveFromLibrary(node.path) }
        }
    }

    private var tick: FolderSelection.State { store.tickState(node.path) }
    /// A drive that isn't plugged in (only its own row says so; the folders inside are greyed by their tick).
    private var offline: Bool { store.offlineDrives.contains(node.path) }

    /// Ticked folders show everywhere in Keepwise; unticked ones are hidden (nothing is deleted).
    private var tickBox: some View {
        Button { store.toggleFolderTick(node.path) } label: {
            Image(systemName: tick == .on ? "checkmark.square.fill" : tick == .mixed ? "minus.square.fill" : "square")
                .font(.system(size: Theme.sz(13)))
                .foregroundStyle(tick == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.indigo))
                .frame(width: 22, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show \(node.label)")
        .accessibilityValue(tick == .on ? "ticked" : tick == .mixed ? "partly ticked" : "not ticked")
        .help(offline && tick == .off
              ? "This drive isn't plugged in, so it's hidden. Tick to see what Keepwise knows about it."
              : tick == .off ? "Hidden everywhere in Keepwise. Tick to show it again."
              : "Shown everywhere in Keepwise. Untick to hide it (nothing is deleted).")
    }

    /// Lets long names like "Phone_Backups" wrap at the underscore instead of mid-word.
    static func breakable(_ s: String) -> String {
        var out = ""
        for c in s { out.append(c); if c == "_" || c == "-" || c == "." { out.append("\u{200B}") } }
        return out
    }

    @ViewBuilder private var badges: some View {
        if offline {
            Text("Offline").font(.system(size: Theme.sz(10.5), weight: .semibold))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Color.secondary.opacity(0.18), in: Capsule()).foregroundStyle(.secondary)
                .help("This drive isn't plugged in. Keepwise keeps everything it knew about it.")
        }
        // An open folder's subfolders show their own numbers.
        if !open && node.newSinceReview > 0 {
            Text("\(node.newSinceReview) new").font(.system(size: Theme.sz(10.5), weight: .semibold))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Theme.indigo.opacity(0.2), in: Capsule()).foregroundStyle(Theme.indigo)
        }
        Text(node.files.formatted()).font(.system(size: Theme.sz(11.5)).monospacedDigit()).foregroundStyle(.secondary)
    }

    /// What the folder is (drive, phone, folder), with a small tick when it's reviewed or half-circle when partly.
    private var statusIcon: some View {
        Image(systemName: node.symbol + (selected && !["iphone", "ipad", "camera"].contains(node.symbol) ? ".fill" : ""))
            .foregroundStyle(selected ? Theme.indigo : .secondary)
            .overlay(alignment: .bottomTrailing) {
                if node.isReviewed || node.isPartlyReviewed {
                    Image(systemName: node.isReviewed ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                        .font(.system(size: Theme.sz(9), weight: .bold))
                        .foregroundStyle(Theme.leaf)
                        .background(Circle().fill(.background).padding(-1))
                        .offset(x: 4, y: 3)
                }
            }
    }

    private var helpText: String {
        var s = node.path + "\n\(node.files.fileCountText)"
        if let p = store.folderNotes.purpose(of: node.path) { s += "\n\(p.title)" }
        if let about = store.folderNotes.about(node.path) { s += "\n“\(about)”" }
        if node.toDecide > 0 { s += ", \(node.toDecide.formatted()) to review" }
        if node.isReviewed, let d = node.lastReviewed { s += "\nReviewed \(FolderScopeBanner.day(d))" }
        else if node.isPartlyReviewed { s += "\n\(node.reviewedFolders) of \(node.folders) folders reviewed" }
        if node.newSinceReview > 0 { s += "\n\(node.newSinceReview) new since you reviewed it" }
        if offline { s += "\nOffline: plug the drive in to open these files" }
        else if tick == .off { s += "\nUnticked: hidden everywhere in Keepwise" }
        return s
    }
}

/// Above the content while narrowed to a folder: where you are, what's left, and the buttons to finish it and
/// move on.
struct FolderScopeBanner: View {
    @Environment(LibraryStore.self) private var store
    @AppStorage("simpleControls") private var simple = false
    @State private var confirming = false
    var onReviewTogether: (() -> Void)? = nil

    static func day(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter().date(from: iso) else { return iso }
        return d.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        if let scope = store.scopeFolder {
            let node = FolderNode.find(scope, in: store.folderTree)?
                .ticked(hiding: store.folderSelection.hiddenFolders(offline: store.offlineDrives, within: scope))
            let reviewed = node?.isReviewed == true && node?.newSinceReview == 0
            VStack(alignment: .leading, spacing: 8) {
            pathTrail(scope)
            // One row when there's room; in a narrow window or at 200% text the buttons wrap cleanly below.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    title(scope, node: node, reviewed: reviewed)
                    Spacer(minLength: 8)
                    buttons(scope, node: node, reviewed: reviewed)
                }
                VStack(alignment: .leading, spacing: 8) {
                    title(scope, node: node, reviewed: reviewed)
                    FlowLayout(spacing: 8) { buttons(scope, node: node, reviewed: reviewed) }
                }
            }
            if let kids = node?.children, !kids.isEmpty { subfolders(kids) }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background((reviewed ? Theme.leaf : Theme.indigo).opacity(0.10))
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
            .confirmationDialog(dialogTitle(node), isPresented: $confirming) {
                Button("Keep the Rest and Mark Reviewed") { store.markFolderReviewed(scope, keepRest: true) }
                Button("Only Mark Reviewed") { store.markFolderReviewed(scope, keepRest: false) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Keep the rest if you’re happy with this folder: anything suggested for cleanup stays suggested, and your own choices don’t change. No files move.")
            }
        }
    }

    private func title(_ scope: String, node: FolderNode?, reviewed: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: reviewed ? "checkmark.circle.fill" : "folder.fill")
                .font(.system(size: Theme.sz(20))).foregroundStyle(reviewed ? Theme.leaf : Theme.indigo)
            VStack(alignment: .leading, spacing: 2) {
                Text(node?.label ?? (scope as NSString).lastPathComponent)
                    .font(.system(size: Theme.sz(15), weight: .semibold))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(subtitle(node, reviewed: reviewed)).font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                FolderNoteLine(folder: scope).padding(.top, 2)
            }
            .help(scope)
        }
    }

    @ViewBuilder private func buttons(_ scope: String, node: FolderNode?, reviewed: Bool) -> some View {
        let hasPhotos = store.kindCounts.contains { $0.0 == .photo && $0.1 > 0 }
        let isOffline = store.offlineDrives.contains { FolderScope.isInside(scope, $0) }
        if !simple, hasPhotos, !isOffline, let onReviewTogether {
            Button { onReviewTogether() } label: { Label("Review Together", systemImage: "person.2") }
                .disabled(store.loading || store.reviewOpen)
                .help("Review non-private photos in this folder together.")
        }
        if (node?.newSinceReview ?? 0) > 0 && store.filter != .newFiles {
            Button("Review New") { store.search = ""; store.filter = .newFiles }
        }
        if reviewed {
            Button { store.unmarkFolderReviewed(scope) } label: { Label("Not Reviewed", systemImage: "arrow.uturn.backward") }
                .help("Take the reviewed tick off this folder")
        } else {
            Button {
                if (node?.toDecide ?? 0) > 0 { confirming = true } else { store.markFolderReviewed(scope, keepRest: false) }
            } label: { Label("Mark Folder Reviewed", systemImage: "checkmark.circle") }
            .mainButton(Verdict.keep.buttonFill)
            .help("You've been through this folder (and its subfolders). Keepwise remembers it.")
        }
        Button { store.goToNextFolder() } label: { Label("Next Folder", systemImage: "arrow.right.circle") }
            .help("Go to the next folder you haven't reviewed")
        Button { store.scopeFolder = nil } label: {
            Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle())
        }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
            .help("Show every folder again").accessibilityLabel("Show all folders")
    }

    /// "Photos › Phone_Backups › Old_iPhone › Photos" above the folder name: tap any part to go there.
    private func pathTrail(_ scope: String) -> some View {
        let trail = FolderNode.trail(to: scope, in: store.folderTree).dropLast()
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button { store.scopeFolder = nil } label: { Text("All folders") }
                    .buttonStyle(.plain).foregroundStyle(Theme.indigo)
                ForEach(Array(trail), id: \.path) { n in
                    Image(systemName: "chevron.right").font(.system(size: Theme.sz(9), weight: .semibold)).foregroundStyle(.tertiary)
                    Button { store.scopeFolder = n.path } label: { Text(n.label) }
                        .buttonStyle(.plain).foregroundStyle(Theme.indigo)
                        .help("Go up to \(n.label)")
                }
            }
            .font(.system(size: Theme.sz(12)))
        }
    }

    /// The folders inside this one, as buttons: open one to look at just that folder.
    private func subfolders(_ kids: [FolderNode]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("Folders inside:").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                ForEach(kids) { k in
                    Button { store.scopeFolder = k.path } label: {
                        HStack(spacing: 5) {
                            Image(systemName: k.isReviewed ? "checkmark.circle.fill" : "folder")
                                .foregroundStyle(k.isReviewed ? Theme.leaf : .secondary)
                            Text(k.label)
                            Text(k.files.formatted()).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.system(size: Theme.sz(12)))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(.background.opacity(0.6), in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.hairline))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Open \(k.label)")
                }
            }
        }
    }

    private func dialogTitle(_ n: FolderNode?) -> String {
        "\((n?.toDecide ?? 0).fileCountText) in “\(n?.label ?? "this folder")” \(n?.toDecide == 1 ? "is" : "are") still to review"
    }

    private func subtitle(_ n: FolderNode?, reviewed: Bool) -> String {
        guard let n else { return "Folder" }
        var parts = [n.files.fileCountText, n.bytes.bytesText]
        if reviewed, let d = n.lastReviewed { parts.append("reviewed \(Self.day(d))") }
        else if n.toDecide > 0 { parts.append("\(n.toDecide.formatted()) to review") }
        else { parts.append("nothing left to review") }
        if n.isPartlyReviewed { parts.append("\(n.reviewedFolders) of \(n.folders) subfolders reviewed") }
        if n.newSinceReview > 0 { parts.append("\(n.newSinceReview) new since review") }
        return parts.joined(separator: " · ")
    }
}
