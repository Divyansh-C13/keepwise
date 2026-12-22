import SwiftUI
import AppKit
import Quartz
import KeepwiseCore

/// Coordinates native macOS Spacebar Quick Look (`QLPreviewPanel`) for the currently selected files.
@MainActor
final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookCoordinator()
    private var urls: [URL] = []

    func toggle(paths: [String]) {
        let valid = paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        guard !valid.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
            return
        }
        urls = valid
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func updateIfVisible(paths: [String]) {
        guard let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        let valid = paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        if valid.isEmpty {
            panel.orderOut(nil)
        } else {
            urls = valid
            panel.dataSource = self
            panel.delegate = self
            panel.reloadData()
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { urls[index] as NSURL }
    }
}

/// Contact-sheet grid grouped by day (or by document class / folder type). One lazy grid with pinned section headers,
/// so only the tiles on screen exist even for 20,000 files. Tiles are square; the verdict is a corner mark, junk is
/// dimmed, captions appear on hover. Click selects instantly; double-click opens; arrow keys move, Shift/⌘ extend.
struct GridView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    var thumbSize: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sharePaths: [String] = []
    @State private var cursor: String?
    @FocusState private var focused: Bool
    @State private var width: CGFloat = 800

    private static let spacing: CGFloat = 4

    var body: some View {
        ScrollViewReader { proxy in
            scrollGrid
                .background(Theme.lightbox)
                .sheet(isPresented: Binding(get: { !sharePaths.isEmpty }, set: { if !$0 { sharePaths = [] } })) {
                    SharePreview(paths: sharePaths).textSizeRoot()
                }
                .focusable()
                .focused($focused)
                // The selected tiles draw their own borders. Keep keyboard focus off the grid's outer edge.
                .focusEffectDisabled()
                .accessibilityLabel("File grid")
                .accessibilityHint("Use the arrow keys to navigate. Hold Shift to select a range.")
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                    let extending = press.modifiers.contains(.shift)
                    switch press.key {
                    case .leftArrow: return horizontal(-1, proxy, extending: extending)
                    case .rightArrow: return horizontal(1, proxy, extending: extending)
                    case .upArrow: return vertical(-1, proxy, extending: extending)
                    case .downArrow: return vertical(1, proxy, extending: extending)
                    default: return .ignored
                    }
                }
                .onKeyPress(.return) {
                    guard let p = store.selection.first, store.selection.count == 1 else { return .ignored }
                    guard !isUnavailable(path: p) else { return .handled }
                    NSWorkspace.shared.open(URL(fileURLWithPath: p)); return .handled
                }
                .onKeyPress(.space) {
                    guard !store.selection.isEmpty else { return .ignored }
                    let ordered = store.items.map(\.path).filter { store.selection.contains($0) }
                    let available = (ordered.isEmpty ? Array(store.selection) : ordered).filter { !isUnavailable(path: $0) }
                    guard !available.isEmpty else { return .handled }
                    QuickLookCoordinator.shared.toggle(paths: available)
                    return .handled
                }
                .onKeyPress(keys: [KeyEquivalent("a"), KeyEquivalent("A")]) { press in
                    guard press.modifiers == .command, !store.items.isEmpty else { return .ignored }
                    store.selection = Set(store.items.map(\.path))
                    store.anchor = store.items.first?.path
                    if store.isTruncated { store.showToast("Selected \(store.items.count.formatted()) loaded files out of \(store.matchingTotal.formatted()) matches.") }
                    return .handled
                }
                .onAppear { focused = true }
                .onChange(of: store.selection) {
                    let ordered = store.items.filter { store.selection.contains($0.path) && !isUnavailable($0) }.map(\.path)
                    QuickLookCoordinator.shared.updateIfVisible(paths: ordered)
                }
                // The details panel, the size slider and the window's width change the columns: stay on your file.
                .onChange(of: columns) {
                    if let path = store.anchor, store.selection.contains(path) { proxy.scrollTo(path, anchor: .center) }
                }
                .onChange(of: store.anchor, initial: true) {
                    if let path = store.anchor, store.selection.count == 1 { proxy.scrollTo(path) }
                }
        }
    }

    private var scrollGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: thumbSize, maximum: thumbSize * 1.35), spacing: Self.spacing)],
                      alignment: .leading, spacing: Self.spacing, pinnedViews: [.sectionHeaders]) {
                ForEach(store.sections) { section in
                    Section {
                        ForEach(section.items) { item in
                            gridCell(for: item)
                        }
                    } header: {
                        if !section.title.isEmpty { DayHeader(section: section) }
                    }
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 24)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 - 36 }
        }
    }

    @ViewBuilder
    private func gridCell(for item: MediaItem) -> some View {
        Tile(item: item, selected: store.selection.contains(item.path))
            .id(item.path)
            // Double-click opens only when no selection modifier (⌘/⇧) is held.
            .onTapGesture(count: 2) {
                if NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty { open(item) }
            }
            .simultaneousGesture(TapGesture().onEnded { select(item) })
            .accessibilityAction { select(item) }
            .accessibilityAction(named: "Open") { open(item) }
            .accessibilityAction(named: "Quick Look") {
                if !isUnavailable(item) { QuickLookCoordinator.shared.toggle(paths: [item.path]) }
            }
            .contextMenu { menu(for: item) }
    }

    /// Columns the adaptive grid lays out at this width.
    private var columns: Int { max(1, Int((width + Self.spacing) / (thumbSize + Self.spacing))) }

    private var current: Int? {
        if let cursor, store.selection.contains(cursor) { return store.indexByPath[cursor] }
        guard let p = store.anchor.flatMap({ store.selection.contains($0) ? $0 : nil }) ?? store.selection.first else { return nil }
        return store.indexByPath[p]
    }

    private func horizontal(_ d: Int, _ proxy: ScrollViewProxy, extending: Bool) -> KeyPress.Result {
        guard !store.items.isEmpty else { return .ignored }
        let next = ReviewPosition.step(current: current, delta: d, count: store.items.count)
        return go(next, proxy, extending: extending)
    }

    /// Up/down by one row, keeping the column, across section boundaries.
    private func vertical(_ d: Int, _ proxy: ScrollViewProxy, extending: Bool) -> KeyPress.Result {
        guard !store.items.isEmpty else { return .ignored }
        guard let cur = current else { return go(0, proxy, extending: extending) }
        let starts = store.sectionStarts, sections = store.sections
        let s = store.section(ofItem: cur)
        let offset = cur - starts[s], col = offset % columns, row = offset / columns
        let count = sections[s].items.count
        var next = cur
        if d > 0 {
            if offset + columns < count { next = cur + columns }
            else if row < (count - 1) / columns { next = starts[s] + count - 1 }   // short last row
            else if s + 1 < sections.count { next = starts[s + 1] + min(col, sections[s + 1].items.count - 1) }
        } else {
            if row > 0 { next = cur - columns }
            else if s > 0 {
                let pc = sections[s - 1].items.count
                let lastRow = (pc - 1) / columns
                next = starts[s - 1] + min(lastRow * columns + col, pc - 1)
            }
        }
        return go(next, proxy, extending: extending)
    }

    private func go(_ i: Int, _ proxy: ScrollViewProxy, extending: Bool) -> KeyPress.Result {
        let p = store.items[i].path
        cursor = p
        if extending, let a = store.anchor, let ai = store.indexByPath[a] {
            store.selection = Set(store.items[min(ai, i)...max(ai, i)].map(\.path))
        } else {
            store.selection = [p]; store.anchor = p
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(p) }
        return .handled
    }

    private func select(_ item: MediaItem) {
        focused = true
        cursor = item.path
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            if store.selection.contains(item.path) { store.selection.remove(item.path) } else { store.selection.insert(item.path) }
            store.anchor = item.path
        } else if mods.contains(.shift), let anchor = store.anchor ?? store.selection.first,
                  let a = store.indexByPath[anchor], let b = store.indexByPath[item.path] {
            store.selection = Set(store.items[min(a, b)...max(a, b)].map(\.path))
        } else {
            store.selection = [item.path]
            store.anchor = item.path
            NotificationCenter.default.post(name: .showDetails, object: nil)
        }
    }

    private func isOffline(_ path: String) -> Bool {
        DriveRecovery.volume(path).map(store.offlineDrives.contains) ?? false
    }

    private func isUnavailable(_ item: MediaItem) -> Bool {
        item.missing || isOffline(item.path)
    }

    private func isUnavailable(path: String) -> Bool {
        if isOffline(path) { return true }
        if let idx = store.indexByPath[path] { return store.items[idx].missing }
        return false
    }

    private func open(_ item: MediaItem) {
        guard !isUnavailable(item) else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: item.path))
    }

    @ViewBuilder
    private func menu(for item: MediaItem) -> some View {
        let targets = store.selection.contains(item.path) ? store.selection : [item.path]
        let unavailable = isUnavailable(item)
        let availableTargets = targets.filter { !isUnavailable(path: $0) }
        ForEach([Verdict.keep, .review, .junk, .document], id: \.self) { v in
            Button { store.setVerdict(v, for: targets, undo: undoManager) } label: { Label("Mark as \(v.displayName)", systemImage: v.symbol) }
        }
        Button("Clear my choice") { store.setVerdict(nil, for: targets, undo: undoManager) }
        Divider()
        Menu("Tag") {
            ForEach(store.config.protection.tags, id: \.self) { t in
                Button("#\(t)") { store.setTag(t, on: true, for: targets) }
            }
        }
        Divider()
        Button("Quick Look") { QuickLookCoordinator.shared.toggle(paths: availableTargets.sorted()) }
            .disabled(unavailable || availableTargets.isEmpty)
        Button("Open") { open(item) }.disabled(unavailable)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(availableTargets.map { URL(fileURLWithPath: $0) }) }
            .disabled(unavailable || availableTargets.isEmpty)
        Button("Share…") { sharePaths = availableTargets.sorted() }
            .disabled(unavailable || availableTargets.isEmpty || availableTargets.count > 50)
        Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.path, forType: .string) }
        Divider()
        Button("Move to Cleanup Folder…") { store.moveRequest = MoveRequest(source: .paths(Array(targets))) }
    }
}

struct DayHeader: View {
    let section: DaySection
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(section.title).font(Theme.caption(17))
            if let s = section.subtitle {
                if s.first?.isNumber == true {
                    Text(s).font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Label(s, systemImage: "mappin").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                }
            }
            Spacer()
            Text(section.items.count.formatted()).font(Theme.data).foregroundStyle(.secondary)
                .accessibilityLabel(section.items.count.fileCountText)
        }
        .padding(.top, 18).padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(Theme.lightbox.opacity(0.96))
    }
}

struct Tile: View {
    @Environment(LibraryStore.self) private var store
    private var offline: Bool { DriveRecovery.volume(item.path).map(store.offlineDrives.contains) ?? false }
    let item: MediaItem
    let selected: Bool
    @State private var image: NSImage?
    @State private var noPreview = false
    @State private var hover = false

    private var dimmed: Bool { item.verdict == .junk || item.verdict == .duplicate || item.moved }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .background { face }
            .clipped()
            .overlay(alignment: .bottom) { if hover { caption } }
            .overlay(alignment: .topTrailing) { marks }
            .overlay(alignment: .bottomLeading) { kindBadge }
            .overlay(alignment: .topLeading) { cornerMark }
            .overlay { Rectangle().strokeBorder(Theme.indigo, lineWidth: selected ? 3 : 0) }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .task(id: item.path + item.sha + String(offline)) {
                image = nil; noPreview = false
                if offline {
                    image = await ThumbnailStore.shared.savedPreview(path: item.path, sha: item.sha)
                    return
                }
                // Units and missing files draw their own face; the task is cancelled (and the decode with it)
                // as soon as the tile scrolls away.
                guard item.unit == nil, !item.missing else { return }
                image = await ThumbnailStore.shared.thumbnail(path: item.path, sha: item.sha, kind: item.kind)
                if !Task.isCancelled { noPreview = image == nil }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([item.title ?? item.filename, item.unit?.unitSingular ?? item.kind.spokenName,
                                 item.date?.formatted(date: .long, time: .omitted)].compactMap { $0 }.joined(separator: ", "))
            .accessibilityValue([item.verdict?.displayName ?? "No suggestion", offline ? "Offline" : nil, item.missing ? "missing" : nil,
                                 item.sensitive ? "private" : nil, item.isProtected ? "protected" : nil,
                                 item.moved ? "moved out" : nil, item.bestOfGroup == true ? "best shot" : nil, item.docClass?.docClassTitle].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .draggable(URL(fileURLWithPath: item.path))
    }

    @ViewBuilder private var face: some View {
        if offline && image == nil {
            placeholder("externaldrive.badge.questionmark", "Offline", Theme.marigold)
        } else if item.missing && !offline {
            placeholder("questionmark.folder", "Missing", Theme.brick)
        } else if let u = item.unit {
            ZStack {
                Color.primary.opacity(0.045)
                VStack(spacing: 6) {
                    ZStack(alignment: .bottomTrailing) {
                        Image(systemName: "folder.fill").font(.system(size: Theme.sz(46), weight: .regular))
                            .foregroundStyle(Theme.indigo.opacity(0.85))
                        Image(systemName: u.unitSymbol).font(.system(size: Theme.sz(13), weight: .bold)).foregroundStyle(.white)
                            .frame(width: Theme.sz(26), height: Theme.sz(26)).solidBackground(Theme.marigold, in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1))
                            .offset(x: 6, y: 4)
                    }
                    Text(item.unitFiles.map(\.fileCountText) ?? u.unitSingular)
                        .font(.system(size: Theme.sz(10.5), weight: .semibold)).foregroundStyle(.secondary).monospacedDigit()
                }
                .padding(.bottom, 18)
                .opacity(dimmed ? 0.55 : 1)
            }
            .overlay(alignment: .bottom) { name }
        } else if let image, !item.kind.isVisualMedia {
            ZStack {
                Color.primary.opacity(0.045)
                Image(nsImage: image).resizable().scaledToFit()
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 30)
                    .opacity(dimmed ? 0.5 : 1)
            }
            .overlay(alignment: .bottom) { name }
        } else if let image {
            Image(nsImage: image).resizable().scaledToFill()
                .saturation(dimmed ? 0.25 : 1)
                .opacity(dimmed ? 0.55 : 1)
        } else if noPreview {
            placeholder(item.kind.symbol, "No preview", .secondary)
        } else {
            Rectangle().fill(Color.primary.opacity(0.05))
        }
    }

    private var name: some View {
        Text(item.title ?? item.filename).font(.system(size: Theme.sz(10.5), weight: .medium)).lineLimit(1)
            .truncationMode(.middle).padding(.horizontal, 8).padding(.bottom, 8)
            // The hover caption repeats the name with date and size; showing both would overlap.
            .opacity(hover ? 0 : 1)
    }

    private func placeholder(_ symbol: String, _ label: String, _ tint: Color) -> some View {
        ZStack {
            Color.primary.opacity(0.04)
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: Theme.sz(28), weight: .light)).foregroundStyle(tint.opacity(0.8))
                Text(label).font(.system(size: Theme.sz(10.5), weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.bottom, 14)
        }
        .overlay(alignment: .bottom) { name.foregroundStyle(.secondary) }
    }

    @ViewBuilder private var kindBadge: some View {
        HStack(spacing: 3) {
            if (!item.kind.isVisualMedia || noPreview) && item.unit == nil {
                badge(URL(fileURLWithPath: item.path).pathExtension.uppercased(), item.kind.tint)
            }
            if let d = item.docClass { badge(d.docClassTitle.uppercased(), Theme.slate) }
        }
        .padding(.leading, 6).padding(.bottom, item.kind.isVisualMedia && item.unit == nil && !noPreview ? 6 : 26)
        .opacity(hover ? 0 : 1)
        if item.kind == .video && item.docClass == nil && !noPreview {
            Image(systemName: "play.fill").font(.system(size: Theme.sz(10), weight: .bold)).foregroundStyle(.white)
                .shadow(radius: 2).padding(7)
                .opacity(hover ? 0 : 1)
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: Theme.sz(8.5), weight: .heavy)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .solidBackground(color, in: RoundedRectangle(cornerRadius: 3))
    }

    /// Keep the symbol legible over both bright and dark photos.
    @ViewBuilder private var cornerMark: some View {
        if let v = item.verdict {
            Image(systemName: v.symbol)
                .font(.system(size: Theme.sz(12), weight: .bold))
                .foregroundStyle(.white)
                .frame(width: Theme.sz(22), height: Theme.sz(22))
                .background(Color.black.opacity(0.85), in: Circle())
                .overlay(Circle().strokeBorder(v.color, lineWidth: 2))
                .padding(5)
                .help(v.displayName)
        }
    }

    @ViewBuilder private var marks: some View {
        HStack(spacing: 3) {
            if item.moved { mark("arrow.up.forward.square.fill", Theme.slate).help("Moved to Cleanup folder") }
            if item.sensitive { mark("lock.shield.fill", Theme.brick).help("Private: never sent to AI") }
            else if item.isProtected { mark("lock.fill", Theme.indigo).help("Protected") }
            if item.expires.map({ $0 < Date() }) == true { mark("calendar.badge.exclamationmark", Theme.marigold).help("Expired") }
            if item.issues.contains(.blurry) { mark("camera.aperture", Theme.brick).help("Blurry") }
            if item.whatsapp >= 0.5 { mark("message.fill", Theme.whatsapp) }
            if item.bestOfGroup == true { mark("star.fill", Theme.marigold).help("Best of its similar shots") }
            else if item.nearGroup != nil { mark("square.stack.fill", Theme.mauve).help("One of several similar shots") }
        }
        .padding(5)
    }

    private func mark(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: Theme.sz(8.5), weight: .bold)).foregroundStyle(.white)
            .frame(width: Theme.sz(18), height: Theme.sz(18)).solidBackground(color, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1))
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(item.title ?? item.filename).font(Theme.caption(12)).lineLimit(2)
            HStack(spacing: 6) {
                if let d = item.date { Text(d.formatted(date: .abbreviated, time: .omitted)).lineLimit(1) }
                if item.sizeBytes > 0 { Text(item.sizeBytes.bytesText) }
            }
            .font(.system(size: Theme.sz(10.5))).opacity(0.8)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7).padding(.top, 18).padding(.bottom, 6)
        // Starts part-dark so white text stays readable over white document previews.
        .background(LinearGradient(stops: [.init(color: .black.opacity(0.0), location: 0),
                                           .init(color: .black.opacity(0.6), location: 0.3),
                                           .init(color: .black.opacity(0.85), location: 1)],
                                   startPoint: .top, endPoint: .bottom))
    }
}
