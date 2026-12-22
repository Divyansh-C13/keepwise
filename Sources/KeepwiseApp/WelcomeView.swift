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
                                .mainButton()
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
            .pickerStyle(.segmented).tint(Theme.indigoFill)
        }
    }
}

/// The three things worth knowing before starting, in the first-run page and the Welcome Guide.
private struct WelcomePromises: View {
    var body: some View {
        let row = width >= Theme.sz(600)
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 28)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
        row { all }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
    @State private var width: CGFloat = 700
    @ViewBuilder private var all: some View {
        promise("lock.shield", "Private", "Dates, faces, text and copies are found on this Mac. Cloud AI is off until you add your own key.")
        promise("hand.raised", "You decide", "Keepwise suggests. Nothing is moved, changed or deleted until you say so.")
        promise("arrow.uturn.backward", "Easy to undo", "Files you clean up go to a folder you choose, and one click puts them back.")
    }
    private func promise(_ icon: String, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.system(size: Theme.sz(14), weight: .semibold))
                .labelStyle(.titleAndIcon).foregroundStyle(.primary)
            Text(detail).font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary).lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct WelcomeTitle: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 92, height: 92).accessibilityHidden(true)
            Text("Keep the photos that matter").font(Theme.caption(30, weight: .bold))
            Text("Keepwise finds the copies, blurry shots and forgotten files in any folder, and helps you decide what stays.")
                .font(.system(size: Theme.sz(15))).foregroundStyle(.secondary).frame(maxWidth: Theme.sz(460))
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
}

/// The whole window before any folder is added: how to check files, then where they are. Dropping a folder on the
/// window, or File ▸ Add Folder, skips the question.
struct FirstRunView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(JobRunner.self) private var jobs
    @AppStorage(SetupChoice.key) private var choice = ""
    let onChoose: () -> Void

    /// Where most people's photos and files already are.
    private static let places: [(String, String, FileManager.SearchPathDirectory)] = [
        ("Pictures", "photo", .picturesDirectory), ("Downloads", "arrow.down.circle", .downloadsDirectory), ("Desktop", "menubar.dock.rectangle", .desktopDirectory)]

    var body: some View {
        GeometryReader { g in
            ScrollView {
                VStack(spacing: 30) {
                    if choice.isEmpty { howPage } else { wherePage }
                }
                .padding(28)
                .frame(maxWidth: .infinity, minHeight: g.size.height)
            }
        }
        .disabled(jobs.running)
    }

    // MARK: how files are checked

    @ViewBuilder private var howPage: some View {
        WelcomeTitle()
        VStack(spacing: 16) {
            Text("How should Keepwise check your files?").font(Theme.caption(19, weight: .bold)).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) { cards }.fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 14) { cards }
            }
            Text("Not sure? Start on this Mac only. You can add AI at any time.")
                .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    @ViewBuilder private var cards: some View {
        card("laptopcomputer", "On this Mac only", "Free and private",
             ["Finds copies, similar and blurry photos, faces, text and dates", "Works without internet", "No photo leaves this Mac"]) {
            Button("Start on This Mac") { choice = SetupChoice.mac }.keyboardShortcut(.defaultAction).scaledButton(14, weight: .semibold, prominent: true)
        }
        card("sparkles", "With AI too", "Needs your own key",
             ["All of that, with help from Claude or Gemini", "Describes photos, so you can search “birthday cake”", "Asks you before anything is sent"]) {
            Button("Set Up AI…") { NotificationCenter.default.post(name: .setUpAI, object: nil) }.scaledButton(14)
        }
    }

    private func card(_ symbol: String, _ title: String, _ tag: String, _ points: [String], @ViewBuilder _ button: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: Theme.sz(22))).foregroundStyle(Theme.indigo).frame(width: Theme.sz(32)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: Theme.sz(16), weight: .semibold))
                    Text(tag).font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                ForEach(points, id: \.self) { p in
                    Label { Text(p) } icon: { Image(systemName: "checkmark").foregroundStyle(Theme.leaf) }
                        .font(.system(size: Theme.sz(12.5)))
                }
            }
            Spacer(minLength: 0)
            button().controlSize(.large)
        }
        .padding(20)
        .frame(minWidth: Theme.sz(270), maxWidth: Theme.sz(340), maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline))
        .accessibilityElement(children: .contain)
    }

    // MARK: where they are

    @ViewBuilder private var wherePage: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 92, height: 92).accessibilityHidden(true)
            Text("Where are your photos?").font(Theme.caption(30, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("Choose any folder or drive. Keepwise reads it where it is, and you can add more later.")
                .font(.system(size: Theme.sz(15))).foregroundStyle(.secondary).frame(maxWidth: Theme.sz(460))
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        VStack(spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { choices }
                VStack(spacing: 10) { choices }
            }
            .controlSize(.large)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { shortcuts }
                VStack(spacing: 8) { shortcuts }
            }
            .font(.system(size: Theme.sz(12.5)))
            Text("You can also drop a folder anywhere on this window.")
                .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
        }
        WelcomePromises().frame(maxWidth: 860).padding(22)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline))
        HStack(spacing: 8) {
            Label(choice == SetupChoice.ai ? "\(store.config.aiProvider.shortName) is ready, and asks before anything is sent." : "Files are checked on this Mac only.",
                  systemImage: choice == SetupChoice.ai ? "sparkles" : "laptopcomputer").foregroundStyle(.secondary)
            Button("Change") { choice = "" }.buttonStyle(.link).accessibilityLabel("Change how files are checked")
        }
        .font(.system(size: Theme.sz(12.5)))
    }

    @ViewBuilder private var choices: some View {
        Button("Choose a Folder…", action: onChoose).keyboardShortcut(.defaultAction).scaledButton(14, weight: .semibold, prominent: true)
        Button("Try Sample Photos") { NotificationCenter.default.post(name: .practiceReview, object: nil) }.scaledButton(14)
    }

    @ViewBuilder private var shortcuts: some View {
        Text("Start with").foregroundStyle(.secondary)
        ForEach(Self.places, id: \.0) { name, icon, place in
            if let url = FileManager.default.urls(for: place, in: .userDomainMask).first {
                Button { jobs.scanFolders([url], store: store) } label: { Label(name, systemImage: icon) }
                    .buttonStyle(.link).help("Read your \(name) folder. Nothing in it is moved or changed.")
            }
        }
    }
}

/// Help ▸ Welcome Guide: how it works, and the choices worth making early.
struct WelcomeView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("simpleControls") private var simple = false
    @Bindable private var scale = TextScaleStore.shared

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("How Keepwise works").font(Theme.caption(25, weight: .bold))
                    step(1, "Add a folder", "Any folder or drive. Keepwise reads it where it is and finds copies, similar photos, faces, text and dates.")
                    step(2, "Review at your pace", "Keep a file, decide later or mark it for cleanup. These are only labels, so nothing moves yet.")
                    step(3, "Move only what you approve", "Check the list, then move it to a Cleanup folder. Activity & Recovery puts any of it back.")
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("AI").font(.system(size: Theme.sz(13), weight: .semibold))
                        Text(store.config.localOnly ? "Off, because Local Only is on. You can change that in Settings."
                             : store.config.cloudAISetUp ? "Set up with \(store.config.aiProvider.shortName). You are asked before anything is sent."
                             : "Off. Files are checked on this Mac only. With your own Claude or Gemini key, Keepwise can also describe photos.")
                            .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if store.config.localOnly || store.config.cloudAISetUp {
                            Button("AI Settings…") { finish(.openAISettings) }
                        } else {
                            Button("Set Up AI…") { finish(.setUpAI) }
                        }
                    }
                    TextSizePicker(selection: $scale.index)
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("Simplified controls", isOn: $simple)
                        Text("Fewer buttons on screen. Everything else stays in the menus.")
                            .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).padding(.leading, 20)
                    }
                }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 12) {
                Button("Practice Review…") { finish(.practiceReview) }
                Spacer()
                Button("Done") { finish(nil) }.keyboardShortcut(.defaultAction).mainButton()
            }
            .controlSize(.large).padding(18).background(.bar)
        }
        .onExitCommand { finish(nil) }
        .frame(minWidth: 520, idealWidth: 620, maxWidth: 760,
               minHeight: 420, idealHeight: min(660, Theme.sz(510)), maxHeight: 740)
    }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)").font(Theme.caption(16, weight: .bold)).foregroundStyle(Theme.indigo)
                .frame(width: Theme.sz(30), height: Theme.sz(30)).background(Theme.indigo.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: Theme.sz(15), weight: .semibold))
                Text(detail).font(.system(size: Theme.sz(13))).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    private func finish(_ action: Notification.Name?) {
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
                TextSizePicker(selection: $scale.index)
                Toggle("Simplified controls", isOn: $simple)
            } header: { Text("Reading & comfort") } footer: {
                note("Press ⌘+ and ⌘− at any time to change the text size. Simplified controls shows fewer buttons; everything else stays in the menus.")
            }
            Section {
                Toggle("Local Only", isOn: privacy(\.localOnly))
                Toggle("Look up place names with Apple during scans", isOn: privacy(\.lookupPlaces))
                    .disabled(store.config.localOnly)
            } header: { Text("Privacy") } footer: {
                note("Local Only keeps everything on this Mac: no cloud AI and no place names, in the app, the command line and connected assistants. Looking up a place name sends the photo's coordinates to Apple.")
            }

            UpdateSettings(localOnly: store.config.localOnly)

            Section {
                Picker("Daily review goal", selection: $dailyGoal) {
                    Text("Off").tag(0)
                    ForEach([25, 50, 100], id: \.self) { Text("\($0) files a day").tag($0) }
                }
            } header: { Text("Pace") } footer: { note("Splits a big library into short daily sessions.") }

            Section {
                FlowLayout(spacing: 10) {
                    Button("Show Welcome Guide") { NotificationCenter.default.post(name: .showWelcome, object: nil) }
                    Button("Practice Review") { NotificationCenter.default.post(name: .practiceReview, object: nil) }
                    Button("Keyboard Shortcuts") { NotificationCenter.default.post(name: .shortcutGuide, object: nil) }
                }
            } header: { Text("Help") }
        }
        .formStyle(.grouped)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Opens the welcome guide from Help ▸ Welcome Guide. (A first launch starts on FirstRunView instead.)
private struct WelcomeHost: ViewModifier {
    @Environment(LibraryStore.self) private var store
    @State private var showing = false
    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showing) { WelcomeView().environment(store).textSizeRoot() }
            .onReceive(NotificationCenter.default.publisher(for: .showWelcome)) { _ in showing = true }
    }
}

extension View {
    func welcomeGuide() -> some View { modifier(WelcomeHost()) }
}
