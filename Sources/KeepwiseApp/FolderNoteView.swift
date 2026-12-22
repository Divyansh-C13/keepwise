import SwiftUI
import KeepwiseCore

/// Which folder the "What’s in This Folder?" sheet is open for.
struct FolderNoteRequest: Identifiable {
    var id: String { path }
    let path: String
    /// Picked already when you answered "Looks like a project" with "Something Else…".
    var suggested: FolderPurpose?
}

/// Say what a folder is for: one of five types, your own words, and whether its files may go to AI.
struct FolderNoteSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let request: FolderNoteRequest

    @State private var purpose: FolderPurpose = .personal
    @State private var about = ""
    @State private var aiOff = false
    @State private var loaded = false

    private var name: String { FolderNode.find(request.path, in: store.folderTree)?.label ?? (request.path as NSString).lastPathComponent }
    /// The nearest folder above this one that already has a type, or that keeps its files from AI.
    private var above: [FolderNote] { store.folderNotes.covering(request.path).filter { $0.path != request.path } }
    private var inherited: FolderNote? { above.first { $0.purpose != nil } }
    private var aiOffAbove: FolderNote? { above.first(where: \.aiOff) }

    /// Only what differs from the folders above is saved, so a change up there still reaches this one.
    private var note: FolderNote {
        FolderNote(path: request.path, purpose: purpose == (inherited?.purpose ?? .personal) ? nil : purpose, about: about, aiOff: aiOff && aiOffAbove == nil)
    }
    private var changed: Bool { note != (store.folderNotes[request.path] ?? FolderNote(path: request.path)) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("What’s in “\(name)”?").font(Theme.caption(21, weight: .bold))
                        Text("Your answer covers every folder inside it too. You can change it at any time.")
                            .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 4) { ForEach(FolderPurpose.allCases, id: \.self, content: row) }
                        .accessibilityElement(children: .contain).accessibilityLabel("Type of folder")
                    VStack(alignment: .leading, spacing: 6) {
                        Text("In your own words").font(.system(size: Theme.sz(13), weight: .semibold))
                        TextField("In your own words", text: $about, prompt: Text(example), axis: .vertical)
                            .labelsHidden().lineLimit(2...4).textFieldStyle(.roundedBorder)
                            .onChange(of: about) { _, t in if t.count > FolderNote.maxLength { about = String(t.prefix(FolderNote.maxLength)) } }
                        Text(store.config.localOnly
                             ? "Optional. Search finds these files by any word you write here."
                             : "Optional. Search finds these files by any word you write here, and if you use AI it reads this before judging them.")
                            .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("Never send files in this folder to AI", isOn: Binding(get: { aiOff || aiOffAbove != nil }, set: { aiOff = $0 }))
                            .disabled(aiOffAbove != nil)
                        Text(aiOffAbove.map { "Already switched on for “\(($0.path as NSString).lastPathComponent)”, which this folder is in." }
                             ?? "For client work and anything else that should stay on this Mac.")
                            .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary).padding(.leading, 20)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 12) {
                if store.folderNotes[request.path] != nil {
                    Button("Clear") { save(FolderNote(path: request.path)) }
                        .help("Forget what you said about this folder")
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(note) }.keyboardShortcut(.defaultAction).mainButton().disabled(!changed)
            }
            .controlSize(.large).padding(16).background(.bar)
        }
        .frame(width: min(620, Theme.sz(500)), height: min(680, Theme.sz(600)))
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let old = store.folderNotes[request.path]
            purpose = old?.purpose ?? request.suggested ?? inherited?.purpose ?? .personal
            about = old?.about ?? ""
            aiOff = old?.aiOff ?? false
        }
    }

    private var example: String {
        switch purpose {
        case .personal: "For example: Trips with my college friends"
        case .project: "For example: Wedding shoot for the Mehtas, 2024"
        case .samples: "For example: Sample files for the Diwali poster"
        case .papers: "For example: Papers for the house loan"
        case .downloads: "For example: Pictures saved from WhatsApp groups"
        }
    }

    private func row(_ p: FolderPurpose) -> some View {
        let on = purpose == p
        return Button { purpose = p } label: {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: Theme.sz(14))).foregroundStyle(on ? AnyShapeStyle(Theme.indigo) : AnyShapeStyle(.secondary))
                    .padding(.top, 1)
                Image(systemName: p.symbol).font(.system(size: Theme.sz(14))).foregroundStyle(on ? AnyShapeStyle(Theme.indigo) : AnyShapeStyle(.secondary))
                    .frame(width: Theme.sz(20)).padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.title).font(.system(size: Theme.sz(13), weight: on ? .semibold : .regular))
                    Text(on ? p.effect : p.examples).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    if on, let i = inherited, i.purpose == p {
                        Text("Same as “\((i.path as NSString).lastPathComponent)”, which this folder is in.")
                            .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(on ? Theme.indigo.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(p.title).accessibilityHint(p.effect)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func save(_ n: FolderNote) {
        dismiss()
        store.describe(n)
    }
}

/// In the folder bar: what you said this folder is for, a guess to confirm, or a quiet way to say it.
struct FolderNoteLine: View {
    @Environment(LibraryStore.self) private var store
    @AppStorage("simpleControls") private var simple = false
    let folder: String
    @State private var guess: FolderPurpose?

    var body: some View {
        let covering = store.folderNotes.covering(folder)
        Group {
            if covering.isEmpty {
                if let guess {
                    FlowLayout(spacing: 8) {
                        Label(guess == .samples ? "Looks like samples or stock. Keep it apart from your family photos?" : "Looks like a project. Keep it apart from your family photos?",
                              systemImage: guess.symbol).foregroundStyle(.primary)
                        Button("Yes") { store.describe(FolderNote(path: folder, purpose: guess)) }
                            .help(guess.effect)
                        Button("No") { store.dismissFolderGuess(folder); self.guess = nil }
                            .help("Treat it like any other folder, and don't ask again")
                        Button("Something Else…") { store.describing = FolderNoteRequest(path: folder, suggested: guess) }
                    }
                    .controlSize(.small)
                } else if !simple {
                    Button("Say what’s in this folder…") { store.describing = FolderNoteRequest(path: folder) }
                        .buttonStyle(.plain).foregroundStyle(Theme.indigo)
                        .help("Tell Keepwise it holds a project, samples, papers or family photos, so its suggestions fit")
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label { Text(summary(covering)).lineLimit(2).fixedSize(horizontal: false, vertical: true) } icon: {
                        Image(systemName: store.folderNotes.purpose(of: folder)?.symbol ?? "text.bubble").foregroundStyle(Theme.indigo)
                    }
                    Button("Edit…") { store.describing = FolderNoteRequest(path: folder) }
                        .buttonStyle(.plain).foregroundStyle(Theme.indigo)
                        .accessibilityLabel("Edit what’s in this folder")
                }
            }
        }
        .font(.system(size: Theme.sz(12)))
        .task(id: folder) {
            guess = nil
            guess = await store.folderGuess(folder)
        }
    }

    /// "Project or work · Sample files for the Diwali poster · Never sent to AI"
    private func summary(_ covering: [FolderNote]) -> String {
        var parts: [String] = []
        if let n = covering.first(where: { $0.purpose != nil }), let p = n.purpose {
            parts.append(p.shortTitle + (n.path == folder ? "" : " (from “\((n.path as NSString).lastPathComponent)”)"))
        }
        if let about = store.folderNotes.about(folder) { parts.append(about) }
        if store.folderNotes.aiOff(folder) { parts.append("Never sent to AI") }
        return parts.joined(separator: " · ")
    }
}

/// In Details: why this file is treated the way its folder is.
struct FolderNoteBanner: View {
    @Environment(LibraryStore.self) private var store
    let record: MediaRecord

    var body: some View {
        if record.folderPurpose != nil || record.folderAbout != nil || record.aiOff == true {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: record.folderPurpose?.symbol ?? "text.bubble").foregroundStyle(Theme.indigo).font(.system(size: Theme.sz(13)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.folderPurpose?.title ?? "About this folder").font(.system(size: Theme.sz(12.5), weight: .semibold))
                    if let about = record.folderAbout { Text(about).font(.system(size: Theme.sz(12))).textSelection(.enabled) }
                    if let line = consequence {
                        Text(line).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    }
                    Button("Edit…") { store.describing = FolderNoteRequest(path: owner) }
                        .buttonStyle(.plain).foregroundStyle(Theme.indigo).font(.system(size: Theme.sz(11.5)))
                        .accessibilityLabel("Edit what’s in this folder")
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.indigo.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    /// The folder you described, not the subfolder this file happens to be in.
    private var owner: String { store.folderNotes.covering(record.folder).first?.path ?? record.folder }
    private var consequence: String? {
        var out: [String] = []
        if record.folderPurpose?.keepsEverything == true { out.append("Keepwise won’t suggest anything in this folder for cleanup.") }
        if record.aiOff == true { out.append("Never sent to AI.") }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }
}
