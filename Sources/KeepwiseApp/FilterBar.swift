import SwiftUI
import KeepwiseCore

struct FilterBar: View {
    @Environment(LibraryStore.self) private var store
    @State private var open = false
    @State private var draft = SearchFilters()
    @State private var personQuery = ""
    @State private var placeQuery = ""

    private var dateRangeInvalid: Bool {
        guard let from = draft.from, let through = draft.through else { return false }
        let cal = Calendar.current
        return cal.startOfDay(for: from) > cal.startOfDay(for: through)
    }

    var body: some View {
        let f = store.refinements
        FlowLayout(spacing: 8) {
            Button { draft = f; personQuery = ""; placeQuery = ""; open = true } label: {
                Label("Filters", systemImage: "line.3.horizontal.decrease.circle")
            }
            .popover(isPresented: $open) { editor.textSizeRoot() }
            if f != SearchFilters() {
                Text([f.person.isEmpty ? nil : RecordDetail.displayName(f.person),
                      f.place.isEmpty ? nil : f.place.shortPlace,
                      f.kind?.title, f.verdict?.displayName,
                      f.from.map { "From " + $0.formatted(date: .abbreviated, time: .omitted) },
                      f.through.map { "Through " + $0.formatted(date: .abbreviated, time: .omitted) }]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Clear") { store.refinements = SearchFilters() }.buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filteredPeople: [(String, Int)] {
        let q = personQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let base = store.people
        if q.isEmpty { return base }
        return base.filter { $0.0.lowercased().contains(q) || $0.0 == draft.person }
    }

    private var filteredPlaces: [(String, Int)] {
        let q = placeQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let base = store.places
        if q.isEmpty { return base }
        return base.filter { $0.0.lowercased().contains(q) || $0.0 == draft.place }
    }

    private var editor: some View {
        ScrollView {
            Form {
                if store.people.count > 12 {
                    TextField("Find person…", text: $personQuery).textFieldStyle(.roundedBorder)
                }
                Picker("Person", selection: $draft.person) {
                    Text("Anyone").tag("")
                    ForEach(filteredPeople, id: \.0) { Text(RecordDetail.displayName($0.0)).tag($0.0) }
                }
                if store.places.count > 12 {
                    TextField("Find place…", text: $placeQuery).textFieldStyle(.roundedBorder)
                }
                Picker("Place", selection: $draft.place) {
                    Text("Anywhere").tag("")
                    ForEach(filteredPlaces, id: \.0) { Text($0.0.shortPlace).tag($0.0) }
                }
                Picker("File type", selection: $draft.kind) {
                    Text("Any type").tag(nil as MediaKind?)
                    ForEach(MediaKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                Picker("Suggestion", selection: $draft.verdict) {
                    Text("Any suggestion").tag(nil as Verdict?)
                    ForEach(Verdict.allCases, id: \.self) { Text($0.displayName).tag(Optional($0)) }
                }
                dateRow("From", $draft.from)
                dateRow("Through", $draft.through)
                if dateRangeInvalid {
                    Text("The start date must be on or before the end date.")
                        .font(.system(size: Theme.sz(11))).foregroundStyle(Theme.brick)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Button("Reset") { draft = SearchFilters(); personQuery = ""; placeQuery = "" }
                        Spacer()
                        Button("Cancel") { open = false }.keyboardShortcut(.cancelAction)
                        Button("Apply") { store.refinements = draft; open = false }
                            .disabled(dateRangeInvalid)
                            .keyboardShortcut(.defaultAction)
                    }
                    FlowLayout(spacing: 8) {
                        Button("Reset") { draft = SearchFilters(); personQuery = ""; placeQuery = "" }
                        Button("Cancel") { open = false }.keyboardShortcut(.cancelAction)
                        Button("Apply") { store.refinements = draft; open = false }
                            .disabled(dateRangeInvalid)
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)
        }
        .frame(minWidth: 380, idealWidth: min(560, Theme.sz(400)), maxWidth: 600,
               idealHeight: min(520, Theme.sz(340)), maxHeight: 560)
    }

    private func dateRow(_ name: String, _ date: Binding<Date?>) -> some View {
        FlowLayout(spacing: 8) {
            Toggle(name, isOn: Binding(get: { date.wrappedValue != nil }, set: { date.wrappedValue = $0 ? Calendar.current.startOfDay(for: Date()) : nil }))
            if date.wrappedValue != nil {
                DatePicker(name, selection: Binding(get: { date.wrappedValue ?? Date() }, set: { date.wrappedValue = Calendar.current.startOfDay(for: $0) }),
                           displayedComponents: .date).labelsHidden()
            }
        }
    }
}
