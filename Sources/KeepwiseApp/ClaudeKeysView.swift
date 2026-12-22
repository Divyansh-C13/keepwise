import SwiftUI
import KeepwiseCore

/// Settings ▸ AI Assistant ▸ your Claude keys: add several, name them, give each its own limit and put them in order.
struct ClaudeKeysSection: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    enum Check: Equatable { case checking, ok(String), failed(String) }
    /// Last four characters of each key that is in the Keychain.
    @State private var hints: [String: String] = [:]
    @State private var loaded = false
    @State private var spent: [String: Double] = [:]
    @State private var checks: [String: Check] = [:]
    @State private var editing: KeyEdit?
    @State private var removing: ClaudeKey?

    /// The implied first key is only worth showing once it exists.
    private var keys: [ClaudeKey] {
        store.config.claudeKeys.filter { store.config.claudeKeysSetting != nil || hints[$0.id] != nil }
    }

    var body: some View {
        @Bindable var store = store
        Section {
            if !loaded {
                HStack { ProgressView().controlSize(.small); Text("Looking in your Keychain…").foregroundStyle(.secondary) }
            } else if keys.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Add a key to start using Claude").fontWeight(.medium)
                    Text("Create one in the Claude Console, then add it here. You pay Anthropic directly for what you use.")
                        .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
            ForEach(keys) { k in row(k) }
            FlowLayout(spacing: 12) {
                Button("Add Key…") { editing = KeyEdit(key: ClaudeKey(id: freeID, label: suggestedName), isNew: true) }
                    .disabled(!loaded)
                Link("Get a key in the Claude Console ↗", destination: URL(string: "https://platform.claude.com/settings/keys")!)
                    .font(.system(size: Theme.sz(12))).padding(.vertical, 4)
            }
            if keys.count > 1 {
                Picker("How to use them", selection: $store.config.claudeShareKeys) {
                    Text("First key first, the next one when it can’t").tag(false)
                    Text("Share the work evenly").tag(true)
                }
            }
        } header: {
            Text(keys.count > 1 ? "Claude API keys" : "Claude API key")
        } footer: {
            Text(keys.count > 1
                 ? "If a key is rejected, out of credit or at its limit, Keepwise carries on with the next. Keys from the same Anthropic organization share one bill and one speed limit, so a second key helps most when it belongs to another account."
                 : "Keys are kept in the macOS Keychain on this Mac and nowhere else. Add more than one and Keepwise switches when a key runs out.")
                .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
        }
        .task { await refresh() }
        .onChange(of: store.config.claudeKeysSetting) { try? store.config.save() }
        .onChange(of: store.config.claudeShareKeysSetting) { try? store.config.save() }
        .sheet(item: $editing) { e in
            ClaudeKeySheet(edit: e, others: keys.filter { $0.id != e.key.id }) { saved, replaced in
                store.config.claudeKeys = e.isNew ? keys + [saved] : store.config.claudeKeys.map { $0.id == saved.id ? saved : $0 }
                if replaced { checks[saved.id] = .ok("Key accepted") }
                Task { await refresh() }
            }
            .textSizeRoot()
        }
        .confirmationDialog("Remove “\(removing?.label ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { k in
            Button("Remove Key", role: .destructive) { remove(k) }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { _ in
            Text("The key is deleted from this Mac’s Keychain. It keeps working elsewhere until you delete it in the Claude Console. Past use stays in AI Usage.")
        }
    }

    // MARK: one key

    private func row(_ k: ClaudeKey) -> some View {
        let missing = hints[k.id] == nil
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                toggle(k)
                title(k)
                Spacer(minLength: 8)
                state(k, missing: missing)
                menu(k, missing: missing)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) { toggle(k); title(k) }
                HStack(spacing: 10) { state(k, missing: missing); menu(k, missing: missing) }
            }
        }
        .contextMenu { actions(k, missing: missing) }
    }

    private func toggle(_ k: ClaudeKey) -> some View {
        Toggle("Use \(k.label)", isOn: Binding(get: { k.enabled }, set: { on in change(k.id) { $0.enabled = on } }))
            .labelsHidden().toggleStyle(.switch).controlSize(.small)
    }

    private func title(_ k: ClaudeKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(k.label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                if let h = hints[k.id], !h.isEmpty {
                    Text(h).font(.system(size: Theme.sz(11), design: .monospaced)).foregroundStyle(.secondary)
                        .accessibilityLabel("Ends in \(h.dropFirst().map(String.init).joined(separator: " "))")
                }
            }
            Text((spent[k.id] ?? 0).usdText + (k.dailyLimit.map { " of \($0.usdText) used today" } ?? " used today"))
                .font(.system(size: Theme.sz(11.5))).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func state(_ k: ClaudeKey, missing: Bool) -> some View {
        Group {
            if missing {
                Label("Key missing", systemImage: "key.slash").foregroundStyle(Theme.brick)
                    .help("This key isn’t in the Keychain on this Mac. Choose Replace Key to add it again.")
            } else if case .checking = checks[k.id] {
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Checking…") }.foregroundStyle(.secondary)
            } else if case .ok(let m) = checks[k.id] {
                Label(m, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.leaf)
            } else if case .failed(let m) = checks[k.id] {
                Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.brick)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: Theme.sz(230), alignment: .trailing)
            } else if !k.enabled {
                Text("Off").foregroundStyle(.secondary)
            } else if let l = k.dailyLimit, (spent[k.id] ?? 0) >= l {
                Label("Limit reached today", systemImage: "pause.circle.fill").foregroundStyle(Theme.marigold)
            } else {
                Label("Ready", systemImage: "key.fill").foregroundStyle(Theme.leaf)
            }
        }
        .font(.system(size: Theme.sz(11.5)))
    }

    private func menu(_ k: ClaudeKey, missing: Bool) -> some View {
        Menu { actions(k, missing: missing) } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Options for \(k.label)")
    }

    @ViewBuilder private func actions(_ k: ClaudeKey, missing: Bool) -> some View {
        Button("Check Key (Free)") { check(k) }.disabled(missing)
        Button("Send a Test Picture (About 1¢ or Less)") { test(k) }.disabled(missing)
        Divider()
        Button("Edit Name and Limit…") { editing = KeyEdit(key: k, isNew: false) }
        Button("Replace Key…") { editing = KeyEdit(key: k, isNew: false, replacing: true) }
        if keys.count > 1 {
            Divider()
            Button("Use Earlier") { move(k, by: -1) }.disabled(keys.first?.id == k.id)
            Button("Use Later") { move(k, by: 1) }.disabled(keys.last?.id == k.id)
        }
        Divider()
        Button("Remove Key…", role: .destructive) { removing = k }
    }

    // MARK: actions

    private func change(_ id: String, _ edit: (inout ClaudeKey) -> Void) {
        var all = store.config.claudeKeys
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        edit(&all[i]); store.config.claudeKeys = all
    }
    private func move(_ k: ClaudeKey, by d: Int) {
        var all = store.config.claudeKeys
        guard let i = all.firstIndex(of: k), all.indices.contains(i + d) else { return }
        all.swapAt(i, i + d); store.config.claudeKeys = all
    }
    private func remove(_ k: ClaudeKey) {
        store.config.removeClaudeKey(k.id)
        hints[k.id] = nil; checks[k.id] = nil; removing = nil
        let id = k.id
        Task.detached { KeyStore.delete(id, service: KeyStore.anthropicService) }
    }
    /// The first key keeps the name older versions and scripts/add-claude-key.sh know.
    private var freeID: String {
        hints[ClaudeKey.firstID] == nil && !keys.contains { $0.id == ClaudeKey.firstID } ? ClaudeKey.firstID : ClaudeKey(label: "").id
    }
    private var suggestedName: String {
        guard !keys.isEmpty else { return "My Claude key" }
        var n = keys.count + 1
        while keys.contains(where: { $0.label == "Key \(n)" }) { n += 1 }
        return "Key \(n)"
    }

    private func check(_ k: ClaudeKey) {
        checks[k.id] = .checking
        let model = store.config.claudeModel
        Task {
            let r: Check = await Task.detached(priority: .userInitiated) {
                guard let s = KeyStore.key(for: k.id, service: KeyStore.anthropicService) else { return .failed("Key missing") }
                do { try await ClaudeClient().verify(model: model, key: s); return .ok("Key works") } catch { return .failed(Self.plain(error, model: model)) }
            }.value
            checks[k.id] = r
        }
    }
    private func test(_ k: ClaudeKey) {
        checks[k.id] = .checking
        let config = store.config
        Task {
            let r: Check = await Task.detached(priority: .userInitiated) {
                do {
                    let t = try await ClaudeClient().test(key: k, config: config, db: Database())
                    return .ok("\(t.result.model.friendlyModel) answered (\(t.usd.usdUnitText))")
                } catch { return .failed(Self.plain(error, model: config.claudeModel)) }
            }.value
            checks[k.id] = r
            spent = await store.side.claudeSpentToday()
        }
    }

    nonisolated static func plain(_ error: Error, model: String) -> String {
        switch error as? GeminiError {
        case .auth(let m)?: m
        case .transport?: "Couldn’t reach Anthropic. Check your internet connection."
        case .overloaded?: "Anthropic is busy right now. Try again in a minute."
        case .rateLimited(_, true, let m)?: m
        case .rateLimited?: "This key is being used too fast. Try again in a minute."
        case .badRequest(let m)? where m.contains("not_found"): "This key can’t use \(model.friendlyModel). Choose another model below."
        case let e?: e.description
        case nil: (error as? AppConfig.NetworkDisabled)?.description ?? error.localizedDescription
        }
    }

    private func refresh() async {
        let ids = store.config.claudeKeys.map(\.id)
        let found = await Task.detached(priority: .userInitiated) {
            ids.reduce(into: [String: String]()) { d, id in
                if let s = KeyStore.key(for: id, service: KeyStore.anthropicService) { d[id] = ClaudeKey.hint(s) }
            }
        }.value
        hints = found
        spent = await store.side.claudeSpentToday()
        loaded = true
    }
}

struct KeyEdit: Identifiable {
    var key: ClaudeKey
    var isNew: Bool
    var replacing = false
    var id: String { key.id }
}

/// Add a key, or change one's name, limit or secret.
struct ClaudeKeySheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let edit: KeyEdit
    let others: [ClaudeKey]
    /// The key as saved, and whether its secret changed.
    let done: (ClaudeKey, Bool) -> Void

    @State private var name = ""
    @State private var secret = ""
    @State private var limited = false
    @State private var limit = 2.0
    @State private var problem: String?
    @State private var canSaveAnyway = false
    @State private var busy = false
    @FocusState private var focus: Field?
    private enum Field { case name, secret }

    private var needsSecret: Bool { edit.isNew || edit.replacing }
    private var trimmed: String { secret.filter { !$0.isWhitespace } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(edit.isNew ? "Add a Claude Key" : edit.replacing ? "Replace “\(edit.key.label)”" : "Edit “\(edit.key.label)”")
                .font(Theme.caption(18, weight: .bold))
            Form {
                TextField("Name", text: $name, prompt: Text("e.g. Personal, Work")).focused($focus, equals: .name)
                if needsSecret {
                    SecureField("API key", text: $secret, prompt: Text("sk-ant-…")).focused($focus, equals: .secret)
                        .onChange(of: secret) { problem = nil; canSaveAnyway = false }
                }
                Toggle("Limit what this key may spend in a day", isOn: $limited)
                if limited {
                    TextField("Daily limit", value: $limit, format: .currency(code: "USD"))
                }
            }
            .formStyle(.columns)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.brick)
                    .font(.system(size: Theme.sz(12))).fixedSize(horizontal: false, vertical: true)
            } else if needsSecret {
                Text("Keepwise asks Anthropic whether the key works before saving it. That is free, and no photo is sent.")
                    .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if edit.isNew {
                    Link("Get a key ↗", destination: URL(string: "https://platform.claude.com/settings/keys")!).font(.system(size: Theme.sz(12)))
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(canSaveAnyway ? "Save Anyway" : edit.isNew ? "Add Key" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || (needsSecret && trimmed.count < 20) || (limited && limit <= 0))
            }
        }
        .padding(22)
        .frame(width: min(460 * max(1, Theme.scale * 0.85), 720))
        .onAppear {
            name = edit.key.label
            limited = edit.key.dailyLimit != nil; limit = edit.key.dailyLimit ?? 2
            focus = needsSecret ? .secret : .name
        }
    }

    private func save() {
        var k = edit.key
        k.label = name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? edit.key.label
        k.dailyLimit = limited ? limit : nil
        guard needsSecret else { done(k, false); dismiss(); return }
        let key = trimmed, model = store.config.claudeModel, force = canSaveAnyway, others = others
        guard key.hasPrefix("sk-ant-") else { problem = "That doesn’t look like a Claude key. They start with “sk-ant-”."; return }
        guard !key.hasPrefix("sk-ant-admin") else { problem = "That is an Admin key, which can’t check photos. Create a normal API key instead."; return }
        busy = true; problem = nil
        Task {
            let (why, retry): (String?, Bool) = await Task.detached(priority: .userInitiated) {
                if let twin = others.first(where: { KeyStore.key(for: $0.id, service: KeyStore.anthropicService) == key }) {
                    return ("This key is already saved as “\(twin.label)”.", false)
                }
                if !force {
                    do { try await ClaudeClient().verify(model: model, key: key) }
                    catch { return (ClaudeKeysSection.plain(error, model: model), true) }
                }
                return KeyStore.save(key, for: k.id, service: KeyStore.anthropicService) ? (nil, false) : ("macOS wouldn’t save the key in your Keychain.", false)
            }.value
            busy = false
            if let why { problem = why; canSaveAnyway = retry; return }
            secret = ""
            done(k, !force); dismiss()
        }
    }
}
