import SwiftUI
import KeepwiseCore

/// "Filters" above a list, with a chip for each filter in use. Choices apply as they are made.
struct FilterBar: View {
    @Environment(LibraryStore.self) private var store
    @State private var open = false

    var body: some View {
        FlowLayout(spacing: 8) {
            Button { open = true } label: {
                Label("Filters", systemImage: "line.3.horizontal.decrease.circle")
            }
            .scaledButton()
            .help("Show only some of these files: by person, place, type, status or date")
            .popover(isPresented: $open, arrowEdge: .bottom) { FilterEditor(done: { open = false }).textSizeRoot() }
            ForEach(chips, id: \.text) { chip in
                Button { chip.clear(&store.refinements) } label: {
                    HStack(spacing: 5) {
                        Text(chip.text)
                        Image(systemName: "xmark").font(.system(size: Theme.sz(8.5), weight: .bold)).foregroundStyle(.secondary)
                    }
                    .font(.system(size: Theme.sz(12), weight: .medium))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.indigo.opacity(0.18), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Remove this filter")
                .accessibilityLabel("Filter: \(chip.text)").accessibilityHint("Removes this filter")
            }
            if chips.count > 1 { Button("Clear All") { store.refinements = SearchFilters() }.buttonStyle(.link) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct Chip { let text: String; let clear: (inout SearchFilters) -> Void }

    private var chips: [Chip] {
        let f = store.refinements
        var out: [Chip] = []
        if !f.person.isEmpty { out.append(Chip(text: RecordDetail.displayName(f.person)) { $0.person = "" }) }
        if !f.place.isEmpty { out.append(Chip(text: f.place.shortPlace) { $0.place = "" }) }
        if let k = f.kind { out.append(Chip(text: k.title) { $0.kind = nil }) }
        if let v = f.verdict { out.append(Chip(text: v.suggestionName) { $0.verdict = nil }) }
        if f.taken() != .any { out.append(Chip(text: dates(f)) { $0.from = nil; $0.through = nil }) }
        return out
    }

    private func dates(_ f: SearchFilters) -> String {
        func day(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .omitted) }
        if f.taken() != .custom { return f.taken().title }
        let cal = Calendar.current
        switch (f.from, f.through) {
        case let (a?, b?):
            let y = cal.component(.year, from: a)
            if a == cal.date(from: DateComponents(year: y, month: 1, day: 1)), b == cal.date(from: DateComponents(year: y, month: 12, day: 31)) { return String(y) }
            return "\(day(a)) – \(day(b))"
        case let (a?, nil): return "Since \(day(a))"
        case let (nil, b?): return "Until \(day(b))"
        default: return ""
        }
    }
}

extension SearchFilters.Taken {
    var title: String {
        switch self {
        case .any: "Any time"
        case .last30: "Last 30 days"
        case .thisYear: "This year"
        case .lastYear: "Last year"
        case .custom: "Between two dates"
        }
    }
}

private struct FilterEditor: View {
    @Environment(LibraryStore.self) private var store
    let done: () -> Void
    @State private var personQuery = ""
    @State private var placeQuery = ""
    /// "Between two dates" was picked, even if the dates still match a ready-made range.
    @State private var twoDates = false

    var body: some View {
        @Bindable var store = store
        let f = store.refinements
        VStack(alignment: .leading, spacing: 14) {
            Form {
                if !store.people.isEmpty || !f.person.isEmpty {
                    if store.people.count > 12 { TextField("", text: $personQuery, prompt: Text("Find a person")).textFieldStyle(.roundedBorder) }
                    Picker("Person", selection: $store.refinements.person) {
                        Text("Anyone").tag("")
                        ForEach(matching(store.people, personQuery, keep: f.person), id: \.0) { Text(RecordDetail.displayName($0.0)).tag($0.0) }
                    }
                }
                if !store.places.isEmpty || !f.place.isEmpty {
                    if store.places.count > 12 { TextField("", text: $placeQuery, prompt: Text("Find a place")).textFieldStyle(.roundedBorder) }
                    Picker("Place", selection: $store.refinements.place) {
                        Text("Anywhere").tag("")
                        ForEach(matching(store.places, placeQuery, keep: f.place), id: \.0) { Text($0.0.shortPlace).tag($0.0) }
                    }
                }
                Picker("Type", selection: $store.refinements.kind) {
                    Text("Any type").tag(nil as MediaKind?)
                    ForEach(kinds, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                Picker("Status", selection: $store.refinements.verdict) {
                    Text("Any status").tag(nil as Verdict?)
                    ForEach(Verdict.allCases, id: \.self) { Text($0.suggestionName).tag(Optional($0)) }
                }
                Picker("Taken", selection: taken) {
                    ForEach(SearchFilters.Taken.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if taken.wrappedValue == .custom {
                    DatePicker("From", selection: day(\.from), in: ...(f.through ?? .distantFuture), displayedComponents: .date)
                    DatePicker("To", selection: day(\.through), in: (f.from ?? .distantPast)..., displayedComponents: .date)
                }
            }
            HStack {
                Button("Clear All") { store.refinements = SearchFilters(); personQuery = ""; placeQuery = ""; twoDates = false }
                    .disabled(f == SearchFilters())
                Spacer(minLength: 24)
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: min(560, Theme.sz(330)))
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Only the types this library has, plus the one in use.
    private var kinds: [MediaKind] {
        let has = Set(store.kindCounts.map(\.0))
        return MediaKind.allCases.filter { has.isEmpty || has.contains($0) || $0 == store.refinements.kind }
    }

    private func matching(_ all: [(String, Int)], _ query: String, keep: String) -> [(String, Int)] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? all : all.filter { $0.0.lowercased().contains(q) || $0.0 == keep }
    }

    private var taken: Binding<SearchFilters.Taken> {
        Binding {
            twoDates ? .custom : store.refinements.taken()
        } set: { t in
            twoDates = t == .custom
            let d = SearchFilters.dates(t)
            var f = store.refinements
            f.from = d.from; f.through = d.through
            store.refinements = f
        }
    }

    private func day(_ path: WritableKeyPath<SearchFilters, Date?>) -> Binding<Date> {
        Binding { store.refinements[keyPath: path] ?? Date() }
            set: { store.refinements[keyPath: path] = Calendar.current.startOfDay(for: $0) }
    }
}
