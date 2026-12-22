import SwiftUI
import Charts
import MapKit
import KeepwiseCore

/// Landing page: the whole library in one screen.
struct OverviewView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let preparing: Bool
    let startReview: () -> Void
    @State private var statistics = false
    @AppStorage("simpleControls") private var simple = false
    @AppStorage("dailyGoal") private var goal = 0
    @State private var data = OverviewData()
    @State private var cards: [CleanupCard] = []
    @State private var noticed: [Learning.Suggestion] = []
    /// Nil until counted (when Library details is opened).
    @State private var cameraCounts: (list: [(String, Int)], sampled: Bool)?
    @State private var width: CGFloat = 900
    private var wide: Bool { width > 820 && Theme.scale <= 1.5 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                statement
                if !cards.isEmpty { CleanupDeck(cards: cards, wide: wide) }
                if !simple && data.best.count >= 5 { bestMoments }
                if !simple && !noticed.isEmpty { NoticedCard(suggestions: noticed) }
                if store.facetsVersion > 0 { DisclosureGroup(isExpanded: $statistics) {
                    VStack(alignment: .leading, spacing: 18) {
                        SortingBar(height: 10)
                        if goal == 0 { GoalRow() }
                        if simple && data.best.count >= 5 { bestMoments }
                        let row = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18)) : AnyLayout(VStackLayout(spacing: 18))
                        row {
                            panel("Over the years") { yearsChart }
                            if !data.categories.isEmpty { panel("What's in them") { categories } }
                        }
                        row {
                            if !store.config.localOnly { panel("Where they were taken") { places } }
                            VStack(spacing: 18) {
                                panel("Cameras") { cameras }
                                panel("WhatsApp") { whatsapp }
                            }
                            .frame(maxWidth: wide ? max(300, Theme.sz(260)) : .infinity)
                        }
                    }.padding(.top, 12)
                } label: {
                    Text("Library details").font(Theme.caption(16, weight: .semibold))
                }
                .task(id: OverviewKey(ready: statistics, facetsVersion: store.facetsVersion, scopeFolder: store.scopeFolder)) { await loadCameras() } }
            }
            .padding(28)
            .frame(maxWidth: 1180, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
        .background(Theme.lightbox)
        .opensFromTitle()
        // Loaded on the reader's own connection; the page never waits on the database.
        // Keyed on the counts (not every refresh), so a running scan doesn't reload the page every few seconds for nothing.
        // Coming back to Home shows what it had at once; only a change in the library works it out again.
        .onAppear {
            guard let last = store.homePage, last.key.scopeFolder == store.scopeFolder else { return }
            data = last.data; cards = last.cards; noticed = last.noticed
        }
        .task(id: OverviewKey(ready: store.facetsVersion > 0, facetsVersion: store.facetsVersion, scopeFolder: store.scopeFolder)) {
            guard store.facetsVersion > 0 else { return }   // counts first; this follows
            let key = OverviewKey(ready: true, facetsVersion: store.facetsVersion, scopeFolder: store.scopeFolder)
            guard store.homePage?.key != key else { return }
            let reader = store.counter, facets = store.facets, units = store.units
            async let d = reader.overview()
            async let c = reader.cleanupCards(facets, units: units)
            let (dd, cc) = await (d, c)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { data = dd; cards = cc }
            let n = await reader.suggestions()
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { noticed = n }
            store.homePage = HomePage(key: key, data: dd, cards: cc, noticed: n)
        }
    }

    /// Camera models take a few seconds on a big library, so only once Library details is open.
    private func loadCameras() async {
        guard statistics, store.facetsVersion > 0 else { return }
        let found = await store.counter.cameras()
        if !Task.isCancelled { cameraCounts = found }
    }

    private var statement: some View {
        let copies = store.counts[.verdict(.duplicate), default: 0]
        let remaining = store.facets.toReview
        let clear = (files: store.counts[.safeToClear, default: 0], bytes: store.facets.bytes[.safeToClear, default: 0])
        let similar = store.counts[.nearDuplicates, default: 0]
        let found = (copies > 0 ? [copies == 1 ? "1 exact copy" : "\(copies.formatted()) exact copies"] : [])
            + (similar > 0 ? ["\(similar.formatted()) similar \(similar == 1 ? "shot" : "shots")"] : [])
        let later = store.counts[.postponed, default: 0]
        let ready = store.facetsVersion > 0
        let title = !ready ? (store.preparingLibrary ? "Getting your library ready" : "Opening your library")
            : remaining == 0 ? "You're all caught up"
            : clear.bytes >= 10_000_000 ? "\(clear.bytes.bytesText) you could free up"
            : "\(remaining.fileCountText) to review"
        let detail = !ready ? (store.preparingLibrary ? "This happens once after an update and can take a minute on a slow disk." : "")
            : remaining == 0 ? (later > 0 ? "\(later.fileCountText) \(later == 1 ? "is" : "are") waiting under Decide Later." : store.scopeFolder != nil ? "Nothing in this folder is waiting for a decision. Next Folder takes you to one that is." : "Nothing in this library is waiting for a decision. Add another folder to go on.")
            : clear.files > 0 ? "\(clear.files.fileCountText) of \(store.totalCount.formatted()) \(clear.files == 1 ? "looks" : "look") ready for cleanup. You decide on each one, and nothing moves until you say so."
            : (found.isEmpty ? "" : "Keepwise found \(found.formatted(.list(type: .and))). ") + "Reviewing only labels files. Nothing moves until you say so."
        return VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(title).font(Theme.caption(32, weight: .bold)).contentTransition(.opacity)
                    Spacer(minLength: 8)
                    if store.config.localOnly {
                        Label("Local Only", systemImage: "lock.shield").font(Theme.label).foregroundStyle(Theme.leaf)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(Theme.caption(32, weight: .bold))
                    if store.config.localOnly {
                        Label("Local Only", systemImage: "lock.shield").font(Theme.label).foregroundStyle(Theme.leaf)
                    }
                }
            }
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: Theme.sz(15))).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if ready {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { actions(remaining, copies) }
                    VStack(alignment: .leading, spacing: 12) { actions(remaining, copies) }
                }
                if goal > 0 { GoalRow() }
            } else {
                ProgressView().progressViewStyle(.linear).tint(Theme.indigo).frame(maxWidth: 320)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func actions(_ remaining: Int, _ copies: Int) -> some View {
        if remaining > 0 {
            Button(action: startReview) {
                Label(store.reviewPath == nil ? (remaining > 10 ? "Review Next 10" : "Start Review") : "Continue Review",
                      systemImage: "rectangle.stack")
            }
            .scaledButton(14, weight: .semibold, prominent: true).controlSize(.large)
            .disabled(preparing || store.loading || store.reviewOpen)
        } else {
            Button("Browse Files") { store.filter = .all }.scaledButton(14, weight: .semibold, prominent: true).controlSize(.large)
        }
        if copies > 0 {
            Button(copies == 1 ? "See 1 exact copy" : "See \(copies.formatted()) exact copies") {
                store.filter = .verdict(.duplicate)
            }.buttonStyle(.link)
        }
    }

    // MARK: best moments mosaic

    private var bestTitle: String { data.bestAreKept ? "Best moments" : "From your library" }
    private var bestSubtitle: String { data.bestAreKept ? "highlights of what you're keeping" : "a few of your best photos so far" }
    private var bestLink: some View {
        Button(data.bestAreKept ? "Show all kept" : "See all files") { store.filter = data.bestAreKept ? .verdict(.keep) : .all }.buttonStyle(.link)
    }

    private var bestMoments: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(bestTitle).font(Theme.caption(19))
                    Text(bestSubtitle).font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    bestLink
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(bestTitle).font(Theme.caption(19))
                    FlowLayout(spacing: 10) {
                        Text(bestSubtitle).font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                        bestLink
                    }
                }
            }
            let best = data.best
            GeometryReader { g in
                let cols = g.size.width > 900 && best.count >= 7 ? 3 : 2
                HStack(spacing: 4) {
                    if let first = best.first { MosaicTile(item: first).frame(width: g.size.width * (cols == 3 ? 0.42 : 0.5)) }
                    VStack(spacing: 4) {
                        HStack(spacing: 4) { ForEach(best.dropFirst().prefix(cols)) { MosaicTile(item: $0) } }
                        HStack(spacing: 4) { ForEach(best.dropFirst(1 + cols).prefix(cols)) { MosaicTile(item: $0) } }
                    }
                }
            }
            .frame(height: 320)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    // MARK: panels

    private func panel<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(Theme.caption(16))
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
    }

    @ViewBuilder private var yearsChart: some View {
        if data.years.isEmpty {
            Text("No dated photos or files yet.").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
        } else {
            let perYear = Dictionary(data.years.map { ($0.year, $0.count) }, uniquingKeysWith: +)
            let years = perYear.keys.sorted()
            let few = years.count <= 12
            VStack(alignment: .leading, spacing: 8) {
                Chart(data.years) { row in
                    BarMark(x: .value("Year", row.year), y: .value("Files", row.count))
                        .foregroundStyle(by: .value("Suggestion", row.verdict))
                        .cornerRadius(2)
                }
                .chartForegroundStyleScale(domain: Verdict.sortOrder.map(\.suggestionName) + ["No suggestion"],
                                           range: Verdict.sortOrder.map(\.color) + [Color.secondary.opacity(0.35)])
                .chartLegend(.hidden)
                .chartXAxis(few ? .hidden : .automatic)
                .chartYAxis(few ? .hidden : .automatic)
                .chartOverlay { chart in
                    GeometryReader { g in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onTapGesture { p in
                                guard let area = chart.plotFrame.map({ g[$0] }), let y: String = chart.value(atX: p.x - area.minX) else { return }
                                filterYear(y)
                            }
                    }
                }
                .frame(height: 175)
                if few {
                    // The years are the axis and the way in: one row, under its own bar.
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(years, id: \.self) { y in
                            Button { filterYear(y) } label: {
                                VStack(spacing: 1) {
                                    Text(y).font(.system(size: Theme.sz(12), weight: .medium))
                                    Text((perYear[y] ?? 0).formatted()).font(Theme.data).foregroundStyle(.secondary)
                                }
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Show files from \(y)")
                            .accessibilityLabel("\(y), \((perYear[y] ?? 0).fileCountText)")
                        }
                    }
                } else {
                    Menu("Show a Year") { ForEach(years.reversed(), id: \.self) { y in Button(y) { filterYear(y) } } }
                        .fixedSize()
                }
            }
        }
    }

    private func filterYear(_ yearStr: String) {
        guard let y = Int(yearStr) else { return }
        let cal = Calendar.current
        guard let start = cal.date(from: DateComponents(year: y, month: 1, day: 1)),
              let end = cal.date(from: DateComponents(year: y, month: 12, day: 31)) else { return }
        var rf = SearchFilters()
        rf.from = start
        rf.through = end
        store.refinements = rf
        store.filter = .all
    }

    private var categories: some View {
        let maxN = Double(data.categories.map(\.1).max() ?? 1)
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(data.categories.prefix(8), id: \.0) { c, n in
                Button { store.filter = .category(c) } label: {
                    Group {
                        if Theme.scale >= 1.5 {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(c.prettyCategory).font(.system(size: Theme.sz(12.5)))
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 6)
                                    Text(n.formatted()).font(Theme.data).foregroundStyle(.secondary)
                                }
                                GeometryReader { g in
                                    Capsule().fill(Theme.indigo.opacity(0.75))
                                        .frame(width: max(4, g.size.width * Double(n) / maxN))
                                }
                                .frame(height: 7)
                            }
                        } else {
                            HStack(spacing: 10) {
                                Text(c.prettyCategory).font(.system(size: Theme.sz(12.5)))
                                    .frame(width: Theme.sz(140), alignment: .leading).lineLimit(2)
                                GeometryReader { g in
                                    Capsule().fill(Theme.indigo.opacity(0.75))
                                        .frame(width: max(4, g.size.width * Double(n) / maxN))
                                }
                                .frame(height: 7)
                                Text(n.formatted()).font(Theme.data).foregroundStyle(.secondary)
                                    .frame(minWidth: Theme.sz(36), alignment: .trailing)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if data.categories.isEmpty {
                Text("Check photos with AI to see what's in them.").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
            }
        }
    }

    private var places: some View {
        VStack(alignment: .leading, spacing: 10) {
            if data.pins.isEmpty {
                Text("No photos with GPS yet.").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
            } else {
                Map(initialPosition: .automatic) {
                    ForEach(data.pins) { pin in
                        Annotation(pin.name, coordinate: pin.coordinate) {
                            Button {
                                if let full = pin.fullPlace { store.filter = .place(full) }
                                else { store.filter = .located }
                            } label: {
                                Circle().fill(Theme.indigoFill)
                                    .frame(width: 16 + min(26, Double(pin.count) * 0.8), height: 16 + min(26, Double(pin.count) * 0.8))
                                    .overlay(Text("\(pin.count)").font(.system(size: Theme.sz(10), weight: .bold)).foregroundStyle(.white))
                                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(pin.name.isEmpty ? "\(pin.count.fileCountText) with location" : "\(pin.name), \(pin.count.fileCountText)")
                            .help(pin.name.isEmpty ? "\(pin.count) located photos" : "Show \(pin.count) photos from \(pin.name)")
                        }
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                ForEach(store.places.prefix(5), id: \.0) { p, n in
                    Button { store.filter = .place(p) } label: {
                        HStack {
                            Image(systemName: "mappin").foregroundStyle(Theme.indigo).frame(width: 14)
                            Text(p.shortPlace).font(.system(size: Theme.sz(12.5))).lineLimit(1)
                            Spacer()
                            Text(n.formatted()).font(Theme.data).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private var cameras: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(cameraCounts?.list ?? [], id: \.0) { model, n in
                let name = OverviewData.cameraName(model)
                Button {
                    store.search = name
                    store.filter = .all
                } label: {
                    HStack {
                        Text(name).font(.system(size: Theme.sz(12.5))).lineLimit(1)
                        Spacer()
                        Text((cameraCounts?.sampled == true ? "≈ " : "") + n.formatted()).font(Theme.data).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Search photos taken with \(name)")
            }
            if cameraCounts == nil {
                ProgressView().controlSize(.small).accessibilityLabel("Counting cameras")
            } else if cameraCounts?.list.isEmpty == true {
                Text("No camera details yet.").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
            }
        }
    }

    private var whatsapp: some View {
        let n = store.counts[.whatsapp] ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(n.formatted()).font(Theme.caption(26, weight: .bold)).foregroundStyle(Theme.whatsapp)
                    Text("received over WhatsApp").font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(n.formatted()).font(Theme.caption(26, weight: .bold)).foregroundStyle(Theme.whatsapp)
                    Text("received over WhatsApp").font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if data.whatsappKept > 0 {
                Text("\(data.whatsappKept) of them are worth keeping, usually photos of your own family sent by relatives.")
                    .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button("Show WhatsApp files") { store.filter = .whatsapp }.buttonStyle(.link)
        }
    }
}

struct MosaicTile: View {
    @Environment(LibraryStore.self) private var store
    let item: MediaItem
    @State private var image: NSImage?
    @State private var hover = false
    private var offline: Bool { DriveRecovery.volume(item.path).map(store.offlineDrives.contains) ?? false }

    var body: some View {
        Color.primary.opacity(0.05)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } }
            .overlay(alignment: .bottomLeading) {
                if hover, let t = item.title {
                    Text(t).font(Theme.caption(12)).foregroundStyle(.white).lineLimit(2)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                }
            }
            .overlay { Rectangle().strokeBorder(Theme.indigo, lineWidth: store.selection.contains(item.path) ? 3 : 0) }
            .clipped()
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(count: 2) { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
            .simultaneousGesture(TapGesture().onEnded {
                store.selection = [item.path]
                NotificationCenter.default.post(name: .showDetails, object: nil)
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title ?? item.filename)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                store.selection = [item.path]
                NotificationCenter.default.post(name: .showDetails, object: nil)
            }
            .task(id: item.path + String(offline)) {
                if offline {
                    image = await ThumbnailStore.shared.savedPreview(path: item.path, sha: item.sha)
                } else {
                    image = await ThumbnailStore.shared.thumbnail(path: item.path, sha: item.sha, kind: item.kind, size: 720)
                }
            }
    }
}

struct OverviewData {
    struct YearRow: Identifiable { var id: String { year + verdict }; let year: String; let verdict: String; let count: Int }
    struct Pin: Identifiable {
        var id: String { "\(name)|\(coordinate.latitude),\(coordinate.longitude)" }
        let name: String; let fullPlace: String?; let coordinate: CLLocationCoordinate2D; let count: Int
    }
    var best: [MediaItem] = []
    /// Highlights of what you or the AI kept; before there are enough of those, good-looking photos from anywhere in the library.
    var bestAreKept = true
    var years: [YearRow] = []
    var categories: [(String, Int)] = []
    var pins: [Pin] = []
    var whatsappKept = 0
    var span: String?

    /// Everything here comes from the list index, so the page loads quickly at any size.
    static func load(_ db: Database, scope: String? = nil) -> OverviewData {
        var d = OverviewData()
        let iso = ISO8601DateFormatter()
        func ints(_ sql: String) -> [Int64] { ((try? db.query(sql)) ?? []).compactMap { $0["id"] as? Int64 } }
        func evenly(_ ids: [Int64], _ n: Int) -> [Int64] {
            ids.count <= n ? ids : stride(from: 0, to: ids.count, by: max(1, ids.count / n)).map { ids[$0] }
        }
        // Best moments: the sharpest, most keepable photos of everything kept. Samples and client work aren't yours
        // to remember, unless you're looking at that very folder.
        let personal = (try? db.folderNotes())?.personalCondition(viewing: scope) ?? "1=1"
        func photos(_ which: String) -> [[String: Any]] { (try? db.query("""
            SELECT path, filename, kind, verdict, title, best_date, place, ai_keep, ai_category, whatsapp, screenshot, near_dup_group, sha256
            FROM listing WHERE \(which) AND \(personal) AND kind='photo' AND sensitive IS NULL AND exact_dup_of IS NULL AND \(LibraryFilter.inPlace)
            ORDER BY (COALESCE(ai_keep,0) * (1 + COALESCE(ai_quality,2)) + COALESCE(aesthetic,0)) DESC LIMIT 60
            """)) ?? [] }
        var rows = photos("verdict='keep'")
        if rows.count < 5 {
            d.bestAreKept = false
            rows = photos("(verdict IS NULL OR verdict IN ('keep','review')) AND COALESCE(issues,'')='' AND COALESCE(screenshot,0) < 0.5")
        }
        // Prefer variety: at most two photos from the same day.
        var perDay: [String: Int] = [:], more: [[String: Any]] = []
        func add(_ r: [String: Any]) {
            d.best.append(MediaItem(
                path: r["path"] as! String, filename: r["filename"] as? String ?? "", kind: .photo,
                verdict: (r["verdict"] as? String).flatMap(Verdict.init(rawValue:)), title: r["title"] as? String, date: (r["best_date"] as? String).flatMap { iso.date(from: $0) },
                place: r["place"] as? String, keep: r["ai_keep"] as? Double, category: r["ai_category"] as? String,
                whatsapp: r["whatsapp"] as? Double ?? 0, screenshot: 0, nearGroup: nil, sha: r["sha256"] as? String ?? ""))
        }
        for r in rows where d.best.count < 9 {
            let day = String((r["best_date"] as? String ?? "").prefix(10))
            if perDay[day, default: 0] >= 2 { more.append(r); continue }
            perDay[day, default: 0] += 1
            add(r)
        }
        for r in more.prefix(max(0, 7 - d.best.count)) { add(r) }
        // Years × verdict. Exact copies already carry verdict 'duplicate'.
        for r in (try? db.query("""
            SELECT substr(best_date,1,4) y, COALESCE(verdict,'none') v, COUNT(*) n
            FROM listing WHERE best_date IS NOT NULL GROUP BY y, v ORDER BY y
            """)) ?? [] {
            let v = (r["v"] as? String).flatMap(Verdict.init(rawValue:))?.displayName ?? "No suggestion"
            d.years.append(YearRow(year: r["y"] as? String ?? "?", verdict: v, count: Int(r["n"] as? Int64 ?? 0)))
        }
        if let a = d.years.first?.year, let b = d.years.last?.year { d.span = a == b ? a : "\(a) to \(b)" }
        d.categories = ((try? db.query("SELECT ai_category c, COUNT(*) n FROM listing WHERE ai_category IS NOT NULL GROUP BY c ORDER BY n DESC")) ?? [])
            .compactMap { r in (r["c"] as? String).map { ($0, Int(r["n"] as? Int64 ?? 0)) } }
        // Map pins: one per place , positioned by one photo from each.
        let byPlace = (try? db.query("SELECT place p, COUNT(*) n, MIN(rowid) r FROM listing WHERE place IS NOT NULL GROUP BY place ORDER BY n DESC LIMIT 300")) ?? []
        if !byPlace.isEmpty {
            let coords = Dictionary(((try? db.query("SELECT rowid id, lat, lon FROM listing WHERE rowid IN (\(byPlace.compactMap { $0["r"] as? Int64 }.map(String.init).joined(separator: ",")))")) ?? [])
                .compactMap { r -> (Int64, (Double, Double))? in
                    guard let id = r["id"] as? Int64, let la = r["lat"] as? Double, let lo = r["lon"] as? Double else { return nil }
                    return (id, (la, lo))
                }, uniquingKeysWith: { a, _ in a })
            d.pins = byPlace.compactMap { r in
                guard let id = r["r"] as? Int64, let (la, lo) = coords[id] else { return nil }
                let full = r["p"] as? String
                return Pin(name: full?.shortPlace ?? "", fullPlace: full, coordinate: .init(latitude: la, longitude: lo), count: Int(r["n"] as? Int64 ?? 0))
            }
        } else {
            // Not geocoded yet: cluster a sample of located files.
            let ids = evenly(ints("SELECT rowid id FROM listing WHERE lat IS NOT NULL"), 3000)
            if !ids.isEmpty {
                let scale = max(1, ((try? db.query("SELECT COUNT(*) n FROM listing WHERE lat IS NOT NULL").first?["n"] as? Int64) ?? 1) / Int64(ids.count))
                d.pins = ((try? db.query("""
                    SELECT ROUND(lat,2) la, ROUND(lon,2) lo, COUNT(*) n FROM listing WHERE rowid IN (\(ids.map(String.init).joined(separator: ","))) GROUP BY la, lo
                    """)) ?? []).compactMap { r in
                    guard let la = r["la"] as? Double, let lo = r["lo"] as? Double else { return nil }
                    return Pin(name: "", fullPlace: nil, coordinate: .init(latitude: la, longitude: lo), count: Int((r["n"] as? Int64 ?? 0) * scale))
                }
            }
        }
        d.whatsappKept = Int((try? db.query("SELECT COUNT(*) n FROM listing WHERE whatsapp>=0.5 AND verdict='keep'").first?["n"] as? Int64) ?? 0)
        return d
    }

    /// Friendly names for common camera model codes.
    static func cameraName(_ m: String) -> String {
        let known = ["ILCE-7M4": "Sony A7 IV", "ILCE-7RM3": "Sony A7R III", "ILCE-7RM3A": "Sony A7R IIIA",
                     "SM-N770F": "Samsung Note10 Lite", "FC3411": "DJI Air 2S", "NIKON Z 6_2": "Nikon Z6 II"]
        return known[m] ?? m.replacingOccurrences(of: "NIKON ", with: "Nikon ")
    }
}

// MARK: cleanup deck

/// "Where the space can come from": one card per cleanup reason / folder type, with size, samples, Review and Move to Cleanup….
struct CleanupDeck: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let cards: [CleanupCard]
    let wide: Bool
    @State private var showAll = false
    @State private var columns = 2

    private var cardWidth: CGFloat { min(360, Theme.sz(243)) }
    /// Whole rows, so the short list never ends in a gap: 3 in one or three columns, 4 in two or four.
    private var firstFew: Int { columns == 2 ? 4 : max(3, columns) }

    var body: some View {
        let total = cards.first { $0.source == .safeToClear }?.bytes ?? 0
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Cleanup suggestions").font(Theme.caption(19))
                    if total > 0 {
                        Text("\(total.bytesText) to review")
                            .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    toggleAllButton
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cleanup suggestions").font(Theme.caption(19))
                    FlowLayout(spacing: 10) {
                        if total > 0 {
                            Text("\(total.bytesText) to review")
                                .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                        }
                        toggleAllButton
                    }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 14)], spacing: 14) {
                ForEach(showAll ? cards : Array(cards.prefix(firstFew))) { CleanupCardView(card: $0) }
            }
            .onGeometryChange(for: Int.self) { max(1, Int(($0.size.width + 14) / (cardWidth + 14))) } action: { columns = $0 }
        }
    }

    @ViewBuilder private var toggleAllButton: some View {
        if cards.count > firstFew {
            Button(showAll ? "Show fewer" : "Show all \(cards.count)") {
                withAnimation(reduceMotion ? nil : .snappy) { showAll.toggle() }
            }.buttonStyle(.link)
        }
    }
}

private extension CleanupCard {
    /// Being big is no reason to let a file go, so those cards only open the list.
    var offersMove: Bool { source != .issue(.largeVideo) && source != .issue(.largeFile) }
}

struct CleanupCardView: View {
    @Environment(LibraryStore.self) private var store
    let card: CleanupCard
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: card.symbol).foregroundStyle(tint).font(.system(size: Theme.sz(13), weight: .semibold))
                // Two lines so long titles ("Weaker similar shot") stay readable at the largest text size.
                Text(card.title).font(Theme.caption(15.5)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(card.bytes.bytesText).font(Theme.caption(24, weight: .bold)).monospacedDigit()
                    Text("in \(card.count.formatted()) \(card.count == 1 ? "file" : "files")").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.bytes.bytesText).font(Theme.caption(24, weight: .bold)).monospacedDigit()
                    Text("in \(card.count.formatted()) \(card.count == 1 ? "file" : "files")").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                }
            }
            Text(card.detail).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 3) {
                ForEach(card.samples.prefix(5)) { SampleThumb(item: $0) }
                if card.samples.isEmpty { Color.clear.frame(height: 44) }
            }
            .frame(height: 44)
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    reviewButton
                    Spacer(minLength: 4)
                    if card.offersMove { cleanupButton }
                }
                FlowLayout(spacing: 8) {
                    reviewButton
                    if card.offersMove { cleanupButton }
                }
            }
        }
        .padding(14)
        // Cards in a row share the tallest card's height, so a wrapped title doesn't misalign its neighbours.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(hover ? tint.opacity(0.5) : Theme.hairline))
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(tint).frame(width: 3).padding(.vertical, 14) }
        .onHover { hover = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(card.title), \(card.count.fileCountText), \(card.bytes.bytesText)")
    }

    private var reviewButton: some View {
        Button("Review") { store.filter = card.filter }
            .scaledButton()
            .help(card.count == 1 ? "Open this file" : "Open these \(card.count.formatted()) files")
    }

    private var cleanupButton: some View {
        Button("Move to Cleanup…") { store.moveRequest = MoveRequest(source: .query(ItemQuery(filter: card.filter))) }
            .scaledButton()
            .help("Move eligible files in this group to a Cleanup folder (asks first, skips protected ones, never deletes)")
    }

    private var tint: Color {
        switch card.source {
        case .safeToClear: Theme.leaf
        case .duplicates: Theme.mauve
        case .issue(let k): k.tint
        case .unit: Theme.indigo
        }
    }
}

/// Small square sample on a cleanup card.
struct SampleThumb: View {
    @Environment(LibraryStore.self) private var store
    let item: MediaItem
    @State private var image: NSImage?
    private var offline: Bool { DriveRecovery.volume(item.path).map(store.offlineDrives.contains) ?? false }

    var body: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if item.unit != nil {
                Image(systemName: "folder.fill").foregroundStyle(Theme.indigo.opacity(0.7))
            } else if let image {
                if item.kind.isVisualMedia { Image(nsImage: image).resizable().scaledToFill() }
                else { Image(nsImage: image).resizable().scaledToFit().padding(4) }
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .help(item.title ?? item.filename)
        .task(id: item.path + String(offline)) {
            guard item.unit == nil else { return }
            if offline {
                image = await ThumbnailStore.shared.savedPreview(path: item.path, sha: item.sha)
            } else {
                image = await ThumbnailStore.shared.thumbnail(path: item.path, sha: item.sha, kind: item.kind)
            }
        }
    }
}

struct OverviewKey: Equatable { let ready: Bool; let facetsVersion: Int; let scopeFolder: String? }

/// What Home last showed.
struct HomePage {
    let key: OverviewKey
    let data: OverviewData
    let cards: [CleanupCard]
    let noticed: [Learning.Suggestion]
}

/// "Keepwise noticed…": rules learned from your own choices, each one click (and one ⌘Z) away.
struct NoticedCard: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    let suggestions: [Learning.Suggestion]
    @State private var confirming: Learning.Suggestion?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "lightbulb.max.fill").foregroundStyle(Theme.marigold)
                Text("Keepwise noticed…").font(Theme.caption(16))
            }
            ForEach(suggestions, id: \.key) { s in
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(s.description).font(.system(size: Theme.sz(12.5))).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        actionButton(s)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(s.description).font(.system(size: Theme.sz(12.5))).fixedSize(horizontal: false, vertical: true)
                        actionButton(s)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.marigold.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.marigold.opacity(0.25)))
        .confirmationDialog(confirming.map {
            $0.verdict == .junk ? "Mark \($0.count.fileCountText) for Cleanup?" : "Mark \($0.count.fileCountText) as \($0.verdict.displayName)?"
        } ?? "",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { s in
            Button(s.verdict == .junk ? "Mark for Cleanup" : "Mark as \(s.verdict.displayName)") { apply(s) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Only your choice changes; nothing is moved. Protected and private files are left alone. You can undo with ⌘Z.")
        }
    }

    private func actionButton(_ s: Learning.Suggestion) -> some View {
        // .bordered (unlike the default push button) honours .font, so it grows with the chosen text size.
        Button { confirming = s } label: { Text(actionTitle(s)).font(.system(size: Theme.sz(12.5), weight: .medium)) }
            .buttonStyle(.bordered)
            .fixedSize()
    }

    private func actionTitle(_ s: Learning.Suggestion) -> String {
        let which = s.count == 1 ? "it" : "all \(s.count.formatted())"
        return s.verdict == .junk ? "Mark \(which) for Cleanup…" : "Keep \(which)…"
    }

    private func apply(_ s: Learning.Suggestion) {
        let reader = store.reader
        Task {
            let paths = await reader.paths(for: s)
            store.setVerdict(s.verdict, for: paths, undo: undoManager)
        }
    }
}

private struct GoalRow: View {
    @Environment(LibraryStore.self) private var store
    @AppStorage("dailyGoal") private var goal = 0
    @State private var done = 0

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                goalPicker
                goalProgress
            }
            VStack(alignment: .leading, spacing: 8) {
                goalPicker
                if goal > 0 {
                    FlowLayout(spacing: 10) { goalProgress }
                }
            }
        }
        .help("Each file you decide counts once per day. Review pauses at your goal, then offers another batch.")
        .task(id: store.facetsVersion) { done = await store.reader.reviewedToday() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { done = await store.reader.reviewedToday() }
        }
    }

    private var goalPicker: some View {
        Picker("Daily goal", selection: $goal) {
            Text("Off").tag(0)
            ForEach([25, 50, 100], id: \.self) { Text("\($0) files").tag($0) }
        }.fixedSize()
    }

    @ViewBuilder private var goalProgress: some View {
        if goal > 0 {
            ProgressView(value: Double(min(goal, done)), total: Double(goal))
                .frame(minWidth: 100, maxWidth: 180)
            HStack(spacing: 6) {
                Text("\(done) of \(goal) today").monospacedDigit()
                if done >= goal {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.leaf).accessibilityLabel("Goal reached")
                }
            }
        }
    }
}
