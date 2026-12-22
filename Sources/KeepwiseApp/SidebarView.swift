import SwiftUI
import KeepwiseCore

struct SidebarView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @AppStorage("sidebarLibraryExpanded") private var libraryExpanded = true
    @AppStorage("showMoreFilters") private var more = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List(selection: Binding<LibraryFilter?>(get: { store.filter }, set: { if let f = $0 { store.filter = f } })) {
            Section {
                row(.overview, "square.grid.3x3.topleft.filled", tint: Theme.indigo)
                row(.all, "photo.on.rectangle.angled", tint: Theme.indigo)
                row(.needsEyes, "eye.circle.fill", tint: Theme.marigold)
                if (store.counts[.postponed] ?? 0) > 0 || store.filter == .postponed {
                    row(.postponed, "clock", tint: Theme.marigold)
                }
                if (store.counts[.verdict(.duplicate)] ?? 0) > 0 || store.filter == .verdict(.duplicate) {
                    row(.verdict(.duplicate), "square.on.square", tint: Theme.mauve)
                }
                if (store.counts[.nearDuplicates] ?? 0) > 0 || store.filter == .nearDuplicates {
                    row(.nearDuplicates, "square.stack.fill", tint: Theme.mauve)
                }
                if (store.counts[.verdict(.junk)] ?? 0) > 0 || store.filter == .verdict(.junk) {
                    row(.verdict(.junk), "archivebox", tint: Theme.brick)
                }
                if (store.counts[.newFiles] ?? 0) > 0 || store.filter == .newFiles {
                    row(.newFiles, "sparkles.rectangle.stack", tint: Theme.indigo)
                }
            }
            FolderTreeSection()
            if !store.savedSearches.isEmpty {
                Section(header: SidebarHeader("Saved searches")) {
                    ForEach(store.savedSearches) { saved in
                        Button { store.openSearch(saved) } label: {
                            Label { Text(saved.name).font(.system(size: Theme.sz(13))) } icon: { Image(systemName: "bookmark") }
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .contextMenu { Button("Remove Saved Search") { store.removeSearch(saved.id) } }
                        .accessibilityAction(named: "Remove Saved Search") { store.removeSearch(saved.id) }
                    }
                }
            }
            if !store.isNew { Section(isExpanded: $libraryExpanded) {
                row(.peopleMap, "person.2", tint: Theme.indigo)
                if (store.counts[.paperwork] ?? 0) > 0 || store.filter == .paperwork {
                    smart(.paperwork, always: true)
                }
                if (store.counts[.verdict(.keep)] ?? 0) > 0 || store.filter == .verdict(.keep) {
                    row(.verdict(.keep), "checkmark.circle", tint: Theme.leaf)
                }
                Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { more.toggle() } } label: {
                    Label { Text(more ? "Fewer Filters" : "More Filters").font(.system(size: Theme.sz(13))) }
                        icon: { Image(systemName: more ? "chevron.up" : "chevron.down").font(.system(size: Theme.sz(11))) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            } header: {
                SidebarHeader("Library")
            } }
            if more && !store.isNew { filters }
            if !store.isNew { Section(header: SidebarHeader("Activity")) {
                Button {
                    store.activityTab = "recent"
                    openWindow(id: "activity")
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.indigo).frame(width: Theme.sz(18))
                        Text("Recently Changed").font(.system(size: Theme.sz(13))).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                    }
                    .font(.system(size: Theme.sz(13)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Review and undo your recent choices in Activity & Recovery")

                Button {
                    store.activityTab = "recovery"
                    openWindow(id: "activity")
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(Theme.leaf).frame(width: Theme.sz(18))
                        Text("Recovery").font(.system(size: Theme.sz(13))).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                    }
                    .font(.system(size: Theme.sz(13)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Review files moved to Cleanup, put them back, or move them to Trash")

                if store.config.cloudAISetUp {
                    Button { openWindow(id: "usage") } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chart.bar.xaxis").foregroundStyle(Theme.indigo).frame(width: Theme.sz(18))
                            Text("AI Usage").font(.system(size: Theme.sz(13))).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                        }
                        .font(.system(size: Theme.sz(13)))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("What cloud AI checked and what it cost")
                }
            } }
        }
        .listStyle(.sidebar)
        // macOS sets the sidebar's row text itself; at the bigger text sizes ask it for its large rows.
        .environment(\.sidebarRowSize, Theme.textSizeIndex >= 1 ? .large : .medium)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) { UpdateCard(); if store.freedBytes > 0 { freedFooter } }
        }
    }

    @ViewBuilder private var filters: some View {
            Section(header: SidebarHeader("Suggestions")) {
                smart(.safeToClear)
                smart(.bigStale)
                smart(.expiring)
                if (store.counts[.paperwork] ?? 0) == 0 && store.filter != .paperwork {
                    smart(.paperwork, always: true)
                }
                if (store.counts[.unanalysed] ?? 0) > 0 || store.filter == .unanalysed { row(.unanalysed, "hourglass", tint: .secondary) }
                if (store.counts[.verdict(.document)] ?? 0) > 0 || store.filter == .verdict(.document) {
                    row(.verdict(.document), Verdict.document.sidebarSymbol, tint: Verdict.document.color)
                }
            }
            let issueRows = IssueKind.sidebarOrder.filter { (store.issueCounts[$0] ?? 0) > 0 }
            if !issueRows.isEmpty {
                Section(header: SidebarHeader("Possible problems")) {
                    ForEach(issueRows, id: \.self) { k in
                        label(k.title, icon: k.symbol, count: store.issueCounts[k], tint: k.tint, bytes: store.facets.openIssues[k]?.1)
                            .tag(LibraryFilter.issue(k))
                    }
                }
            }
            if [LibraryFilter.units, .sensitive, .missing].contains(where: { (store.counts[$0] ?? 0) > 0 }) {
                Section(header: SidebarHeader("Kinds of files")) {
                        smart(.units)
                    smart(.sensitive)
                    smart(.missing)
                }
            }
            Section(header: SidebarHeader("Protection")) {
                row(.protected, "lock.fill", tint: Theme.indigo)
                    .help("Photos with a protected person or tag. Keepwise asks before marking them for cleanup or moving them.")
                if (store.counts[.toConfirm] ?? 0) > 0 {
                    row(.toConfirm, "person.crop.circle.badge.questionmark", tint: Theme.marigold)
                        .help("Photos where Keepwise thinks it recognises someone. Confirm or reject in the inspector.")
                }
            }
            if store.kindCounts.count > 1 {
                Section(header: SidebarHeader("File types")) {
                    ForEach(store.kindCounts, id: \.0) { k, n in
                        label(k.title, icon: k.symbol, count: n, tint: k.tint).tag(LibraryFilter.kind(k))
                    }
                }
            }
            let details = [LibraryFilter.whatsapp, .screenshots, .people, .located].filter { (store.counts[$0] ?? 0) > 0 || store.filter == $0 }
            if !details.isEmpty {
                Section(header: SidebarHeader("Sources and details")) {
                    ForEach(details, id: \.self) { f in
                        switch f {
                        case .whatsapp: row(f, "message.fill", tint: Theme.whatsapp)
                        case .screenshots: row(f, "iphone", tint: .secondary)
                        case .people: row(f, "person.2.fill", tint: .secondary)
                        default: row(f, "mappin.and.ellipse", tint: .secondary)
                        }
                    }
                }
            }
            if !store.categories.isEmpty {
                Section(header: SidebarHeader("What's in them")) {
                    ForEach(store.categories, id: \.0) { c in
                        label(c.0.prettyCategory, icon: icon(for: c.0), count: c.1).tag(LibraryFilter.category(c.0))
                    }
                }
            }
            if !sidebarPeople.isEmpty {
            Section(header: SidebarHeader("People")) {
                ForEach(sidebarPeople, id: \.id) { p in
                    let prot = store.isProtected(person: p.name!)
                    HStack(spacing: 8) {
                        Circle().fill(p.tier.tint).frame(width: 7, height: 7).frame(width: 18)
                        Text(p.name!).lineLimit(1)
                        if prot { Image(systemName: "lock.fill").font(.system(size: Theme.sz(9))).foregroundStyle(Theme.indigo) }
                        Spacer(minLength: 4)
                        Text(p.photoCount.formatted()).font(.system(size: Theme.sz(11)).monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .help("\(p.tier.title) · \(p.photoCount) photos")
                    .tag(LibraryFilter.person(p.name!.lowercased()))
                    .contextMenu {
                        Button("Edit Name…") { store.editingPersonId = p.id }
                        Divider()
                        Button(prot ? "Stop Protecting \(p.name!)" : "Always Protect \(p.name!)") { store.setProtected(!prot, person: p.name!) }
                        Button(p.core ? "Remove from Core Family" : "Add to Core Family") { store.updatePerson(p.id) { $0.core.toggle() } }
                    }
                }
            }
            }
            if !store.tags.isEmpty {
                Section(header: SidebarHeader("Your Tags")) {
                    ForEach(store.tags, id: \.0) { t in
                        let prot = store.config.protection.tags.contains { $0.lowercased() == t.0 }
                        label("#\(t.0)", icon: prot ? "tag.fill" : "tag", count: t.1, tint: prot ? Theme.indigo : .secondary)
                            .tag(LibraryFilter.tag(t.0))
                            .help(prot ? "Protected tag" : "Tag")
                    }
                }
            }
            if !store.places.isEmpty {
                Section(header: SidebarHeader("Places")) {
                    ForEach(store.places, id: \.0) { p in
                        label(p.0.shortPlace, icon: "mappin", count: p.1).tag(LibraryFilter.place(p.0)).help(p.0)
                    }
                }
            }
    }

    /// "Moved to Cleanup so far": clickable shortcut to Activity & Recovery.
    private var freedFooter: some View {
        Button {
            store.activityTab = "recovery"
            openWindow(id: "activity")
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "archivebox.fill").foregroundStyle(Theme.leaf).font(.system(size: Theme.sz(13)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.freedBytes.bytesText)
                        .font(Theme.caption(16, weight: .semibold)).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    Text("moved to Cleanup · Open Recovery")
                        .font(.system(size: Theme.sz(10.5))).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Activity and Recovery")
        .help("Total size of files moved to a Cleanup folder. Click to put them back or move them to Trash in Activity & Recovery.")
    }

    private func row(_ f: LibraryFilter, _ icon: String, tint: Color, size: Bool = false) -> some View {
        label(f.title, icon: icon, count: f == .overview ? nil : store.counts[f], tint: tint, bytes: size ? store.sizes[f] : nil).tag(f)
    }

    @ViewBuilder private func smart(_ f: LibraryFilter, always: Bool = false) -> some View {
        if always || (store.counts[f] ?? 0) > 0 || store.filter == f {
            label(f.title, icon: f.symbol, count: store.counts[f] ?? 0, tint: f.tint, bytes: store.sizes[f]).tag(f)
                .help(f.subtitle ?? f.title)
        }
    }

    private func label(_ title: String, icon: String, count: Int?, tint: Color = .secondary, bytes: Int64? = nil) -> some View {
        HStack(spacing: 8) {
            RowIcon(name: icon, tint: tint)
            // The font sits on the text itself: macOS gives a sidebar row's plain text its own size.
            Text(title).font(.system(size: Theme.sz(13))).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let bytes, bytes > 0, (count ?? 0) > 0 {
                Text(bytes.bytesText).font(.system(size: Theme.sz(10.5)).monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
            }
            if let count { Text(count.formatted()).font(.system(size: Theme.sz(11)).monospacedDigit()).foregroundStyle(.secondary) }
        }
        .font(.system(size: Theme.sz(13)))
        .accessibilityElement(children: .combine)
    }

    private func icon(for category: String) -> String {
        switch category {
        case "people_family": "person.3.fill"
        case "event_ceremony": "party.popper.fill"
        case "travel_place": "airplane"
        case "nature_animals": "leaf.fill"
        case "food": "fork.knife"
        case "home_daily": "house.fill"
        case "document_paper": "doc.text"
        case "screenshot_screen": "iphone"
        case "meme_greeting": "face.smiling"
        case "product_shopping": "bag.fill"
        case "vehicle": "car.fill"
        case "art_wallpaper": "paintpalette.fill"
        case "accidental_blank": "camera.metering.unknown"
        default: "square.grid.2x2"
        }
    }
}

extension SidebarView {
    /// Named people with photos, core family first, then by closeness.
    var sidebarPeople: [Person] {
        store.persons.filter { $0.isNamed && !$0.hidden && $0.photoCount > 0 }
            .sorted { ($0.tier.rank, -$0.score) < ($1.tier.rank, -$1.score) }.prefix(30).map { $0 }
    }
}

extension MediaKind {
    /// One file of this kind, as VoiceOver says it.
    var spokenName: String {
        switch self {
        case .photo: "photo"
        case .video: "video"
        case .document: "document"
        case .spreadsheet: "spreadsheet"
        case .presentation: "presentation"
        case .text: "text file"
        case .audio: "audio"
        case .archive: "archive"
        case .installer: "installer"
        case .other: "file"
        }
    }
    var symbol: String {
        switch self {
        case .photo: "photo"
        case .video: "video.fill"
        case .document: "doc.richtext.fill"
        case .spreadsheet: "tablecells.fill"
        case .presentation: "rectangle.on.rectangle.angled.fill"
        case .text: "doc.plaintext.fill"
        case .audio: "waveform"
        case .archive: "archivebox.fill"
        case .installer: "shippingbox.fill"
        case .other: "doc.fill"
        }
    }
    var tint: Color {
        switch self {
        case .document: Theme.brick
        case .spreadsheet: Theme.leaf
        case .presentation: Theme.marigold
        case .text: Theme.slate
        case .audio: Theme.mauve
        case .archive, .installer: Theme.indigo
        default: .secondary
        }
    }
}

extension Tier {
    var tint: Color {
        switch self {
        case .core: Theme.indigo
        case .close: Theme.leaf
        case .familiar: Theme.marigold
        case .acquaintance: Theme.slate
        case .stranger: Color.secondary
        }
    }
    var symbol: String {
        switch self {
        case .core: "house.fill"
        case .close: "heart.fill"
        case .familiar: "person.2.fill"
        case .acquaintance: "person.fill"
        case .stranger: "person.fill.questionmark"
        }
    }
}

extension IssueKind {
    static let sidebarOrder: [IssueKind] = [.blurry, .dark, .washedOut, .tiny, .accidental, .meme, .forwarded, .screenRecording, .similar, .strangers, .largeVideo,
                                             .empty, .temporary, .installer, .olderVersion, .outdated, .promo, .largeFile]
    var symbol: String {
        switch self {
        case .blurry: "camera.aperture"
        case .dark: "moon.fill"
        case .washedOut: "sun.max.fill"
        case .tiny: "arrow.down.right.and.arrow.up.left"
        case .whatsapp: "message.fill"
        case .forwarded: "arrowshape.turn.up.right.fill"
        case .screenshot: "iphone"
        case .screenRecording: "record.circle"
        case .meme: "face.smiling"
        case .accidental: "hand.raised.fill"
        case .duplicate: "square.on.square"
        case .similar: "square.stack.3d.down.right.fill"
        case .largeVideo: "externaldrive.fill"
        case .strangers: "person.fill.questionmark"
        case .empty: "doc"
        case .temporary: "clock.arrow.circlepath"
        case .installer: "shippingbox.fill"
        case .olderVersion: "doc.on.doc"
        case .largeFile: "externaldrive.fill"
        case .outdated: "calendar.badge.exclamationmark"
        case .promo: "megaphone.fill"
        }
    }
    var tint: Color {
        switch self {
        case .blurry, .dark, .washedOut, .tiny, .accidental: Theme.brick
        case .whatsapp: Theme.whatsapp
        case .similar, .duplicate: Theme.mauve
        case .largeVideo: Theme.slate
        default: Theme.marigold
        }
    }
}

extension Verdict {
    var sidebarSymbol: String {
        switch self {
        case .keep: "checkmark.circle.fill"
        case .review: "eye.circle.fill"
        case .junk: "archivebox.circle.fill"
        case .document: "doc.circle.fill"
        case .duplicate: "square.on.square.intersection.dashed"
        }
    }
}

extension LibraryFilter {
    /// Sidebar / card symbol for smart views and a few common lists.
    var symbol: String {
        switch self {
        case .safeToClear: "sparkles"
        case .needsEyes: "eye.circle.fill"
        case .bigStale: "externaldrive.fill.badge.timemachine"
        case .expiring: "calendar.badge.clock"
        case .paperwork: "doc.text.fill"
        case .units: "folder.fill"
        case .sensitive: "lock.shield.fill"
        case .missing: "questionmark.folder.fill"
        case .docClass: "doc.text.fill"
        case .unitKind(let u): u.unitSymbol
        case .verdict(let v): v.sidebarSymbol
        case .issue(let i): i.symbol
        case .toConfirm: "person.crop.circle.badge.questionmark"
        case .unanalysed: "hourglass"
        default: "square.grid.2x2"
        }
    }
    var tint: Color {
        switch self {
        case .safeToClear: Theme.leaf
        case .needsEyes: Theme.marigold
        case .bigStale: Theme.slate
        case .expiring: Theme.marigold
        case .paperwork, .docClass: Theme.slate
        case .units, .unitKind: Theme.indigo
        case .sensitive: Theme.brick
        case .missing: .secondary
        case .verdict(let v): v.color
        case .issue(let i): i.tint
        case .toConfirm: Theme.marigold
        default: .secondary
        }
    }
}

/// A sidebar section title that grows with the chosen text size.
struct SidebarHeader: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View { Text(title).font(.system(size: Theme.sz(11), weight: .semibold)) }
}

/// A sidebar icon: white on the blue of the chosen row, where a dark tint would disappear.
private struct RowIcon: View {
    @Environment(\.backgroundProminence) private var prominence
    let name: String
    let tint: Color
    var body: some View {
        Image(systemName: name).foregroundStyle(prominence == .increased ? Color.white : tint)
            .frame(width: Theme.sz(18)).accessibilityHidden(true)
    }
}
