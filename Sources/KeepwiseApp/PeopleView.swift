import SwiftUI
import KeepwiseCore

/// Who matters to the core family: a closeness map for any person, cards by tier, and unnamed faces to name.
struct PeopleView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focus: Int64?
    @State private var showHidden = false

    private var visible: [Person] {
        store.persons.filter { !$0.hidden && $0.photoCount > 0 }
            .sorted { ($0.tier.rank, -$0.score) < ($1.tier.rank, -$1.score) }
    }
    private var hiddenPeople: [Person] {
        store.persons.filter { $0.hidden }.sorted { $0.photoCount > $1.photoCount }
    }
    private var core: [Person] { visible.filter(\.core) }
    private var focused: Person? {
        if let focus, let p = store.persons.first(where: { $0.id == focus }) { return p }
        return core.first ?? visible.first
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header.id("top")
                if visible.isEmpty && hiddenPeople.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "person.2.crop.square.stack")
                            .font(.system(size: Theme.sz(44), weight: .light)).foregroundStyle(Theme.indigo)
                        let ready = FaceEmbedder.anyInstalled, withFaces = store.counts[.people] ?? 0
                        Text(ready ? "No people yet" : "Keepwise can't tell people apart yet").font(Theme.caption(20, weight: .bold))
                        Text(ready ? "Add a folder with photos of people, and Keepwise groups each person's photos here, privately on this Mac."
                             : "Finding faces works, but recognising the same person again needs a face model, and this copy of Keepwise came without one.")
                            .font(.system(size: Theme.sz(13))).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).frame(maxWidth: Theme.sz(420))
                        if !ready {
                            HStack(spacing: 12) {
                                if withFaces > 0 { Button("Show \(withFaces.fileCountText) with People") { store.filter = .people }.scaledButton() }
                                Link("How to Add a Face Model ↗", destination: URL(string: "https://github.com/Divyansh-C13/keepwise#face-recognition-models-optional")!)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 60)
                } else {
                    coreStrip
                    if let f = focused {
                        let detailWidth = min(460, Theme.sz(280))
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 18) {
                                map(f).frame(minWidth: 380, idealWidth: 520, maxWidth: .infinity)
                                PersonDetail(person: f).frame(width: detailWidth)
                            }
                            VStack(alignment: .leading, spacing: 18) {
                                PersonDetail(person: f).frame(maxWidth: .infinity)
                                map(f)
                            }
                        }
                    }
                    ForEach(Tier.allCases.filter { $0 != .core }, id: \.self) { tier in
                        let named = visible.filter { $0.tier == tier && $0.isNamed }
                        let unnamed = visible.filter { $0.tier == tier && !$0.isNamed && $0.photoCount >= 2 }
                        if !(named + unnamed).isEmpty {
                            TierSection(tier: tier, people: named + unnamed, focus: $focus)
                        }
                    }
                    if !hiddenPeople.isEmpty {
                        DisclosureGroup("Hidden people (\(hiddenPeople.count))", isExpanded: $showHidden) {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.sz(120)), spacing: 12)], alignment: .leading, spacing: 12) {
                                ForEach(hiddenPeople) { p in
                                    VStack(spacing: 6) {
                                        Button { focus = p.id } label: {
                                            PersonCard(person: p, selected: focus == p.id)
                                        }
                                        .buttonStyle(.plain)
                                        Button("Unhide") { store.updatePerson(p.id) { $0.hidden = false } }
                                    }
                                }
                            }
                            .padding(.top, 8)
                        }
                        .font(.system(size: Theme.sz(13), weight: .semibold))
                        .padding(.top, 8)
                    }
                }
            }
            .padding(24)
        }
        .background(Theme.lightbox)
        .onChange(of: focus) { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { proxy.scrollTo("top", anchor: .top) } }
        }
    }

    private func map(_ f: Person) -> some View {
        ClosenessMap(center: f, focus: $focus)
            .frame(minHeight: 480, idealHeight: 520)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.hairline))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("People").font(.system(size: Theme.sz(26), weight: .semibold, design: .serif))
            if FaceEmbedder.anyInstalled { Text("Groups reflect how often people appear together in photos. Choose a person to change their name or protect their photos, even if they appear rarely.")
                .font(.system(size: Theme.sz(13))).foregroundStyle(.secondary).frame(maxWidth: 640, alignment: .leading) }
        }
    }

    private var coreStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(core) { p in
                    Button { focus = p.id } label: {
                        VStack(spacing: 6) {
                            FaceAvatar(faceId: p.bestFaceId, size: 64)
                                .overlay(Circle().strokeBorder(focused?.id == p.id ? Theme.indigo : .clear, lineWidth: 3).padding(-4))
                            Text(p.displayName).font(.system(size: Theme.sz(12), weight: .medium)).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Edit Name…") { store.editingPersonId = p.id } }
                }
                Menu {
                    let candidates = visible.filter { $0.isNamed && !$0.core }
                    if candidates.isEmpty { Text("Name some people first") }
                    ForEach(candidates) { p in
                        Button(p.displayName) { store.updatePerson(p.id) { $0.core = true } }
                    }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "plus").font(.system(size: Theme.sz(20), weight: .medium)).foregroundStyle(Theme.indigo)
                            .frame(width: 64, height: 64)
                            .background(Circle().strokeBorder(Theme.indigo.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                        Text(core.isEmpty ? "Choose core family" : "Add").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                    }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                if core.isEmpty {
                    Text("Pick the people at the heart of your library — you, parents, siblings, partner, children. Everyone else is scored by how often they appear with them.")
                        .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading)
                }
                if store.rechecking {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Updating…").font(.system(size: Theme.sz(11))).foregroundStyle(.secondary)
                    }
                    .padding(.leading, 8)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

// MARK: - closeness map

/// One person in the middle, the people they appear with around them: nearer and thicker = closer.
struct ClosenessMap: View {
    @Environment(LibraryStore.self) private var store
    let center: Person
    @Binding var focus: Int64?

    private struct Node: Identifiable { let person: Person; let edge: PersonEdge; var id: Int64 { person.id } }

    private var nodes: [Node] {
        let byId = Dictionary(uniqueKeysWithValues: store.persons.map { ($0.id, $0) })
        return store.edges.filter { $0.a == center.id || $0.b == center.id }
            .compactMap { e in byId[e.other(center.id)].flatMap { $0.hidden ? nil : Node(person: $0, edge: e) } }
            .sorted { $0.edge.weight > $1.edge.weight }
            .prefix(16).map { $0 }
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let mid = CGPoint(x: size.width / 2, y: size.height / 2 + 6)
            let ns = nodes
            let maxW = ns.map(\.edge.weight).max() ?? 1
            let half = min(size.width, size.height) / 2
            // Two rings: the strongest ties close in, the rest further out, evenly spaced so nothing overlaps.
            let inner = min(6, ns.count), outer = ns.count - inner
            let positions: [Int64: CGPoint] = Dictionary(uniqueKeysWithValues: ns.enumerated().map { i, n in
                let ring = i < inner ? 0 : 1
                let k = ring == 0 ? i : i - inner, count = ring == 0 ? inner : outer
                let angle = -Double.pi / 2 + (Double(k) + (ring == 0 ? 0 : 0.5)) * 2 * .pi / Double(max(count, 1))
                let r = half * (ring == 0 ? 0.54 : 0.86) - (ring == 0 ? half * 0.06 * sqrt(n.edge.weight / maxW) : 0)
                // Keep it inside the frame when the panel is wide but short.
                let x = mid.x + r * cos(angle) * (size.width > size.height ? min(1.35, size.width / size.height) : 1)
                return (n.id, CGPoint(x: x, y: mid.y + r * sin(angle)))
            })
            ZStack {
                Canvas { ctx, _ in
                    for n in ns {
                        guard let p = positions[n.id] else { continue }
                        var path = Path(); path.move(to: mid); path.addLine(to: p)
                        ctx.stroke(path, with: .color(n.person.tier.tint.opacity(0.55)),
                                   style: StrokeStyle(lineWidth: 1 + 6 * n.edge.weight / maxW, lineCap: .round,
                                                      dash: n.edge.beside > 0 ? [] : [4, 4]))
                    }
                }
                .accessibilityHidden(true)
                ForEach(ns) { n in
                    let side = 34 + 18 * sqrt(n.edge.weight / maxW)
                    let personName = n.person.isNamed ? n.person.displayName : "Unnamed person"
                    let photoWord = n.edge.photos == 1 ? "photo" : "photos"
                    let accessLabel = "\(personName), \(n.person.tier.title), together in \(n.edge.photos) \(photoWord)"
                        + (n.edge.beside > 0 ? ", beside each other in \(n.edge.beside)" : "")
                    Button { focus = n.id } label: {
                        VStack(spacing: 3) {
                            FaceAvatar(faceId: n.person.bestFaceId, size: side)
                                .overlay(Circle().strokeBorder(n.person.tier.tint, lineWidth: 2))
                            Text(n.person.isNamed ? n.person.displayName : "?")
                                .font(.system(size: Theme.sz(10.5), weight: n.person.isNamed ? .medium : .regular)).lineLimit(1)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.regularMaterial, in: Capsule())
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(accessLabel)
                    .accessibilityHint("Focus closeness map on \(personName)")
                    .help("\(personName) — together in \(n.edge.photos) \(photoWord), beside each other in \(n.edge.beside)")
                    .position(positions[n.id] ?? mid)
                }
                VStack(spacing: 4) {
                    FaceAvatar(faceId: center.bestFaceId, size: 82)
                        .overlay(Circle().strokeBorder(center.tier.tint, lineWidth: 3))
                        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    Text(center.displayName).font(.system(size: Theme.sz(13), weight: .semibold))
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(center.isNamed ? center.displayName : "Unnamed person"), \(center.tier.title), center of closeness map")
                .position(mid)
                if ns.isEmpty {
                    Text("No shared photos yet").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).position(x: mid.x, y: mid.y + 80)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            FlowLayout(spacing: 12) {
                legend("Solid line: stood right beside", dashed: false)
                legend("Dashed: same photo, apart", dashed: true)
            }
            .padding(12)
        }
    }

    private func legend(_ text: String, dashed: Bool) -> some View {
        HStack(spacing: 5) {
            Path { p in p.move(to: CGPoint(x: 0, y: 4)); p.addLine(to: CGPoint(x: 18, y: 4)) }
                .stroke(Color.secondary, style: StrokeStyle(lineWidth: 2, dash: dashed ? [3, 3] : []))
                .frame(width: 18, height: 8)
            Text(text).font(.system(size: Theme.sz(10.5))).foregroundStyle(.secondary)
        }
    }
}

// MARK: - person detail

struct PersonDetail: View {
    @Environment(LibraryStore.self) private var store
    let person: Person
    @State private var sampleFaces: [Int64] = []
    @State private var mergeTarget: Person?

    var body: some View {
        let p = person
        let coreIds = Set(store.persons.filter(\.core).map(\.id))
        let coreEdges = store.edges.filter { e in (e.a == p.id && coreIds.contains(e.b)) || (e.b == p.id && coreIds.contains(e.a)) }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                FaceAvatar(faceId: p.bestFaceId, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(p.displayName).font(.system(size: Theme.sz(17), weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Button { store.editingPersonId = p.id } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless).help("Edit name and other names").accessibilityLabel("Edit name")
                    }
                    Label(p.tier.title, systemImage: p.tier.symbol).font(.system(size: Theme.sz(11.5), weight: .medium)).foregroundStyle(p.tier.tint)
                    if !p.aliases.isEmpty {
                        Text("also " + p.aliases.joined(separator: ", ")).font(.system(size: Theme.sz(11))).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            if !sampleFaces.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(sampleFaces, id: \.self) { fid in
                            FaceAvatar(faceId: fid, size: 38)
                        }
                    }
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                GridRow { Text("Photos").foregroundStyle(.secondary); Text("\(p.photoCount)").font(Theme.data) }
                if !p.core {
                    GridRow { Text("With core family").foregroundStyle(.secondary); Text("\(coreEdges.map(\.photos).reduce(0, +))").font(Theme.data) }
                    GridRow { Text("Right beside them").foregroundStyle(.secondary); Text("\(coreEdges.map(\.beside).reduce(0, +))").font(Theme.data) }
                }
            }
            .font(.system(size: Theme.sz(12)))

            Divider()
            Toggle("Core family", isOn: Binding(get: { p.core }, set: { v in store.updatePerson(p.id) { $0.core = v } }))
            Picker("Protect photos", selection: Binding(get: { p.policy }, set: { v in store.updatePerson(p.id) { $0.policy = v } })) {
                ForEach(PersonPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Text(policyNote).font(.system(size: Theme.sz(11))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            Divider()
            Button { store.editingPersonId = p.id } label: {
                Label(p.isNamed ? "Edit Name & Other Names…" : "Name This Person…", systemImage: "character.cursor.ibeam")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            ViewThatFits(in: .horizontal) {
                HStack {
                    Menu("Same person as…") {
                        ForEach(store.persons.filter { $0.isNamed && $0.id != p.id }.sorted { $0.displayName < $1.displayName }) { o in
                            Button(o.displayName) { mergeTarget = o }
                        }
                    }
                    .fixedSize()
                    Spacer()
                    Button(p.hidden ? "Unhide" : "Hide") { store.updatePerson(p.id) { $0.hidden.toggle() } }
                }
                FlowLayout(spacing: 8) {
                    Menu("Same person as…") {
                        ForEach(store.persons.filter { $0.isNamed && $0.id != p.id }.sorted { $0.displayName < $1.displayName }) { o in
                            Button(o.displayName) { mergeTarget = o }
                        }
                    }
                    .fixedSize()
                    Button(p.hidden ? "Unhide" : "Hide") { store.updatePerson(p.id) { $0.hidden.toggle() } }
                }
            }
            Button {
                if let n = p.name { store.filter = .person(n.lowercased()) }
                else { store.filter = .personCluster(p.id, p.displayName) }
            } label: {
                Label("Show \(p.photoCount) photos", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
            }
            .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.indigo)
        }
        .padding(16)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.hairline))
        .task(id: p.id) {
            sampleFaces = await store.reader.faceIds(person: p.id, limit: 8)
        }
        .confirmationDialog("Merge \(p.displayName) into \(mergeTarget?.displayName ?? "")?",
                            isPresented: Binding(get: { mergeTarget != nil }, set: { if !$0 { mergeTarget = nil } }),
                            presenting: mergeTarget) { target in
            Button("Merge into \(target.displayName)") {
                store.mergePerson(p.id, into: target.id)
                mergeTarget = nil
            }
            Button("Cancel", role: .cancel) { mergeTarget = nil }
        } message: { target in
            Text("All faces from \(p.displayName) will be combined under \(target.displayName). Any existing name is saved as an alias.")
        }
    }

    private var policyNote: String {
        switch person.policy {
        case .always:
            return "Their photos are never marked for cleanup or moved without asking."
        case .never:
            return "Their photos are judged on quality alone."
        case .auto:
            if !store.config.protection.protectImportant {
                return "Automatic family protection is turned off in Settings → People & Protection."
            }
            return store.isProtected(person: person.name ?? "") || person.tier == .core || person.tier == .close
                ? "Protected because they're \(person.tier == .core ? "core family" : "frequently photographed with your core family")."
                : "Not protected: \(person.tier.title.lowercased()). They'd be protected if frequently photographed with your core family."
        }
    }

}

// MARK: - tier cards

struct TierSection: View {
    @Environment(LibraryStore.self) private var store
    let tier: Tier
    let people: [Person]
    @Binding var focus: Int64?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Image(systemName: tier.symbol).foregroundStyle(tier.tint)
                    Text(tier.title).font(.system(size: Theme.sz(16), weight: .semibold))
                    Text("\(people.count)").font(Theme.data).foregroundStyle(.secondary)
                    Text(blurb).font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: tier.symbol).foregroundStyle(tier.tint)
                        Text(tier.title).font(.system(size: Theme.sz(16), weight: .semibold))
                        Text("\(people.count)").font(Theme.data).foregroundStyle(.secondary)
                    }
                    if !blurb.isEmpty {
                        Text(blurb).font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.sz(120)), spacing: 12)], alignment: .leading, spacing: 12) {
                ForEach(people) { p in
                    Button { focus = p.id } label: { PersonCard(person: p, selected: focus == p.id) }.buttonStyle(.plain)
                        .contextMenu { Button(p.isNamed ? "Edit Name…" : "Name This Person…") { store.editingPersonId = p.id } }
                }
            }
        }
    }

    private var blurb: String {
        switch tier {
        case .core: ""
        case .close: "— often right beside your family; protected"
        case .familiar: "— in a fair number of family photos"
        case .acquaintance: "— a few photos together"
        case .stranger: "— rarely or never with your family"
        }
    }
}

struct PersonCard: View {
    let person: Person
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            FaceAvatar(faceId: person.bestFaceId, size: 64)
            Text(person.isNamed ? person.displayName : "Who's this?")
                .font(.system(size: Theme.sz(12), weight: person.isNamed ? .medium : .regular))
                .foregroundStyle(person.isNamed ? .primary : .secondary).lineLimit(1)
            HStack(spacing: 4) {
                Capsule().fill(person.tier.tint.opacity(0.18)).frame(width: 34, height: 4)
                    .overlay(alignment: .leading) { Capsule().fill(person.tier.tint).frame(width: 34 * person.closeness, height: 4) }
                Text("\(person.photoCount)").font(.system(size: Theme.sz(10.5)).monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Theme.indigo : Theme.hairline, lineWidth: selected ? 2 : 1))
    }
}

// MARK: - face avatar

/// A round crop of one face, loaded from the thumbnail cache.
struct FaceAvatar: View {
    @Environment(LibraryStore.self) private var store
    let faceId: Int64?
    var size: CGFloat = 48
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else { Image(systemName: "person.fill").font(.system(size: size * 0.4)).foregroundStyle(.tertiary) }
        }
        .frame(width: size, height: size)
        .background(Color.primary.opacity(0.06))
        .clipShape(Circle())
        .task(id: faceId) { image = await load() }
    }

    private func load() async -> NSImage? {
        guard let faceId else { return nil }
        if let c = FaceCropCache.shared.object(forKey: NSNumber(value: faceId)) { return c }
        guard let loc = await store.reader.faceLocation(id: faceId),
              let img = await ThumbnailStore.shared.thumbnail(path: loc.path, sha: loc.sha, kind: .photo, size: 1024),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let W = Double(cg.width), H = Double(cg.height), b = loc.box
        let side = max(b.w * W, b.h * H) * 1.45
        let rect = CGRect(x: (b.x + b.w / 2) * W - side / 2, y: (b.y + b.h / 2) * H - side / 2, width: side, height: side)
            .intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard let c = cg.cropping(to: rect) else { return nil }
        let out = NSImage(cgImage: c, size: NSSize(width: c.width, height: c.height))
        FaceCropCache.shared.setObject(out, forKey: NSNumber(value: faceId))
        return out
    }
}

enum FaceCropCache {
    nonisolated(unsafe) static let shared: NSCache<NSNumber, NSImage> = { let c = NSCache<NSNumber, NSImage>(); c.countLimit = 800; return c }()
}


// MARK: - name editor

/// Rename a person (or name an unnamed group) and manage their other names: "Papa" for Rajesh, spellings Google
/// Photos used, an old name kept after a rename. Warns before a rename that would merge two people.
struct PersonNameEditor: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let personId: Int64
    @State private var name = ""
    @State private var newAlias = ""
    @State private var loaded = false
    @FocusState private var nameFocused: Bool

    private var person: Person? { store.persons.first { $0.id == personId } }
    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var clash: Person? { store.personNamed(trimmed, except: personId) }
    private var changed: Bool { trimmed != (person?.name ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let p = person {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 12) {
                            FaceAvatar(faceId: p.bestFaceId, size: 52)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.isNamed ? "Edit name" : "Who is this?").font(.system(size: Theme.sz(17), weight: .semibold))
                                Text("\(p.photoCount) photos").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Name").font(.system(size: Theme.sz(12), weight: .medium)).foregroundStyle(.secondary)
                            TextField("e.g. Maya", text: $name).textFieldStyle(.roundedBorder).focused($nameFocused)
                                .onSubmit(save)
                            if let c = clash, changed {
                                Label("\(c.displayName) already exists. Saving will treat them as the same person and merge their photos.",
                                      systemImage: "arrow.triangle.merge")
                                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(Theme.marigold).fixedSize(horizontal: false, vertical: true)
                            } else if p.isNamed && changed && !trimmed.isEmpty {
                                Text("\(p.displayName) is kept as another name, so photos tagged that way still match.")
                                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                            }
                        }
                        if p.isNamed {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Other names").font(.system(size: Theme.sz(12), weight: .medium)).foregroundStyle(.secondary)
                                if p.aliases.isEmpty {
                                    Text("None yet — add nicknames or other spellings, like Mom.").font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                                }
                                ForEach(p.aliases, id: \.self) { a in
                                    HStack {
                                        Text(a)
                                        Spacer()
                                        Button("Remove") { store.removeAlias(a, from: personId) }
                                            .controlSize(.small).help("Forget \(a) as another name for this person")
                                            .accessibilityLabel("Remove \(a)")
                                    }
                                    .padding(.vertical, 2)
                                }
                                HStack {
                                    TextField("Add another name (e.g. Mom)", text: $newAlias).textFieldStyle(.roundedBorder)
                                        .onSubmit(addAlias)
                                    Button("Add", action: addAlias).disabled(newAlias.trimmingCharacters(in: .whitespaces).isEmpty)
                                }
                                if let c = store.personNamed(newAlias, except: personId) {
                                    Text("\(c.displayName) already has that name; adding it merges them into this person.")
                                        .font(.system(size: Theme.sz(11.5))).foregroundStyle(Theme.marigold)
                                }
                            }
                        }
                    }
                    .padding(22)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(clash != nil && changed ? "Merge" : "Save", action: save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(trimmed.isEmpty)
                }
                .padding(.horizontal, 22).padding(.bottom, 18)
            } else {
                VStack(spacing: 12) {
                    Text("This person no longer exists (merged or removed).")
                    Button("Close") { dismiss() }
                }
                .padding(22)
            }
        }
        .frame(minWidth: 420, idealWidth: min(600, Theme.sz(450)), minHeight: 240, maxHeight: 640)
        .onAppear {
            guard !loaded else { return }
            name = person?.name ?? ""; loaded = true; nameFocused = true
        }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        if changed { store.renamePerson(personId, to: trimmed) }
        dismiss()
    }
    private func addAlias() {
        let n = newAlias.trimmingCharacters(in: .whitespaces); guard !n.isEmpty else { return }
        store.addAlias(n, to: personId); newAlias = ""
    }
}
