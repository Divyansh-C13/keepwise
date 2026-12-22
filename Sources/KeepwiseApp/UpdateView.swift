import KeepwiseCore
import SwiftUI

/// Keepwise ▸ Check for Updates…
struct UpdateView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openURL) private var openURL
    private var updater = Updater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Theme.caption(20, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            switch updater.phase {
            case .checking: ProgressView().progressViewStyle(.linear).accessibilityLabel("Checking for updates")
            case .downloading(_, let done): ProgressView(value: done).tint(Theme.indigo).accessibilityLabel("Downloading the update")
            default: EmptyView()
            }
            if let notes { ReleaseNotes(text: notes) } else { Spacer(minLength: 0) }
            HStack(spacing: 10) { Spacer(minLength: 0); buttons }
        }
        .padding(24)
        .task { if updater.phase == .idle, updater.justUpdated == nil { updater.check() } }
        .onDisappear { updater.seenWhatsNew() }
    }

    private var notes: String? {
        let text = updater.phase.update?.notes ?? updater.justUpdated?.notes ?? ""
        return text.isEmpty ? nil : text
    }

    private var title: String {
        switch updater.phase {
        case .checking: "Checking for updates…"
        case .available(let u, _): "Keepwise \(u.version) is available"
        case .downloading(let u, _): "Getting Keepwise \(u.version)"
        case .ready(let u): "Keepwise \(u.version) is ready"
        case .failed: "The update didn’t work"
        case .upToDate, .idle: updater.justUpdated.map { "Keepwise was updated to \($0.version)" } ?? "Keepwise is up to date"
        }
    }

    private var detail: String {
        switch updater.phase {
        case .checking: "You have \(Updater.current)."
        case .available(_, let why): "You have \(Updater.current)." + (why.map { " " + $0 } ?? "")
        case .downloading: "You can keep working. It is checked before anything is installed."
        case .ready: "Restart to use it now, or carry on: it is installed when you quit. Your library and choices stay as they are."
        case .failed(let why): why
        case .upToDate, .idle: updater.justUpdated == nil ? "Version \(Updater.current) is the newest one." : "Here is what’s new."
        }
    }

    @ViewBuilder private var buttons: some View {
        switch updater.phase {
        case .checking: EmptyView()
        case .available(let u, let why):
            Button("Skip This Version") { updater.skip(u); close() }
            Button("Later") { close() }.keyboardShortcut(.cancelAction)
            if why == nil {
                Button("Install Update") { updater.download(u) }.mainButton().keyboardShortcut(.defaultAction)
            } else {
                Button("Open Download Page") { openURL(AppUpdate.releasesPage) }.mainButton().keyboardShortcut(.defaultAction)
            }
        case .downloading:
            Button("Cancel") { updater.cancelDownload() }.keyboardShortcut(.cancelAction)
        case .ready:
            Button("Later") { close() }.keyboardShortcut(.cancelAction)
            Button("Restart to Update") { updater.restart() }.mainButton().keyboardShortcut(.defaultAction)
        case .failed:
            Button("Open Download Page") { openURL(AppUpdate.releasesPage) }
            Button("Try Again") { updater.check() }.mainButton().keyboardShortcut(.defaultAction)
        case .upToDate, .idle:
            Button("Done") { close() }.mainButton().keyboardShortcut(.defaultAction)
        }
    }

    private func close() { dismissWindow(id: "update") }
}

/// The changelog section of a release: headings, bullets and plain lines.
private struct ReleaseNotes: View {
    let text: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(text.split(separator: "\n").enumerated()), id: \.offset) { _, line in
                    let s = line.trimmingCharacters(in: .whitespaces)
                    if s.hasPrefix("#") {
                        Text(s.drop { $0 == "#" || $0 == " " }).font(.system(size: Theme.sz(13), weight: .semibold)).padding(.top, 6)
                            .accessibilityAddTraits(.isHeader)
                    } else if s.hasPrefix("- ") {
                        HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•").accessibilityHidden(true); inline(String(s.dropFirst(2))) }
                    } else if !s.isEmpty { inline(s) }
                }
            }
            .font(.system(size: Theme.sz(12.5)))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline) }
        .textSelection(.enabled)
    }

    private func inline(_ s: String) -> some View {
        Text((try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// At the foot of the sidebar while there is something to say.
struct UpdateCard: View {
    @Environment(\.openWindow) private var openWindow
    private var updater = Updater.shared

    var body: some View {
        if let (title, detail, symbol) = words {
            Button { openWindow(id: "update") } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol).foregroundStyle(Theme.indigo).font(.system(size: Theme.sz(15)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: Theme.sz(13), weight: .semibold))
                        Text(detail).font(.system(size: Theme.sz(11))).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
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
            .accessibilityHint("Opens Software Update")
        }
    }

    private var words: (String, String, String)? {
        switch updater.phase {
        case .available(let u, _): ("Update available", "Keepwise \(u.version) · See what’s new", "arrow.down.circle.fill")
        case .ready(let u): ("Restart to update", "Keepwise \(u.version) is ready", "arrow.clockwise.circle.fill")
        default: updater.justUpdated.map { ("Keepwise was updated", "Now \($0.version) · See what’s new", "sparkles") }
        }
    }
}

/// Settings ▸ General ▸ Updates
struct UpdateSettings: View {
    @Environment(\.openWindow) private var openWindow
    @Bindable private var updater = Updater.shared
    let localOnly: Bool

    var body: some View {
        Section {
            Toggle("Check for updates every day", isOn: $updater.checksAutomatically)
            Toggle("Install updates automatically", isOn: $updater.installsAutomatically).disabled(!updater.checksAutomatically)
            LabeledContent("Version \(Updater.current.description)") {
                Button("Check Now…") { openWindow(id: "update"); updater.check() }
            }
        } header: { Text("Updates") } footer: {
            Text(note).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var note: String {
        let last = updater.lastCheck.map { "Last checked \($0.formatted(.relative(presentation: .named))). " } ?? ""
        if localOnly { return last + "Daily checks are paused while Local Only is on. Check Now still works." }
        return last + "Keepwise asks GitHub for the newest version. Nothing about you or your files is sent. Updates are verified, then installed when you quit."
    }
}
