import SwiftUI
import Charts
import KeepwiseCore

/// Window ▸ AI Usage: what the optional cloud AI did and cost, per day, model and key, next to your limits.
struct UsageView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(JobRunner.self) private var jobs
    @Environment(\.openSettings) private var openSettings
    @AppStorage("usagePeriod") private var period = UsageReport.Period.month
    @AppStorage("usageSplit") private var split = UsageReport.Split.model
    @State private var lines: [ClaudeUsageLine] = []
    @State private var gemini: [GeminiUsageLine] = []
    @State private var today: [QuotaRow] = []
    @State private var loaded = false
    @State private var picked: String?
    @State private var showFiles = false
    private let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    private var report: UsageReport { UsageReport(lines, period: period, split: split) }

    var body: some View {
        let r = report
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 260)
                } else if lines.isEmpty && gemini.isEmpty && today.isEmpty {
                    empty
                } else {
                    if store.config.aiProvider == .claude || !lines.isEmpty {
                        tiles(r)
                        limits
                        if period != .today { chartCard(r) }
                        tableCard(r)
                    }
                    if store.config.aiProvider == .gemini || !gemini.isEmpty { geminiCard }
                    filesCard
                    footnote
                }
            }
            .padding(24)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.lightbox)
        .appTint().opensFromTitle()
        .task(id: "\(period.rawValue) \(jobs.running)") { await load() }
        .onReceive(timer) { _ in if jobs.running { Task { await load() } } }
    }

    private func load() async {
        let side = store.side
        async let a = side.claudeUsage()
        async let b = side.geminiUsage(since: period.firstDay())
        async let c = side.quotaRows(day: QuotaDay.today)
        let new = await (a, b, c)
        guard !Task.isCancelled else { return }
        if new.0 != lines { lines = new.0 }
        if new.1 != gemini { gemini = new.1 }
        if new.2 != today { today = new.2 }
        loaded = true
    }

    // MARK: header

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) { title; Spacer(minLength: 20); periodPicker }
            VStack(alignment: .leading, spacing: 12) { title; periodPicker }
        }
    }
    private var title: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("AI Usage").font(Theme.caption(26, weight: .bold))
            Text(store.config.localOnly ? "Local Only is on: nothing is being sent to cloud AI."
                 : store.config.aiProvider == .claude ? "Using \(store.config.claudeModel.friendlyModel)."
                 : store.config.accounts.contains(where: \.enabled) ? "Using Gemini, on its free daily allowance."
                 : store.config.cloudAISetUp ? "Gemini is chosen in Settings, but it has no working key." : "Cloud AI is optional and not set up.")
                .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var periodPicker: some View {
        Picker("Period", selection: $period) {
            ForEach(UsageReport.Period.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).tint(Theme.indigoFill).labelsHidden().fixedSize()
        .accessibilityLabel("Period")
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "chart.bar.xaxis").font(.system(size: 44)).foregroundStyle(Theme.indigo.opacity(0.7)).accessibilityHidden(true)
            Text("No AI use yet").font(Theme.caption(20, weight: .bold))
            Text("Keepwise works without it. If you turn on cloud AI, every check it makes and what it cost will show up here.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true)
            Button("Set Up AI…") { SettingsTab.ai.choose(); openSettings() }.scaledButton()
        }
        .frame(maxWidth: .infinity, minHeight: 380)
    }

    // MARK: numbers

    private func tiles(_ r: UsageReport) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170 * max(1, Theme.scale * 0.9)), spacing: 12, alignment: .top)], spacing: 12) {
            tile("Claude cost", r.total.usd.usdText, period == .today ? "since \(QuotaDay.lastReset.formatted(date: .omitted, time: .shortened))" : period == .all ? "since you started" : "in the last \(period.title.lowercased())")
            tile("Files checked", r.total.requests.formatted(), r.total.errors > 0 ? "\(r.total.errors.formatted()) \(r.total.errors == 1 ? "request" : "requests") failed and cost nothing" : "none failed")
            tile("Average per file", r.total.perCheck?.usdUnitText ?? "–", r.total.perCheck.map { "about \(($0 * 1000).usdText) per 1,000 files" } ?? "no files in this period")
            tile("Tokens", r.total.tokens.compactText, r.total.cached > 0 ? "\(Int((Double(r.total.cached) / Double(max(1, r.total.tokens)) * 100).rounded()))% reused at a tenth or less of the price" : "text and picture data")
        }
    }

    private func tile(_ label: String, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: Theme.sz(12), weight: .medium)).foregroundStyle(.secondary)
            Text(value).font(.system(size: Theme.sz(24), weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(note).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: Theme.sz(84), alignment: .topLeading)
        .card()
        .accessibilityElement(children: .combine)
    }

    /// Today against your limits: the overall one, and each key that has its own.
    @ViewBuilder private var limits: some View {
        let day = UsageReport(lines, period: .today, split: .key)
        let budget = store.config.claudeDailyBudget
        let own = store.config.claudeKeys.filter { $0.dailyLimit != nil }
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { Text("Today’s limit").font(Theme.caption(16)); Spacer(); resetNote }
                VStack(alignment: .leading, spacing: 3) { Text("Today’s limit").font(Theme.caption(16)); resetNote }
            }
            if budget > 0 {
                Meter(label: "All keys together", used: day.total.usd, limit: budget)
            } else {
                Label("No overall limit is set, so Keepwise never stops by itself. \(day.total.usd.usdText) used today.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.marigold).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(own) { k in
                Meter(label: k.label, used: day.rows.first { $0.id == k.id }?.total.usd ?? 0, limit: k.dailyLimit ?? 0)
            }
            Button("Change Limits…") { SettingsTab.ai.choose(); openSettings() }.buttonStyle(.link).font(.system(size: Theme.sz(12)))
        }
        .card()
    }
    private var resetNote: some View {
        Text("Starts again at \(QuotaDay.nextReset.formatted(date: .omitted, time: .shortened))")
            .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
            .help("Midnight in California, when the AI services start a new day.")
    }

    // MARK: chart

    private func name(_ series: String) -> String { split == .model ? series.friendlyModel : store.config.claudeKeyName(series) }

    /// Colours belong to a model or key for good, whatever the period shows: models by their place in the catalogue,
    /// keys by when they were first used.
    private var seriesOrder: [String] {
        split == .model ? ClaudeModels.catalog.map(\.id) : lines.reduce(into: []) { if let k = $1.key, !$0.contains(k) { $0.append(k) } }
    }
    private func color(_ series: String) -> Color {
        guard let i = seriesOrder.firstIndex(of: series), i < Theme.series.count else { return Theme.seriesOther }
        return Theme.series[i]
    }

    /// Bars with their place in the stack, lowest first, in the legend's order and with a thin gap between colours.
    private struct Piece: Identifiable { let bar: UsageReport.Bar; let from: Double, to: Double; var id: String { bar.id } }
    private func stack(_ r: UsageReport) -> [Piece] {
        let order = seriesOrder, place = { (s: String) in order.firstIndex(of: s) ?? order.count }
        let days = Dictionary(grouping: r.bars, by: \.start).mapValues { $0.sorted { place($0.series) < place($1.series) } }
        let gap = (days.values.map { $0.reduce(0) { $0 + $1.usd } }.max() ?? 0) * 2 / 170
        return days.keys.sorted().flatMap { d -> [Piece] in
            var y = 0.0
            return days[d]!.map { b in
                defer { y += b.usd }
                return Piece(bar: b, from: y == 0 ? 0 : min(y + gap, y + b.usd * 0.8), to: y + b.usd)
            }
        }
    }

    private func chartCard(_ r: UsageReport) -> some View {
        let order = seriesOrder
        let series = Set(r.bars.map(\.series)).sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }
        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { chartTitle(r); Spacer(); splitPicker }
                VStack(alignment: .leading, spacing: 8) { chartTitle(r); splitPicker }
            }
            if r.bars.isEmpty {
                Text("Nothing was sent to Claude in this period.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else {
                chart(r, series: series)
                if series.count > 1 {
                    FlowLayout(spacing: 14) {
                        ForEach(series, id: \.self) { s in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 2.5).fill(color(s)).frame(width: 10, height: 10)
                                Text(name(s)).font(.system(size: Theme.sz(12)))
                            }
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
        }
        .card()
    }
    private func chartTitle(_ r: UsageReport) -> some View {
        Text(r.step == .day ? "Cost per day" : r.step == .week ? "Cost per week" : "Cost per month").font(Theme.caption(16))
    }
    private var splitPicker: some View {
        Picker("Split by", selection: $split) {
            ForEach(UsageReport.Split.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).tint(Theme.indigoFill).fixedSize().font(.system(size: Theme.sz(12)))
    }

    private func chart(_ r: UsageReport, series: [String]) -> some View {
        let unit: Calendar.Component = r.step == .day ? .day : r.step == .week ? .weekOfYear : .month
        let top = Dictionary(grouping: r.bars, by: \.start).mapValues { $0.reduce(0) { $0 + $1.usd } }
        let end = Self.local(UsageReport.day(r.last, plus: 1))
        return Chart {
            ForEach(stack(r)) { p in
                let b = p.bar
                BarMark(x: .value("Day", Self.local(b.start), unit: unit), yStart: .value("Cost", p.from), yEnd: .value("Cost", p.to),
                        width: r.step == .day && period == .week ? .fixed(24) : .automatic)
                    .foregroundStyle(color(b.series))
                    .opacity(picked == nil || picked == b.start ? 1 : 0.45)
                    .cornerRadius(2)
                    .accessibilityLabel("\(Self.span(b.start, step: r.step)), \(name(b.series))")
                    .accessibilityValue("\(b.usd.usdText), \(b.requests.fileCountText)")
            }
            if let p = picked, let sum = top[p] {
                RuleMark(x: .value("Day", Self.local(p), unit: unit))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        tooltip(p, sum: sum, r)
                    }
            }
        }
        .chartXScale(domain: Self.local(UsageReport.barStart(of: r.first, step: r.step))...max(end, Self.local(r.first).addingTimeInterval(86_400)))
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine().foregroundStyle(Theme.hairline)
                AxisValueLabel { if let d = v.as(Double.self) { Text(Self.axis(d, top: top.values.max() ?? 0)).font(.system(size: Theme.sz(11))).monospacedDigit() } }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                AxisValueLabel(format: r.step == .month ? .dateTime.month(.abbreviated).year(.twoDigits) : .dateTime.day().month(.abbreviated), centered: period == .week)
                    .font(.system(size: Theme.sz(11)))
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { g in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let at) = phase, let plot = proxy.plotFrame,
                              let d = proxy.value(atX: at.x - g[plot].origin.x, as: Date.self) else { picked = nil; return }
                        let s = UsageReport.barStart(of: Self.day(d), step: r.step)
                        picked = top[s] == nil ? nil : s
                    }
            }
        }
        .frame(height: 210)
        .accessibilityLabel(r.step == .day ? "Claude cost per day" : "Claude cost over time")
    }

    private func tooltip(_ start: String, sum: Double, _ r: UsageReport) -> some View {
        let parts = r.bars.filter { $0.start == start }.sorted { $0.usd > $1.usd }
        return VStack(alignment: .leading, spacing: 4) {
            Text(Self.span(start, step: r.step)).font(.system(size: Theme.sz(11))).foregroundStyle(.secondary)
            Text(sum.usdText).font(.system(size: Theme.sz(14), weight: .semibold))
            ForEach(parts) { b in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(color(b.series)).frame(width: 8, height: 8)
                    Text(name(b.series)); Spacer(minLength: 12)
                    Text("\(b.usd.usdText) · \(b.requests.fileCountText)").foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.system(size: Theme.sz(11.5)))
            }
        }
        .padding(10)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .fixedSize()
        .allowsHitTesting(false)
    }

    // MARK: table

    private func tableCard(_ r: UsageReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(split == .model ? "By model" : "By key").font(Theme.caption(16))
                Spacer()
                if period == .today { splitPicker }
            }
            if r.rows.isEmpty {
                Text("Nothing was sent to Claude in this period.").foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    Grid(alignment: .trailing, horizontalSpacing: 22, verticalSpacing: 9) {
                        GridRow {
                            Text(split == .model ? "Model" : "Key").gridColumnAlignment(.leading)
                            Text("Files"); Text("Failed"); Text("Tokens in"); Text("Reused"); Text("Tokens out"); Text("Per file"); Text("Cost")
                        }
                        .font(.system(size: Theme.sz(11.5), weight: .medium)).foregroundStyle(.secondary)
                        Divider().gridCellUnsizedAxes(.horizontal)
                        ForEach(r.rows) { row in
                            GridRow {
                                HStack(spacing: 7) {
                                    RoundedRectangle(cornerRadius: 2.5).fill(color(row.id)).frame(width: 10, height: 10).accessibilityHidden(true)
                                    Text(name(row.id)).lineLimit(1)
                                }
                                cells(row.total)
                            }
                        }
                        if r.rows.count > 1 {
                            Divider().gridCellUnsizedAxes(.horizontal)
                            GridRow { Text("Total"); cells(r.total) }.fontWeight(.semibold)
                        }
                    }
                    .font(.system(size: Theme.sz(12.5))).monospacedDigit()
                    .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    @ViewBuilder private func cells(_ t: UsageReport.Total) -> some View {
        Text(t.requests.formatted())
        Text(t.errors.formatted()).foregroundStyle(t.errors > 0 ? Theme.marigold : Color.secondary)
        Text(t.input.compactText).help(t.input.formatted())
        Text(t.cached.compactText).help("\(t.cached.formatted()) tokens Claude had already read, at a tenth or less of the price")
        Text(t.output.compactText).help(t.output.formatted())
        Text(t.perCheck?.usdUnitText ?? "–")
        Text(t.usd.usdText)
    }

    // MARK: Gemini

    private struct Allowance: Identifiable { let id: String, name: String, role: String; let used: Int, limit: Int, accounts: Int, full: Bool }
    private var allowances: [Allowance] {
        let cfg = store.config, ids = Set(cfg.accounts.filter(\.enabled).map(\.id))
        guard !ids.isEmpty else { return [] }
        var list = [(cfg.decisionModel, "Suggestions")]
        list += cfg.describeChain.enumerated().map { ($1, $0 == 0 ? "Descriptions" : "Descriptions, when the one above is busy") }
        return list.compactMap { m, role in
            guard let l = cfg.limit(m) else { return nil }
            let rows = today.filter { $0.model == m && ids.contains($0.account) }
            let used = rows.reduce(0) { $0 + $1.requests }
            return Allowance(id: m, name: l.name, role: role, used: used, limit: l.rpd * ids.count, accounts: ids.count,
                             full: rows.count == ids.count && rows.allSatisfy { $0.exhausted || $0.requests >= l.rpd })
        }
    }

    private var geminiCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { Text("Gemini, free allowance today").font(Theme.caption(16)); Spacer(); resetNote }
                VStack(alignment: .leading, spacing: 3) { Text("Gemini, free allowance today").font(Theme.caption(16)); resetNote }
            }
            if allowances.isEmpty {
                HStack {
                    Text("No Gemini account is switched on.").foregroundStyle(.secondary)
                    Button("Add One…") { SettingsTab.ai.choose(); openSettings() }.buttonStyle(.link)
                }
            }
            ForEach(allowances) { a in
                Meter(label: a.name, note: a.role, used: Double(a.used), limit: Double(a.limit), full: a.full,
                      text: "\(a.used.formatted()) of \(a.limit.formatted())")
            }
            if !gemini.isEmpty, period != .today {
                DisclosureGroup("\(period == .all ? "All time" : "Last \(period.title.lowercased())"): \(gemini.reduce(0) { $0 + $1.requests }.formatted()) requests") {
                    Grid(alignment: .trailing, horizontalSpacing: 22, verticalSpacing: 7) {
                        GridRow { Text("Model").gridColumnAlignment(.leading); Text("Account").gridColumnAlignment(.leading); Text("Requests"); Text("Tokens"); Text("Turned away") }
                            .font(.system(size: Theme.sz(11.5), weight: .medium)).foregroundStyle(.secondary)
                        ForEach(gemini, id: \.self) { g in
                            GridRow {
                                Text(store.config.limit(g.model)?.name ?? g.model.friendlyModel); Text(g.account)
                                Text(g.requests.formatted()); Text(g.tokens.compactText).help(g.tokens.formatted()); Text(g.errors.formatted())
                            }
                        }
                    }
                    .font(.system(size: Theme.sz(12.5))).monospacedDigit().padding(.top, 8)
                }
                .font(.system(size: Theme.sz(12.5)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: files

    private var filesCard: some View {
        DisclosureGroup(isExpanded: $showFiles) {
            VStack(alignment: .leading, spacing: 16) {
                if !lines.isEmpty { AIChecksList(provider: "claude") }
                if !gemini.isEmpty || !today.isEmpty { AIChecksList(provider: "gemini") }
            }
            .padding(.top, 10)
        } label: {
            Text("Latest files checked").font(Theme.caption(16)).contentShape(Rectangle())
                .onTapGesture { showFiles.toggle() }
        }
        .card()
    }

    private var footnote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Costs are worked out by Keepwise from Anthropic’s list prices and what each answer reported. They cover only what this library sent. Your bill is in the Claude Console.")
                .fixedSize(horizontal: false, vertical: true)
            Link("Open billing in the Claude Console ↗", destination: URL(string: "https://platform.claude.com/settings/billing")!)
        }
        .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
    }

    // MARK: dates

    /// A quota day as the same calendar date on this Mac, so bars line up with the labels in every time zone.
    static func local(_ day: String) -> Date {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return Date() }
        return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) ?? Date()
    }
    static func day(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    static func span(_ start: String, step: UsageReport.Step) -> String {
        let d = local(start)
        return switch step {
        case .day: d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
        case .week: "Week of " + d.formatted(.dateTime.day().month(.abbreviated).year())
        case .month: d.formatted(.dateTime.month(.wide).year())
        }
    }
    /// One style for the whole axis: whole dollars when it is tall enough, else as many decimals as the steps need.
    static func axis(_ d: Double, top: Double) -> String {
        d == 0 ? "$0" : "$" + d.formatted(.number.precision(.fractionLength(top >= 4 ? 0 : top >= 0.04 ? 2 : 4)))
    }
}

/// How much of a limit is used: a bar with its numbers beside it. The state is written out as well as coloured.
struct Meter: View {
    let label: String
    var note: String?
    let used: Double, limit: Double
    var full = false
    var text: String?

    private var share: Double { limit > 0 ? min(1, used / limit) : 0 }
    private var isFull: Bool { full || (limit > 0 && used >= limit) }
    private var tint: Color { isFull ? Theme.brick : share >= 0.8 ? Theme.marigold : Theme.indigo }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label).font(.system(size: Theme.sz(13), weight: .medium))
                if let note { Text(note).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary) }
                Spacer(minLength: 10)
                if isFull {
                    Label("Used up for today", systemImage: "pause.circle.fill").font(.system(size: Theme.sz(11.5))).foregroundStyle(Theme.brick)
                } else if share >= 0.8 {
                    Label("Nearly used up", systemImage: "exclamationmark.circle").font(.system(size: Theme.sz(11.5))).foregroundStyle(Theme.marigold)
                }
                Text(text ?? "\(used.usdText) of \(limit.usdText)").font(.system(size: Theme.sz(12.5))).monospacedDigit()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(tint.opacity(0.18))
                    Capsule().fill(tint).frame(width: share > 0 ? max(8, g.size.width * share) : 0)
                }
            }
            .frame(height: 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(text ?? "\(used.usdText) of \(limit.usdText)")\(isFull ? ", used up for today" : "")")
    }
}

/// The latest files one service checked. Names only.
private struct AIChecksList: View {
    @Environment(LibraryStore.self) private var store
    let provider: String
    @State private var checks: [Database.AICheckLine]?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(provider == "claude" ? "Claude" : "Gemini").font(.system(size: Theme.sz(12.5), weight: .semibold))
            if let checks {
                if checks.isEmpty { Text("No files yet.").foregroundStyle(.secondary) }
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(c.filename).lineLimit(1).truncationMode(.middle).help(c.folder)
                            Spacer(minLength: 8)
                            Text(c.verdict.flatMap(Verdict.init(rawValue:))?.suggestionName ?? "No suggestion").foregroundStyle(.secondary)
                            Text(Self.when(c.at)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: Theme.sz(130), alignment: .trailing)
                        }
                        .font(.system(size: Theme.sz(12)))
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task { checks = await store.side.recentAIChecks(provider: provider) }
    }

    static func when(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter().date(from: iso) else { return iso }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

extension Int {
    /// 1,284 · 12.9K · 4.2M
    var compactText: String { self < 10_000 ? formatted() : formatted(.number.notation(.compactName).precision(.significantDigits(1...3))) }
}

extension View {
    /// A rounded panel on the lightbox background.
    func card(_ padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline))
    }
}
