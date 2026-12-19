import SwiftUI
import KeepwiseCore

/// Text size selector that stays segmented at smaller sizes and switches to a wrapping button bar at ≥ 150%
/// so none of the five labels truncate at 200%.
private struct TextSizePicker: View {
    @Binding var selection: Int

    var body: some View {
        if Theme.scale >= 1.5 {
            VStack(alignment: .leading, spacing: 8) {
                Text("Text size").font(.system(size: Theme.sz(13), weight: .medium))
                FlowLayout(spacing: 8) {
                    ForEach(Theme.textSizes.indices, id: \.self) { i in
                        let on = selection == i
                        if on {
                            Button(Theme.textSizes[i].name) { selection = i }
                                .buttonStyle(.borderedProminent)
                                .tint(Theme.indigo)
                                .accessibilityAddTraits(.isSelected)
                        } else {
                            Button(Theme.textSizes[i].name) { selection = i }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
        } else {
            Picker("Text size", selection: $selection) {
                ForEach(Theme.textSizes.indices, id: \.self) { i in Text(Theme.textSizes[i].name).tag(i) }
            }
            .pickerStyle(.segmented)
        }
    }
}

/// One optional introduction, with a practice session that never needs a real library.
struct WelcomeView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("simpleControls") private var simple = false
    @Bindable private var scale = TextScaleStore.shared

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Label("Welcome to Keepwise", systemImage: "photo.stack")
                        .font(Theme.caption(25)).foregroundStyle(Theme.indigo)
                    step("folder.badge.plus", "Choose a folder", "Find copies and faces on this Mac. Cloud AI is optional.")
                    step("checkmark.circle", "Review at your pace", "Keep a file, decide later or mark it for cleanup. Your choices won’t move files.")
                    step("arrow.uturn.backward.circle", "Move only what you approve", "Check the preview first. Open Activity & Recovery to put back a moved batch before sending it to Trash.")
                    Divider()
                    TextSizePicker(selection: $scale.index)
                    Toggle("Simplified controls", isOn: $simple)
                }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Button("Skip") { finish(nil) }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Try Sample Photos") { finish(.practiceReview) }
                    Button("Choose a Folder…") { finish(.scanFolder) }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
                FlowLayout(spacing: 10) {
                    Button("Skip") { finish(nil) }.keyboardShortcut(.cancelAction)
                    Button("Try Sample Photos") { finish(.practiceReview) }
                    Button("Choose a Folder…") { finish(.scanFolder) }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .controlSize(.large).padding(18).background(.bar)
        }
        .frame(minWidth: 520, idealWidth: 640, maxWidth: 760,
               minHeight: 420, idealHeight: min(660, Theme.sz(485)), maxHeight: 740)
    }

    private func step(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: Theme.sz(19))).foregroundStyle(Theme.indigo).frame(width: Theme.sz(32))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: Theme.sz(15), weight: .semibold))
                Text(detail).font(.system(size: Theme.sz(13))).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    private func finish(_ action: Notification.Name?) {
        UserDefaults.standard.set(true, forKey: "seenWelcome")
        dismiss()
        if let action {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { NotificationCenter.default.post(name: action, object: nil) }
        }
    }
}

/// Settings ▸ General.
struct DisplaySettings: View {
    private func privacy(_ key: WritableKeyPath<AppConfig, Bool>) -> Binding<Bool> {
        Binding(get: { store.config[keyPath: key] }, set: { value in
            var next = store.config
            next[keyPath: key] = value
            do {
                try next.save()
                store.config = next
                if next.localOnly { store.jobs?.cancelNetworkJob() }
            } catch {
                let alert = NSAlert(error: error)
                alert.runModal()
            }
        })
    }

    @Environment(LibraryStore.self) private var store
    @AppStorage("simpleControls") private var simple = false
    @AppStorage("dailyGoal") private var dailyGoal = 0
    private var textScale = TextScaleStore.shared

    var body: some View {
        @Bindable var scale = textScale
        Form {
            Section {
                Toggle("Simplified controls", isOn: $simple)
                Text("Focus on reviewing files. More tools stay available in menus.")
                    .foregroundStyle(.secondary)
            }
            Section("Privacy") {
                Toggle("Local Only", isOn: privacy(\.localOnly))
                Toggle("Look up place names with Apple during scans", isOn: privacy(\.lookupPlaces))
                    .disabled(store.config.localOnly)
                Text("Local Only blocks cloud AI and place lookups in the app, CLI and MCP server. Place lookup sends photo coordinates to Apple. Turning it off keeps existing place names.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                TextSizePicker(selection: $scale.index)
                Text("Makes all writing in Keepwise bigger and easier to read. You can also press ⌘+ and ⌘− at any time, and ⌘0 to return to standard.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: { Text("Reading & comfort") }

            Section {
                Picker("Daily review goal", selection: $dailyGoal) {
                    Text("Off").tag(0)
                    ForEach([25, 50, 100], id: \.self) { Text("\($0) files a day").tag($0) }
                }
                Text("Breaks big libraries into comfortable daily sessions in Review.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: { Text("Pacing") }

            Section {
                FlowLayout(spacing: 10) {
                    Button("Show Welcome Guide") { NotificationCenter.default.post(name: .showWelcome, object: nil) }
                    Button("Practice Review") { NotificationCenter.default.post(name: .practiceReview, object: nil) }
                    Button("Keyboard Shortcuts") { NotificationCenter.default.post(name: .shortcutGuide, object: nil) }
                }
                Text("A short tour of how Keepwise works: add a folder, see suggestions, and go one folder at a time.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: { Text("Help") }
        }
        .formStyle(.grouped)
    }
}

/// Opens the welcome guide on first launch and from Help ▸ Welcome Guide.
private struct WelcomeHost: ViewModifier {
    @State private var showing = false
    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showing) { WelcomeView().textSizeRoot() }
            .onAppear { if !UserDefaults.standard.bool(forKey: "seenWelcome") { showing = true } }
            .onReceive(NotificationCenter.default.publisher(for: .showWelcome)) { _ in showing = true }
    }
}

extension View {
    func welcomeGuide() -> some View { modifier(WelcomeHost()) }
}
