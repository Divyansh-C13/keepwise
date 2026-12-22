import SwiftUI
import MapKit
import AVKit
import PDFKit
import KeepwiseCore

struct InspectorView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        let _ = store.revision
        Group {
            if let r = store.selectedRecord {
                RecordDetail(record: r).opensFromTitle()
                    // Key strictly by file path so changing a verdict never resets video/audio playback or scroll position.
                    .id(r.path)
            } else if store.selection.count > 1 {
                MultiSelectionView()
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "photo").font(.system(size: Theme.sz(34), weight: .light)).foregroundStyle(.tertiary)
                    Text(store.kindCounts.contains { !$0.0.isVisualMedia } ? "Select a file" : "Select a photo").font(Theme.caption(17))
                    Text("What it is, what's in it and the reason for its suggestion appear here.")
                        .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: Theme.sz(240))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.panel)
    }
}

struct MultiSelectionView: View {
    @Environment(LibraryStore.self) private var store
    @State private var existingPaths: [String] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(store.selection.count.formatted()) selected").font(Theme.caption(24, weight: .bold))
                Button("Compare Selected…") { store.comparison = ComparisonRequest(paths: store.selection.sorted()) }
                Text("Set a choice for all of them at once.").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VerdictControl(current: nil) { store.setVerdict($0, for: store.selection) }
                Text("Tag them").font(Theme.caption(15)).padding(.top, 6)
                FlowLayout(spacing: 8) {
                    ForEach(store.config.protection.tags, id: \.self) { t in
                        Button { store.setTag(t, on: true, for: store.selection) } label: { Label(t, systemImage: "tag") }
                    }
                }
                FlowLayout(spacing: 8) {
                    Button("Clear my choices") { store.setVerdict(nil, for: store.selection) }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(existingPaths.map { URL(fileURLWithPath: $0) })
                    }
                    .disabled(existingPaths.isEmpty)
                    if !existingPaths.isEmpty && existingPaths.count <= 50 {
                        SafeShareButton(paths: existingPaths)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .task(id: store.selection) {
            let paths = Array(store.selection)
            let offline = store.offlineDrives
            let found = await Task.detached(priority: .utility) {
                let fm = FileManager.default
                var out: [String] = []
                out.reserveCapacity(min(paths.count, 100))
                for p in paths {
                    if Task.isCancelled { return [String]() }
                    if let vol = DriveRecovery.volume(p), offline.contains(vol) { continue }
                    if fm.fileExists(atPath: p) { out.append(p) }
                }
                return out
            }.value
            guard !Task.isCancelled else { return }
            existingPaths = found
        }
    }
}

struct RecordDetail: View {
    @Environment(LibraryStore.self) private var store
    @Environment(JobRunner.self) private var jobs
    let record: MediaRecord
    @State private var preview: NSImage?
    @State private var previewLoaded = false
    @State private var zoom = PreviewZoom()
    @State private var expandExcerpt = false
    @State private var expandOCR = false
    /// For an exact copy that was never sent to AI, the original's analysis (loaded off the main thread).
    @State private var original: MediaRecord?
    @AppStorage("simpleControls") private var simple = false
    private var offline: Bool { DriveRecovery.volume(record.path).map(store.offlineDrives.contains) ?? false }
    private var ai: AIResult? { record.ai ?? original?.ai }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(alignment: .leading, spacing: 20) {
                    header
                    statusBanners
                    if let other = record.exactDuplicateOf {
                        Button("Compare with Original…") { store.comparison = ComparisonRequest(paths: [record.path, other]) }
                    } else if let group = record.nearDuplicateGroup {
                        Button("Compare Similar Shots…") { store.comparison = ComparisonRequest(paths: [record.path], group: group) }
                    }
                    verdictBlock
                    FolderNoteBanner(record: record)
                    // The folder's own reason is in the banner above.
                    let by = (record.protectedBy ?? []).filter { !["#project", "#samples", "#papers"].contains($0) || record.folderPurpose == nil }
                    if !by.isEmpty { protectionBanner(by) }
                    if record.userVerdict == nil, record.effectiveVerdict != nil, let s = record.scores {
                        DisclosureGroup("Why this suggestion?") { WhyBlock(scores: s) }
                    }
                    paperwork
                    unitInfo
                    problems
                    if record.kind == .photo || !record.people.isEmpty { PeopleSection(record: record, image: preview) }
                    TagsSection(record: record)
                    if let c = record.content { contentSection(c) }
                    if let d = ai?.description { description(d) }
                    if ai == nil && !store.config.localOnly && !simple { notAnalysed }
                    if !simple, let d = ai?.decision, record.exactDuplicateOf == nil { decision(d) }
                    DisclosureGroup("File details") {
                        VStack(alignment: .leading, spacing: 16) {
                            onDevice
                            if !store.config.localOnly { location }
                            file
                            if let o = record.origin { OriginBlock(origin: o) }
                            provenance
                        }
                    }
                }
                .padding(18)
            }
        }
        .task(id: record.path + record.sha256 + String(offline)) {
            preview = nil
            previewLoaded = false
            zoom = PreviewZoom()
            if offline {
                preview = await ThumbnailStore.shared.savedPreview(path: record.path, sha: record.sha256)
                previewLoaded = true
                return
            }
            guard record.missing != true else { previewLoaded = true; return }
            if record.kind == .video || record.kind == .audio || (record.kind == .document && record.ext.lowercased() == "pdf") {
                previewLoaded = true
                return
            }
            preview = await ThumbnailStore.shared.thumbnail(path: record.path, sha: record.sha256, kind: record.kind, size: 1400)
            previewLoaded = true
        }
        .task(id: record.exactDuplicateOf) {
            if record.ai == nil, let p = record.exactDuplicateOf {
                original = await store.reader.record(path: p)
            } else {
                original = nil
            }
        }
    }

    // MARK: hero

    @ViewBuilder private var hero: some View {
        let isPDF = record.kind == .document && record.ext.lowercased() == "pdf" && record.content?.locked != true
        let imageLabel = ai?.description?.title ?? record.filename
        ZStack {
            Theme.lightbox
            if offline {
                if let preview {
                    Image(nsImage: preview).resizable().scaledToFit()
                        .accessibilityLabel("Saved preview of \(imageLabel)")
                } else {
                    Text("Reconnect the drive to see the original.").foregroundStyle(.secondary)
                }
            } else if record.missing == true {
                VStack(spacing: 8) {
                    Image(systemName: "questionmark.folder").font(.system(size: Theme.sz(40), weight: .light)).foregroundStyle(Theme.brick.opacity(0.8))
                    Text("Not at its path any more").font(Theme.caption(14)).foregroundStyle(.secondary)
                }
            } else if record.kind == .video || record.kind == .audio {
                MediaPane(url: URL(fileURLWithPath: record.path))
            } else if isPDF {
                PDFPreviewView(url: URL(fileURLWithPath: record.path))
            } else if let preview {
                ZoomablePreview(image: preview, label: imageLabel, zoom: $zoom)
                    .overlay(alignment: .topTrailing) {
                        ZoomControls(keyboardShortcuts: false, zoom: $zoom)
                            .padding(6)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            .padding(8)
                    }
                    .help("Use zoom buttons, double-click, or pinch to zoom")
            } else if previewLoaded {
                VStack(spacing: 8) {
                    Image(systemName: record.kind.symbol).font(.system(size: Theme.sz(34), weight: .light)).foregroundStyle(.secondary)
                    Text("Preview unavailable").font(Theme.caption(14)).foregroundStyle(.secondary)
                    if let firstErr = record.plainErrors.first {
                        Text(firstErr).font(.system(size: Theme.sz(11))).foregroundStyle(.tertiary).multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 16)
                    }
                    Button("Open in Default App") { NSWorkspace.shared.open(URL(fileURLWithPath: record.path)) }
                        .disabled(offline || record.missing == true)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(height: record.kind == .audio ? 90 : (isPDF ? 360 : heroHeight))
        .clipped()
    }

    private var heroHeight: CGFloat {
        guard let w = record.width, let h = record.height, w > 0 else { return 280 }
        return min(420, max(220, 380 * Double(h) / Double(w)))
    }

    // MARK: header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ai?.description?.title ?? record.filename)
                .font(Theme.caption(21, weight: .bold)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if record.docClass != nil || record.unit != nil || record.sensitive == true {
                FlowLayout(spacing: 6) {
                    if let d = record.docClass { Badge(text: d.docClassTitle, symbol: "doc.text.fill", color: Theme.slate) }
                    if let u = record.unit { Badge(text: u.unitSingular, symbol: u.unitSymbol, color: Theme.indigo) }
                    if record.sensitive == true { Badge(text: "Private", symbol: "lock.shield.fill", color: Theme.brick) }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if let d = record.bestDate {
                    Label(d.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute()), systemImage: "calendar")
                }
                if let p = record.place { Label(p.formatted, systemImage: "mappin") }
                if !record.people.isEmpty {
                    Label(record.people.map(Self.displayName).joined(separator: ", "), systemImage: "person.crop.circle")
                }
            }
            .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary).labelStyle(InspectorLabelStyle())
        }
    }

    private var verdictBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                // The lit button below says which one it is; a copy has no button of its own.
                if record.effectiveVerdict == .duplicate { VerdictPill(verdict: .duplicate) }
                Text(record.userVerdict == nil && record.effectiveVerdict == .review ? "Needs a look from you" : record.reviewSource).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if record.userVerdict != nil {
                    Button("Clear") { store.setVerdict(nil, for: [record.path]) }.buttonStyle(.link)
                        .help("Take back your choice")
                }
            }
            .font(.system(size: Theme.sz(12), weight: .medium))
            // "Needs a look" is a question, not a suggestion to put it off, so no button is lit for it.
            VerdictControl(current: record.effectiveVerdict == .review ? record.userVerdict : record.effectiveVerdict) { v in
                store.setVerdict(v == record.userVerdict ? nil : v, for: [record.path])
            }
            Group {
                if let dup = record.exactDuplicateOf, record.userVerdict == nil {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Identical to another file. The original is checked again before this one is moved.")
                        Button { store.selection = [dup] } label: {
                            Text("Show the original in “\(((dup as NSString).deletingLastPathComponent as NSString).lastPathComponent)”").lineLimit(1).truncationMode(.middle)
                        }
                        .buttonStyle(.link).help(dup)
                    }
                } else if let u = record.userVerdict {
                    if let aiVerdict = record.ai?.verdict, aiVerdict != u { Text("AI suggested \(aiVerdict.suggestionName).") }
                } else if let why = record.verdictExplanation {
                    Text(why)
                }
            }
            .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: status, paperwork, folders-as-one

    @ViewBuilder private var statusBanners: some View {
        if record.missing == true {
            banner("questionmark.folder.fill", Theme.brick, "File not found at its path",
                   "Moved or deleted outside Keepwise. Its analysis is kept, so if it turns up again elsewhere it's recognised.")
        }
        if let to = record.movedTo {
            banner("arrow.up.forward.square.fill", Theme.slate, "Moved to Cleanup folder",
                   "Now in \(((to as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath). Put it back anytime from Activity & Recovery.")
        }
        if record.sensitive == true {
            banner("lock.shield.fill", Theme.brick, "Private — never sent to AI",
                   "Looks like secrets or other people's personal data. Keepwise never marks it for cleanup automatically.")
        }
        if !record.plainErrors.isEmpty, !record.unplayableHere {
            banner("exclamationmark.triangle.fill", Theme.marigold, "Couldn't read everything in this file",
                   record.plainErrors.prefix(3).joined(separator: "\n"))
        }
    }

    private func banner(_ icon: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).font(.system(size: Theme.sz(13)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: Theme.sz(12.5), weight: .semibold))
                Text(detail).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var paperwork: some View {
        // Left out when the reason under the choice buttons already gives this date.
        if let e = record.ticketDay ?? record.expires,
           record.userVerdict != nil || record.verdictExplanation?.contains(e.formatted(.dateTime.day().month(.abbreviated).year())) != true {
            let past = e < Date()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: past ? "calendar.badge.exclamationmark" : "calendar.badge.clock")
                    .foregroundStyle(past ? Theme.marigold : Theme.slate).frame(width: 16)
                Text(expiryLine(e, past: past)).font(.system(size: Theme.sz(12.5)))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func expiryLine(_ e: Date, past: Bool) -> String {
        let day = e.formatted(.dateTime.day().month(.abbreviated).year())
        let rel = e.formatted(.relative(presentation: .named))
        switch record.docClass {
        case "ticket": return past ? "The trip was on \(day)" : "The trip is on \(day) (\(rel))"
        case "offer": return past ? "Offer ended \(day)" : "Offer ends \(day) (\(rel))"
        default: return past ? "Stopped being useful \(rel) (\(day))" : "Useful until \(day) (\(rel))"
        }
    }

    @ViewBuilder private var unitInfo: some View {
        if let u = record.unit {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: u.unitSymbol).foregroundStyle(Theme.indigo).frame(width: 16)
                Text([u.unitSingular, record.unitFiles.map(\.fileCountText),
                      ByteCountFormatter.string(fromByteCount: record.sizeBytes, countStyle: .file),
                      record.fileModified.map { "last changed \($0.formatted(.relative(presentation: .named)))" }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: Theme.sz(12.5))).fixedSize(horizontal: false, vertical: true)
            }
            .help("Keepwise treats this whole folder as one item: it's kept, reviewed or moved together.")
        }
    }

    private func protectionBanner(_ by: [String]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill").foregroundStyle(Theme.indigo).font(.system(size: Theme.sz(13)))
            VStack(alignment: .leading, spacing: 2) {
                Text("Protected: \(by.map { $0.hasPrefix("#") ? $0 : Self.displayName($0) }.joined(separator: ", "))")
                    .font(.system(size: Theme.sz(12.5), weight: .semibold))
                Text(store.config.protection.askInsteadOfKeep
                     ? "Keepwise won't mark this for cleanup or move it without asking you."
                     : "Keepwise keeps this even if it is suggested for cleanup.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.indigo.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var problems: some View {
        let issues = record.issues
        if !issues.isEmpty {
            section("What counts against it") {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(issues, id: \.self) { i in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: i.kind.symbol).font(.system(size: Theme.sz(11))).foregroundStyle(i.kind.tint).frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(i.kind.title).font(.system(size: Theme.sz(12.5), weight: .medium))
                                if i.kind == .duplicate, let o = record.exactDuplicateOf {
                                    Button("Same file as \((o as NSString).lastPathComponent) in “\(((o as NSString).deletingLastPathComponent as NSString).lastPathComponent)”") { store.selection = [o] }
                                        .buttonStyle(.link).font(.system(size: Theme.sz(11.5)))
                                } else {
                                    Text(i.detail).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: AI

    private func description(_ d: DescriptionResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let text = d.description {
                Text(text).font(.system(size: Theme.sz(13.5))).lineSpacing(3).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let why = d.whyKeepOrNot {
                Text(why).font(Theme.caption(13.5, weight: .regular)).italic().foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let tags = d.tags, !tags.isEmpty {
                FlowLayout(spacing: 5) { ForEach(tags, id: \.self) { Tag(text: $0) } }
            }
            facts {
                kv("Occasion", d.event.map { $0.prettyCategory })
                kv("Scene", d.scene)
                kv("Setting", d.setting)
                kv("Time of day", d.timeOfDay)
                kv("Mood", d.mood)
                kv("People", d.peopleCount.map { $0 == 0 ? "None" : "\($0)" })
                kv("Who", d.people?.joined(separator: "\n"))
                kv("Things", d.objects?.joined(separator: ", "))
                kv("Text in photo", d.visibleText)
                kv("Looks like", d.locationGuess)
            }
        }
    }

    @ViewBuilder private func contentSection(_ c: FileContent) -> some View {
        section(["document": "Document", "spreadsheet": "Spreadsheet", "presentation": "Presentation", "text": "Text",
                 "audio": "Audio", "archive": "Archive", "installer": "Installer"][record.kind.rawValue] ?? "Contents") {
            VStack(alignment: .leading, spacing: 10) {
                facts {
                    kv("Title", c.title)
                    kv("Author", c.author ?? c.artist)
                    kv("Album", c.album)
                    kv("Made with", c.app)
                    kv(record.kind == .presentation ? "Slides" : "Pages", c.pages.map(String.init))
                    kv("Words", c.words.map { $0.formatted() })
                    kv("Inside", c.entries.map(\.fileCountText))
                    kv("Scanned", c.scanned == true ? "Yes — text read by Apple Vision" : nil)
                    kv("Locked", c.encrypted == true ? "Password protected" : nil)
                    kv("Newer version", record.newerVersion.map { ($0 as NSString).lastPathComponent })
                }
                if let e = c.excerpt, !e.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(e).font(.system(size: Theme.sz(12), design: record.kind == .text ? .monospaced : .serif)).foregroundStyle(.secondary)
                            .lineLimit(expandExcerpt ? nil : 8).textSelection(.enabled)
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                        if e.count > 240 {
                            Button(expandExcerpt ? "Show less" : "Show more") { expandExcerpt.toggle() }
                                .buttonStyle(.link).font(.system(size: Theme.sz(11.5)))
                        }
                    }
                }
                if let names = c.entryNames, !names.isEmpty {
                    Text(names.joined(separator: "\n")).font(.system(size: Theme.sz(11.5), design: .monospaced)).foregroundStyle(.secondary).lineLimit(8)
                }
            }
        }
    }

    private var notAnalysed: some View {
        FlowLayout(spacing: 10) {
            Text(record.kind.aiReadable ? "The AI hasn't looked at this one yet." : "Judged on this Mac. The AI doesn't read this kind of file.")
                .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if record.kind.aiReadable {
                Button("Check with AI") { jobs.analyze(store: store, paths: [record.path]) }
                    .scaledButton()
                    .disabled(jobs.running || offline || record.missing == true)
            }
        }
    }

    private func decision(_ d: DecisionSummary) -> some View {
        section("How the AI decided") {
            VStack(alignment: .leading, spacing: 8) {
                ProbBar(label: "Worth keeping", value: d.keep, color: Theme.leaf)
                ProbBar(label: record.kind.isVisualMedia ? "Forwarded, not your own" : "Forwarded, ad or spam", value: d.forwarded, color: Theme.brick)
                if record.kind.isVisualMedia { ProbBar(label: "People in it", value: d.peoplePresent, color: Theme.indigo) }
                if let p = d.personal { ProbBar(label: "Personal to your family", value: p, color: Theme.indigo) }
                if let o = d.outdated, o > 0.2 { ProbBar(label: "Out of date", value: o, color: .secondary) }
                if let q = d.quality { ProbBar(label: "Quality: \(qualityWord(q))", value: q / 4, color: Theme.marigold) }
                if (d.screenshot ?? 0) > 0.2 { ProbBar(label: "Screenshot", value: d.screenshot, color: .secondary) }
                if (d.importantDocument ?? 0) > 0.2 { ProbBar(label: "Important document", value: d.importantDocument, color: Theme.slate) }
                if (d.accidental ?? 0) > 0.2 { ProbBar(label: "Taken by accident", value: d.accidental, color: .secondary) }
                if let c = d.category {
                    HStack { Text("Category").foregroundStyle(.secondary); Spacer(); Text(c.prettyCategory) }
                        .font(.system(size: Theme.sz(12.5))).padding(.top, 2)
                }
                if let errs = record.ai?.errors, !errs.isEmpty {
                    Text(errs.joined(separator: "\n")).font(.system(size: Theme.sz(11.5))).foregroundStyle(Theme.marigold)
                }
            }
        }
    }

    // MARK: on-device

    @ViewBuilder private var onDevice: some View {
        let h = record.heuristics
        let wa = h?.whatsapp, ss = h?.screenshot
        if (wa?.score ?? 0) >= 0.3 || (ss?.score ?? 0) >= 0.3 || record.nearDuplicateGroup != nil || record.exactDuplicateOf != nil {
            section("Checked on this Mac") {
                VStack(alignment: .leading, spacing: 8) {
                    if let wa, wa.score >= 0.3 {
                        evidence("message.fill", Theme.whatsapp, "Looks like a WhatsApp file (\(Int(wa.score * 100))%)", wa.reasons)
                    }
                    if let ss, ss.score >= 0.3 {
                        evidence("iphone", .secondary, "Looks like a screenshot (\(Int(ss.score * 100))%)", ss.reasons)
                    }
                    if let dup = record.exactDuplicateOf {
                        HStack(spacing: 8) {
                            Image(systemName: "square.on.square").foregroundStyle(Theme.mauve).frame(width: 16)
                            Text("Exact copy of").fixedSize()
                            Button { store.selection = [dup] } label: {
                                Text((dup as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                            }
                            .buttonStyle(.link).help(dup)
                        }
                    }
                    if let g = record.nearDuplicateGroup {
                        HStack(spacing: 8) {
                            Image(systemName: "square.stack.fill").foregroundStyle(Theme.mauve).frame(width: 16)
                            Text("One of several similar shots")
                            Button("Compare") { store.comparison = ComparisonRequest(paths: [record.path], group: g) }.buttonStyle(.link)
                        }
                    }
                }
                .font(.system(size: Theme.sz(12.5)))
            }
        }
    }

    private func evidence(_ icon: String, _ color: Color, _ title: String, _ reasons: [String]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                ForEach(reasons, id: \.self) { Text($0).foregroundStyle(.secondary).font(.system(size: Theme.sz(11.5))) }
            }
        }
    }

    // MARK: location

    @ViewBuilder private var location: some View {
        if let g = record.gps {
            section("Location") {
                VStack(alignment: .leading, spacing: 8) {
                    let c = CLLocationCoordinate2D(latitude: g.latitude, longitude: g.longitude)
                    Map(initialPosition: .region(MKCoordinateRegion(center: c, latitudinalMeters: 1200, longitudinalMeters: 1200))) {
                        Marker(record.place?.name ?? "Photo", coordinate: c).tint(Theme.indigo)
                    }
                    .frame(height: 160).clipShape(RoundedRectangle(cornerRadius: 8))
                    FlowLayout(spacing: 8) {
                        Text(String(format: "%.5f, %.5f", g.latitude, g.longitude)).font(Theme.data).textSelection(.enabled)
                        Text("from \(g.source == "takeout" ? "Google Photos" : g.source.uppercased())").font(.system(size: Theme.sz(11))).foregroundStyle(.tertiary)
                        Button("Open in Maps") {
                            NSWorkspace.shared.open(URL(string: "http://maps.apple.com/?ll=\(g.latitude),\(g.longitude)&q=Photo")!)
                        }.buttonStyle(.link).font(.system(size: Theme.sz(12)))
                    }
                }
            }
        }
    }

    // MARK: file

    private var file: some View {
        section(record.kind.isVisualMedia ? "File and camera" : "File") {
            VStack(alignment: .leading, spacing: 10) {
                facts {
                    kv("Name", record.filename)
                    kv("Folder", (record.folder as NSString).abbreviatingWithTildeInPath)
                    kv("Size", ByteCountFormatter.string(fromByteCount: record.sizeBytes, countStyle: .file)
                        + (record.width.flatMap { w in record.height.map { ", \(w) × \($0)" } } ?? ""))
                    kv("Length", record.durationSeconds.map { Duration.seconds($0).formatted(.time(pattern: .minuteSecond)) })
                    kv("Camera", [record.camera.make, record.camera.model.map(OverviewData.cameraName)].compactMap { $0 }.joined(separator: " ").nilIfEmpty)
                    kv("Lens", record.camera.lens)
                    kv("Exposure", exposure)
                    kv("Faces", record.vision.faceCount > 0 ? "\(record.vision.faceCount)" : nil)
                    kv("Apple sees", record.vision.labels.prefix(5).map { $0.label.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ").nilIfEmpty)
                    kv("Date from", record.bestDateSource.map { ["exif": "Camera", "takeout": "Google Photos", "quicktime": "Video metadata",
                                                                  "filename": "File name", "file": "File date", "document": "The document", "folder": "Its newest file"][$0] ?? $0 })
                }
                if !record.vision.text.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.vision.text).font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                            .lineLimit(expandOCR ? nil : 6).textSelection(.enabled)
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                        if record.vision.text.count > 220 {
                            Button(expandOCR ? "Show less" : "Show more") { expandOCR.toggle() }
                                .buttonStyle(.link).font(.system(size: Theme.sz(11.5)))
                        }
                    }
                }
                let unavailable = offline || record.missing == true
                FlowLayout(spacing: 8) {
                    Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: record.path)) }.disabled(unavailable)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)]) }.disabled(unavailable)
                    SafeShareButton(paths: [record.path]).disabled(unavailable)
                    if record.ai != nil, record.kind.aiReadable && !store.config.localOnly && !simple {
                        Button("Check again") { jobs.analyze(store: store, paths: [record.path]) }.disabled(jobs.running || unavailable)
                    }
                }
                .scaledButton()
            }
        }
    }

    @ViewBuilder private var provenance: some View {
        if let ai = record.ai {
            Text("Analysed \(ai.analyzedAt.formatted(date: .abbreviated, time: .shortened)) with \(ai.provenance.map { ($0.components(separatedBy: ": ").last ?? $0).friendlyModel }.joined(separator: " and ")), \(ai.tokens.formatted()) tokens.")
                .font(.system(size: Theme.sz(11))).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: helpers

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Text(title).font(.system(size: Theme.sz(13), weight: .semibold))
            content()
        }
    }

    @ViewBuilder private func facts<C: View>(@ViewBuilder _ rows: () -> C) -> some View {
        Group {
            if Theme.scale >= 1.5 {
                VStack(alignment: .leading, spacing: 8) { rows() }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) { rows() }
            }
        }
        .font(.system(size: Theme.sz(12.5)))
    }

    @ViewBuilder private func kv(_ k: String, _ v: String?) -> some View {
        if let v, !v.isEmpty {
            if Theme.scale >= 1.5 {
                VStack(alignment: .leading, spacing: 2) {
                    Text(k).foregroundStyle(.secondary)
                    Text(v).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                GridRow(alignment: .firstTextBaseline) {
                    Text(k).foregroundStyle(.secondary).gridColumnAlignment(.leading).frame(width: Theme.sz(92), alignment: .leading)
                    Text(v).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var exposure: String? {
        var p: [String] = []
        if let f = record.camera.fNumber { p.append(String(format: "f/%.1f", f)) }
        if let e = record.camera.exposureTime, e > 0, e.isFinite {
            if e < 1 {
                let denom = (1 / e).rounded()
                p.append(denom <= 1_000_000 ? "1/\(Int(denom)) s" : String(format: "%.6f s", e))
            } else {
                p.append(String(format: "%.1f s", e))
            }
        }
        if let i = record.camera.iso { p.append("ISO \(i)") }
        if let fl = record.camera.focalLength { p.append(String(format: "%.0f mm", fl)) }
        return p.isEmpty ? nil : p.joined(separator: ", ")
    }

    private func qualityWord(_ q: Double) -> String { ["unusable", "poor", "acceptable", "good", "excellent"][min(4, max(0, Int(q.rounded())))] }

    /// Preserves intentional casing like "McDonald" or "O'Brien"; only capitalizes all-lowercase names.
    static func displayName(_ s: String) -> String {
        s == s.lowercased() ? s.capitalized : s
    }
}

// MARK: people

struct PeopleSection: View {
    @Environment(LibraryStore.self) private var store
    let record: MediaRecord
    let image: NSImage?
    @State private var faces: [Database.FaceRow] = []

    var body: some View {
        let faceNames = Set(faces.compactMap { $0.status == "rejected" ? nil : $0.person?.lowercased() })
        let photoOnly = record.people.filter { !faceNames.contains($0.lowercased()) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("People").font(Theme.caption(15))
                Spacer()
                if store.rechecking { ProgressView().controlSize(.mini).help("Updating suggestions") }
            }
            if faces.isEmpty && photoOnly.isEmpty {
                Text("No faces found.").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
            }
            if !faces.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(faces) { f in FaceChip(face: f, image: image) }
                    }
                    .padding(.vertical, 2)
                }
            }
            if !photoOnly.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(photoOnly, id: \.self) { n in
                        Label(RecordDetail.displayName(n), systemImage: store.isProtected(person: n) ? "lock.fill" : "person.fill")
                            .font(.system(size: Theme.sz(11.5))).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .help("Named by Google Photos for this photo")
                    }
                }
            }
        }
        .task(id: "\(record.sha256)-\(store.revision)") {
            faces = await store.reader.faces(sha: record.sha256)
        }
    }
}

/// One face: a round crop, and its name, suggestion or a "Who is this?" control.
struct FaceChip: View {
    @Environment(LibraryStore.self) private var store
    let face: Database.FaceRow
    let image: NSImage?
    @State private var naming = false
    @State private var draft = ""

    private var crop: NSImage? {
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let W = Double(cg.width), H = Double(cg.height), b = face.info
        let side = max(b.w * W, b.h * H) * 1.5
        let rect = CGRect(x: (b.x + b.w / 2) * W - side / 2, y: (b.y + b.h / 2) * H - side / 2, width: side, height: side)
            .intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard let c = cg.cropping(to: rect) else { return nil }
        return NSImage(cgImage: c, size: NSSize(width: c.width, height: c.height))
    }

    var body: some View {
        let named = face.status != "rejected" ? face.person : nil
        let isSuggestion = face.status == "suggested"
        let prot = named.map { store.isProtected(person: $0) } ?? false
        VStack(spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let crop { Image(nsImage: crop).resizable().scaledToFill() }
                    else { Image(systemName: "person.fill").font(.system(size: Theme.sz(22))).foregroundStyle(.tertiary) }
                }
                .frame(width: min(84, Theme.sz(58)), height: min(84, Theme.sz(58)))
                .background(Color.primary.opacity(0.06))
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(isSuggestion ? Theme.marigold : (prot ? Theme.indigo : .clear),
                                               style: StrokeStyle(lineWidth: 2, dash: isSuggestion ? [3, 2] : [])))
                if prot {
                    Image(systemName: "lock.fill").font(.system(size: Theme.sz(8), weight: .bold)).foregroundStyle(.white)
                        .frame(width: Theme.sz(16), height: Theme.sz(16)).solidBackground(Theme.indigo, in: Circle())
                }
            }
            if let named, isSuggestion {
                let shown = RecordDetail.displayName(named)
                Text("\(shown)?").font(.system(size: Theme.sz(11.5), weight: .medium)).lineLimit(1)
                HStack(spacing: 4) {
                    Button { store.nameFace(face.id, as: named) } label: { Image(systemName: "checkmark").frame(width: 22, height: 22).contentShape(Rectangle()) }
                        .help("Yes, this is \(shown)").accessibilityLabel("Confirm \(shown)")
                    Button { store.rejectFace(face.id) } label: { Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle()) }
                        .help("No, not \(shown)").accessibilityLabel("Reject \(shown)")
                }
                .buttonStyle(.borderless).controlSize(.small)
            } else if let named {
                let shown = RecordDetail.displayName(named)
                Text(shown).font(.system(size: Theme.sz(11.5), weight: .semibold)).lineLimit(2)
                    .multilineTextAlignment(.center)
                    .help(face.status == "takeout" ? "Named by Google Photos" : "You named this face")
                    .contextMenu {
                        Button("Rename…") { draft = named; naming = true }
                        Button("Not \(shown)") { store.rejectFace(face.id) }
                        Button(prot ? "Stop Protecting \(shown)" : "Protect \(shown) (Family)") {
                            store.setProtected(!prot, person: named)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(prot ? "\(shown), protected" : shown)
                    .accessibilityAction(named: "Rename") { draft = named; naming = true }
                    .accessibilityAction(named: "Not \(shown)") { store.rejectFace(face.id) }
                    .accessibilityAction(named: prot ? "Stop Protecting \(shown)" : "Protect \(shown)") {
                        store.setProtected(!prot, person: named)
                    }
            } else {
                Button("Who's this?") { draft = ""; naming = true }
                    .buttonStyle(.link).font(.system(size: Theme.sz(11)))
            }
        }
        .frame(width: min(136, Theme.sz(74)))
        .popover(isPresented: $naming, arrowEdge: .bottom) { namePopover.textSizeRoot() }
    }

    private var namePopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who is this?").font(Theme.caption(15))
            TextField("Name", text: $draft).textFieldStyle(.roundedBorder).frame(minWidth: 220, maxWidth: 320)
                .onSubmit(save)
            let matches = store.knownNames.filter { draft.isEmpty || $0.lowercased().hasPrefix(draft.lowercased()) }.prefix(8)
            if !matches.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Array(matches), id: \.self) { n in
                        Button(RecordDetail.displayName(n)) { draft = n; save() }
                    }
                }
                .frame(minWidth: 220, maxWidth: 320, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Cancel") { naming = false }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
    }

    private func save() {
        let n = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        naming = false
        store.nameFace(face.id, as: n)
    }
}

// MARK: tags

struct TagsSection: View {
    @Environment(LibraryStore.self) private var store
    let record: MediaRecord
    @State private var draft = ""

    var body: some View {
        let tags = record.userTags ?? []
        let protectedTags = store.config.protection.tags
        let quick = protectedTags.filter { t in !tags.contains { $0.lowercased() == t.lowercased() } }
        VStack(alignment: .leading, spacing: 8) {
            Text("Your tags").font(Theme.caption(15))
            FlowLayout(spacing: 6) {
                ForEach(tags, id: \.self) { t in
                    let prot = protectedTags.contains { $0.lowercased() == t.lowercased() }
                    HStack(spacing: 4) {
                        if prot { Image(systemName: "lock.fill").font(.system(size: Theme.sz(8))) }
                        Text("#\(t)")
                        Button { store.setTag(t, on: false, for: [record.path]) } label: {
                            Image(systemName: "xmark").font(.system(size: Theme.sz(8), weight: .bold))
                                .frame(width: Theme.sz(16), height: Theme.sz(16)).contentShape(Rectangle())
                        }
                            .buttonStyle(.plain).help("Remove tag \(t)")
                            .accessibilityLabel("Remove tag \(t)")
                    }
                    .font(.system(size: Theme.sz(11.5), weight: .medium))
                    .foregroundStyle(prot ? .white : .primary)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(prot ? AnyShapeStyle(Theme.indigoFill) : AnyShapeStyle(Color.primary.opacity(0.07)), in: Capsule())
                }
                ForEach(quick, id: \.self) { t in
                    Button { store.setTag(t, on: true, for: [record.path]) } label: { Label(t, systemImage: "plus") }
                        .scaledButton(11.5).controlSize(.small)
                        .help("Tag #\(t). Protected tags stop Keepwise marking it for cleanup or moving it without asking.")
                }
            }
            TextField("Add a tag", text: $draft).textFieldStyle(.roundedBorder).controlSize(.small)
                .onSubmit { store.setTag(draft, on: true, for: [record.path]); draft = "" }
        }
    }
}

struct InspectorLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            configuration.icon.frame(width: 14).foregroundStyle(.tertiary)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Four large verdict buttons; the current one is filled with its accessible solid colour.
struct VerdictControl: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let current: Verdict?
    let set: (Verdict) -> Void
    var body: some View {
        EvenRows(spacing: 6) {
            ForEach([Verdict.keep, .review, .junk, .document], id: \.self) { v in
                let on = current == v
                Button { withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { set(v) } } label: {
                    VStack(spacing: 3) {
                        Image(systemName: v.symbol).font(.system(size: Theme.sz(13), weight: .semibold))
                        Text(v.displayName).font(.system(size: Theme.sz(11.5), weight: .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 4).frame(maxWidth: .infinity).padding(.vertical, 8)
                    .foregroundStyle(on ? Color.white : v.color)
                    .background(on ? AnyShapeStyle(v.buttonFill) : AnyShapeStyle(v.color.opacity(0.12)), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Mark as \(v.displayName)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

struct ProbBar: View {
    let label: String
    let value: Double?
    let color: Color
    var body: some View {
        if let v = value {
            let pct = Int((v * 100).rounded())
            Group {
                if Theme.scale >= 1.5 {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(label).font(.system(size: Theme.sz(12))).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Text("\(pct)%").font(Theme.data).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        }
                        bar(v)
                    }
                } else {
                    HStack(spacing: 10) {
                        Text(label).font(.system(size: Theme.sz(12))).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            .frame(width: Theme.sz(130), alignment: .leading)
                        bar(v)
                        Text("\(pct)%").font(Theme.data).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                            .frame(minWidth: Theme.sz(34), alignment: .trailing)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
            .accessibilityValue("\(pct) percent")
        }
    }

    private func bar(_ v: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(color).frame(width: max(3, geo.size.width * min(1, v)))
            }
        }
        .frame(height: 5)
    }
}

private extension MediaRecord {
    /// What went wrong while reading the file, in words that help.
    var plainErrors: [String] {
        var out: [String] = []
        for e in errors {
            let text = if e.hasPrefix("could not decode image") { "The picture can't be opened. It may be damaged." }
                else if e.hasPrefix("could not read a video frame") { "The video can't be opened. It may be damaged." }
                else if e.hasPrefix("could not read audio") { "The recording can't be played. It may be damaged." }
                else if e.hasPrefix("unreadable:") { "macOS didn't let Keepwise read it:" + e.dropFirst("unreadable:".count) }
                else if e.hasPrefix("vision:") { "Some of the checks on this Mac didn't finish." }
                else { e.prefix(1).uppercased() + e.dropFirst() }
            if !out.contains(text) { out.append(text) }
        }
        return out
    }
}

/// A video or recording with its controls, or a plain explanation when macOS has no way to play it (MKV, WMV, some AVI).
struct MediaPane: View {
    let url: URL
    @State private var playable = true

    var body: some View {
        Group {
            if playable {
                PlayerView(url: url)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "play.slash").font(.system(size: Theme.sz(34), weight: .light)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("macOS can’t play this \(url.pathExtension.uppercased()) file").font(Theme.caption(15))
                    Text("Another app, such as VLC or IINA, may be able to.")
                        .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                    Button("Open in Another App") { NSWorkspace.shared.open(url) }.scaledButton()
                }
                .multilineTextAlignment(.center).padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: url) {
            playable = true
            // Only a clear "no" counts: a slow or sleeping drive keeps the player.
            if let answer = try? await AVURLAsset(url: url).load(.isPlayable) { playable = answer }
            else if ["mkv", "wmv", "flv", "webm", "ogv", "ogg"].contains(url.pathExtension.lowercased()) { playable = false }
        }
    }
}

/// AVKit's player view (inline controls). Wrapping AVPlayerView directly is more reliable than SwiftUI's VideoPlayer
/// in a SwiftPM-built app, and stops playback when the selection changes.
struct PlayerView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> AVPlayerView {
        let v = KeepwisePlayerView()
        v.controlsStyle = .inline
        v.videoGravity = .resizeAspect
        v.showsFullScreenToggleButton = true
        v.player = AVPlayer(url: url)
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {
        if (v.player?.currentItem?.asset as? AVURLAsset)?.url != url { v.player?.pause(); v.player = AVPlayer(url: url) }
    }
    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) { v.player?.pause(); v.player = nil }
}

/// AVKit gives the keyboard to its own controls, where J, K and L rewind, pause and play. Those letters are Keep and
/// Mark for Cleanup here, so letters and arrows go to Keepwise; Space still plays and pauses.
private final class KeepwisePlayerView: AVPlayerView {
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.letGo(before: event) }
            return event
        }
    }

    private func letGo(before event: NSEvent) {
        guard let window, event.window === window, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
              let key = event.charactersIgnoringModifiers?.unicodeScalars.first,
              CharacterSet.letters.contains(key) || (0xF700...0xF703).contains(key.value),   // the four arrow keys
              let focused = window.firstResponder as? NSView, focused.isDescendant(of: self) else { return }
        window.makeFirstResponder(nil)
    }
}

/// Interactive single-page PDF viewer with Prev/Next page buttons for multi-page documents.
struct PDFPreviewView: View {
    let url: URL
    @State private var pageIndex = 0
    @State private var pageCount = 0

    var body: some View {
        VStack(spacing: 0) {
            PDFKitView(url: url, pageIndex: $pageIndex, pageCount: $pageCount)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if pageCount > 1 {
                HStack(spacing: 12) {
                    Button { pageIndex = max(0, pageIndex - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(pageIndex <= 0).accessibilityLabel("Previous page")
                    Text("Page \(pageIndex + 1) of \(pageCount)").font(Theme.data).foregroundStyle(.secondary)
                    Button { pageIndex = min(pageCount - 1, pageIndex + 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(pageIndex >= pageCount - 1).accessibilityLabel("Next page")
                }
                .controlSize(.small)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
    }
}

private struct PDFKitView: NSViewRepresentable {
    let url: URL
    @Binding var pageIndex: Int
    @Binding var pageCount: Int

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePage
        v.displaysPageBreaks = false
        v.backgroundColor = .clear
        load(into: v)
        return v
    }

    func updateNSView(_ v: PDFView, context: Context) {
        if v.document?.documentURL != url {
            load(into: v)
        } else if let doc = v.document, pageIndex >= 0, pageIndex < doc.pageCount,
                  let target = doc.page(at: pageIndex), v.currentPage !== target {
            v.go(to: target)
        }
    }

    private func load(into v: PDFView) {
        let doc = PDFDocument(url: url)
        v.document = doc
        let count = doc?.pageCount ?? 0
        DispatchQueue.main.async {
            pageCount = count
            pageIndex = 0
        }
    }
}

/// Small capsule badge (document class, folder type, private).
struct Badge: View {
    let text: String
    let symbol: String
    let color: Color
    var body: some View {
        Label(text, systemImage: symbol)
            .font(.system(size: Theme.sz(11), weight: .semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.13), in: Capsule())
    }
}

/// "Why": the time / usefulness scores behind a verdict, compactly.
struct WhyBlock: View {
    let scores: FileScores
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Why").font(Theme.caption(15))
                if let k = scores.keep {
                    Text("\(Int((k * 100).rounded()))% worth keeping").font(.system(size: Theme.sz(12), weight: .semibold))
                        .foregroundStyle(k >= 0.5 ? Theme.leaf : (k < 0.2 ? Theme.brick : Theme.marigold))
                }
                Spacer()
            }
            VStack(spacing: 5) {
                ProbBar(label: "Relevant now", value: scores.relevance, color: Theme.indigo)
                ProbBar(label: "How much it's used", value: scores.use, color: Theme.slate)
                ProbBar(label: "Lasting value", value: scores.value, color: Theme.leaf)
                ProbBar(label: "Importance", value: scores.importance, color: Theme.mauve)
                if let e = scores.expiry, e > 0.05 { ProbBar(label: "Past its date", value: e, color: Theme.marigold) }
                if let j = scores.junk, j > 0.05 { ProbBar(label: "Suggested for cleanup", value: j, color: Theme.brick) }
            }
            if let reasons = scores.reasons, !reasons.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(reasons, id: \.self) { r in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Circle().fill(Color.secondary.opacity(0.5)).frame(width: 4, height: 4).offset(y: -2)
                            Text(r).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Where a file came from and how it's been used (Spotlight / quarantine / Finder).
struct OriginBlock: View {
    let origin: FileOrigin
    var body: some View {
        let lines = self.lines
        if !lines.isEmpty || !(origin.finderTags ?? []).isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                Text("Where it came from").font(.system(size: Theme.sz(13), weight: .semibold))
                ForEach(lines, id: \.1) { icon, text in
                    Label(text, systemImage: icon).font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
                        .labelStyle(InspectorLabelStyle()).textSelection(.enabled)
                }
                if let tags = origin.finderTags, !tags.isEmpty {
                    FlowLayout(spacing: 5) { ForEach(tags, id: \.self) { Tag(text: $0, color: Theme.slate) } }
                }
            }
        }
    }

    private var lines: [(String, String)] {
        var out: [(String, String)] = []
        let host = origin.whereFrom?.compactMap { URL(string: $0)?.host() }.first?.replacingOccurrences(of: "www.", with: "")
        if host != nil || origin.quarantineAgent != nil || origin.downloaded != nil {
            var s = "Downloaded"
            if let host { s += " from \(host)" }
            if let a = origin.quarantineAgent { s += " via \(a)" }
            if let d = origin.downloaded { s += " on \(d.formatted(date: .abbreviated, time: .omitted))" }
            out.append(("arrow.down.circle", s))
        }
        if let n = origin.useCount, n > 0 {
            var s = "Opened \(n.formatted()) \(n == 1 ? "time" : "times")"
            if let l = origin.lastUsed { s += ", last \(l.formatted(.relative(presentation: .named)))" }
            out.append(("hand.point.up.left", s))
        } else if let l = origin.lastUsed {
            out.append(("hand.point.up.left", "Last opened \(l.formatted(.relative(presentation: .named)))"))
        }
        if let c = origin.created { out.append(("plus.circle", "Created \(c.formatted(date: .abbreviated, time: .omitted))")) }
        return out
    }
}
