import SwiftUI
import AppKit
import UniformTypeIdentifiers
import KeepwiseCore

struct SettingsView: View {
    var body: some View {
        TabView {
            DisplaySettings().tabItem { Label("General", systemImage: "slider.horizontal.3") }
            AIProviderSettings().tabItem { Label("AI Assistant", systemImage: "sparkles") }
            PeopleAndProtectionSettings().tabItem { Label("People & Protection", systemImage: "lock.shield") }
            ScanKindsSettings().tabItem { Label("File Types", systemImage: "doc.on.doc") }
            AboutSettings().tabItem { Label("Library & Backups", systemImage: "externaldrive") }
        }
        .tint(Theme.indigo)
    }
}

/// Unified AI setup: shows only the chosen provider's controls, with zero Terminal steps and collapsible Advanced options.
struct AIProviderSettings: View {
    @Environment(LibraryStore.self) private var store
    @State private var hasClaudeKey = false
    @State private var claudeKeyDraft = ""
    @State private var claudeKeyStatus: String?
    @State private var spentToday: Double?
    @State private var testingClaude = false
    @State private var claudeTestResult: String?

    @State private var newID = ""
    @State private var newLabel = ""
    @State private var newKey = ""
    @State private var geminiStatus = ""
    @State private var keyPresent: [String: Bool] = [:]
    @State private var testingGemini = false
    @State private var geminiTestResult: String?
    @State private var removing: Account?
    @State private var showAdvanced = false

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Picker("AI service", selection: $store.config.aiProvider) {
                    ForEach(AIProvider.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Optional cloud AI")
            } footer: {
                Text(store.config.aiProvider == .gemini
                     ? "Gemini uses free Google AI Studio keys and rotates across accounts automatically. Keepwise asks before sending previews. Items marked private are excluded."
                     : "Claude is paid per use with a daily spending limit you choose. Items marked private are excluded. Previews can contain readable text.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
            }

            if store.config.localOnly {
                Text("Local Only is on. Turn it off in General to use cloud services.")
            } else if store.config.aiProvider == .claude {
                claudeSections
            } else {
                geminiSections
            }

            Section {
                DisclosureGroup(store.config.localOnly ? "Advanced sorting thresholds" : "Advanced sorting thresholds & speed", isExpanded: $showAdvanced) {
                    Slider(value: $store.config.keepThreshold, in: 0.05...0.95, step: 0.05) {
                        Text("Keep when score ≥ \(Int((store.config.keepThreshold * 100).rounded()))%")
                    }
                    Slider(value: $store.config.junkThreshold, in: 0.05...0.95, step: 0.05) {
                        Text("Suggest cleanup when score ≤ \(Int((store.config.junkThreshold * 100).rounded()))%")
                    }
                    Text("Anything between these two stays in Review for you to decide.")
                        .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    if !store.config.localOnly {
                        if store.config.aiProvider == .claude {
                            Picker("Thinking effort", selection: $store.config.claudeEffort) {
                                Text("Low (recommended for sorting)").tag("low")
                                Text("Medium").tag("medium")
                                Text("High").tag("high")
                            }
                            Stepper("Parallel requests: \(store.config.claudeConcurrency)", value: Binding(
                                get: { store.config.claudeConcurrency },
                                set: { store.config.claudeConcurrencySetting = $0 }), in: 1...16)
                        } else {
                            Stepper("Parallel requests: \(store.config.concurrency)", value: $store.config.concurrency, in: 1...40)
                            Picker("Preview image size sent", selection: $store.config.imageMaxPixel) {
                                Text("768 px (faster)").tag(768)
                                Text("1024 px (balanced)").tag(1024)
                                Text("1536 px (sharper text)").tag(1536)
                            }
                            LabeledContent("Suggestion model", value: store.config.decisionModel.friendlyModel)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Description fallback order").font(.system(size: Theme.sz(11.5), weight: .medium)).foregroundStyle(.secondary)
                                ForEach(Array(store.config.describeChain.enumerated()), id: \.offset) { i, m in
                                    Text("\(i + 1). \(store.config.limit(m)?.name ?? m)")
                                        .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            await refreshClaudeState()
            await refreshGeminiKeys()
        }
        .onChange(of: store.config.aiProvider) { try? store.config.save() }
        .onChange(of: store.config.claudeModel) { try? store.config.save() }
        .onChange(of: store.config.claudeEffort) { try? store.config.save() }
        .onChange(of: store.config.claudeDailyBudget) { try? store.config.save() }
        .onChange(of: store.config.claudeConcurrencySetting) { try? store.config.save() }
        .onChange(of: store.config.concurrency) { try? store.config.save() }
        .onChange(of: store.config.imageMaxPixel) { try? store.config.save() }
        .onChange(of: store.config.accounts) { try? store.config.save() }
        .onChange(of: store.config.keepThreshold) { _, k in
            if store.config.junkThreshold > k - 0.05 { store.config.junkThreshold = max(0.05, k - 0.05) }
            store.saveConfigAndRecheck()
        }
        .onChange(of: store.config.junkThreshold) { _, j in
            if store.config.keepThreshold < j + 0.05 { store.config.keepThreshold = min(0.95, j + 0.05) }
            store.saveConfigAndRecheck()
        }
        .confirmationDialog("Remove \(removing?.label ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove Account and Delete Key", role: .destructive) {
                if let a = removing {
                    let id = a.id
                    store.config.accounts.removeAll { $0.id == id }
                    try? store.config.save()
                    keyPresent[id] = nil
                    Task.detached { KeyStore.delete(id) }
                }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("Its API key is deleted from the Keychain. You can paste a key again later if needed.")
        }
    }

    @ViewBuilder private var claudeSections: some View {
        @Bindable var store = store
        Section {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Image(systemName: hasClaudeKey ? "checkmark.seal.fill" : "key.slash")
                        .foregroundStyle(hasClaudeKey ? Theme.leaf : Theme.marigold)
                    Text(hasClaudeKey ? "Claude key saved securely in Keychain" : "No Claude key saved yet")
                    Spacer()
                    if hasClaudeKey {
                        Button("Remove Key", role: .destructive) { removeClaudeKey() }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: hasClaudeKey ? "checkmark.seal.fill" : "key.slash")
                            .foregroundStyle(hasClaudeKey ? Theme.leaf : Theme.marigold)
                        Text(hasClaudeKey ? "Claude key saved securely in Keychain" : "No Claude key saved yet")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if hasClaudeKey {
                        Button("Remove Key", role: .destructive) { removeClaudeKey() }
                    }
                }
            }
            HStack(spacing: 8) {
                SecureField(hasClaudeKey ? "Replace saved key…" : "Paste your Claude API key (sk-ant-…)", text: $claudeKeyDraft)
                    .textFieldStyle(.roundedBorder)
                Button("Save Key") { saveClaudeKey() }
                    .disabled(claudeKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).count < 20)
            }
            ViewThatFits(in: .horizontal) {
                HStack {
                    Link("Get a key in Claude Console ↗", destination: URL(string: "https://platform.claude.com/settings/keys")!)
                        .font(.system(size: Theme.sz(12)))
                    Spacer()
                    if let claudeKeyStatus {
                        Text(claudeKeyStatus).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Link("Get a key in Claude Console ↗", destination: URL(string: "https://platform.claude.com/settings/keys")!)
                        .font(.system(size: Theme.sz(12)))
                    if let claudeKeyStatus {
                        Text(claudeKeyStatus).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Claude API key")
        } footer: {
            Text("Your key is stored only in macOS Keychain on this Mac and never written to plain text files.")
                .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
        }

        Section("Claude model") {
            ForEach(ClaudeModels.catalog) { m in
                let selected = store.config.claudeModel == m.id
                Button {
                    store.config.claudeModel = m.id
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(selected ? Theme.indigo : .secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            ViewThatFits(in: .horizontal) {
                                HStack {
                                    Text(m.name).fontWeight(.medium)
                                    if m.id == ClaudeModels.defaultModel {
                                        Text("Recommended").font(.system(size: Theme.sz(10), weight: .semibold))
                                            .padding(.horizontal, 6).padding(.vertical, 1)
                                            .background(Theme.indigo.opacity(0.14), in: Capsule()).foregroundStyle(Theme.indigo)
                                    }
                                    Spacer()
                                    Text(String(format: "$%g / $%g per M", m.input, m.output))
                                        .font(.system(size: Theme.sz(11)).monospacedDigit()).foregroundStyle(.secondary)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    FlowLayout(spacing: 6) {
                                        Text(m.name).fontWeight(.medium)
                                        if m.id == ClaudeModels.defaultModel {
                                            Text("Recommended").font(.system(size: Theme.sz(10), weight: .semibold))
                                                .padding(.horizontal, 6).padding(.vertical, 1)
                                                .background(Theme.indigo.opacity(0.14), in: Capsule()).foregroundStyle(Theme.indigo)
                                        }
                                    }
                                    Text(String(format: "$%g / $%g per M", m.input, m.output))
                                        .font(.system(size: Theme.sz(11)).monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            Text(m.blurb).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }

        Section {
            HStack {
                Text("Daily spending limit")
                Spacer()
                TextField("Daily spending limit", value: $store.config.claudeDailyBudget, format: .currency(code: "USD"))
                    .labelsHidden()
                    .accessibilityLabel("Daily spending limit")
                    .multilineTextAlignment(.trailing).frame(minWidth: 90, maxWidth: Theme.sz(110))
            }
            LabeledContent("Spent today") {
                Text(spentToday.map { String(format: "$%.2f", $0) } ?? "…").monospacedDigit()
            }
            FlowLayout(spacing: 10) {
                Button(testingClaude ? "Testing…" : "Test Key") { runClaudeTest() }
                    .disabled(!hasClaudeKey || testingClaude)
                if let claudeTestResult {
                    Text(claudeTestResult).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("Spending & connection test")
        } footer: {
            Text("Analysis stops automatically for the day once the limit is reached (0 = no limit). Test Key sends one tiny grey square (~1¢) to verify your key and model.")
                .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var geminiSections: some View {
        @Bindable var store = store
        Section {
            if store.config.accounts.isEmpty {
                Text("No Google AI Studio accounts added yet. Paste a free API key below to get started.")
                    .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
            }
            ForEach($store.config.accounts) { $a in
                let has = keyPresent[a.id] ?? false
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Toggle("", isOn: $a.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                            .accessibilityLabel("Enable \(a.label)")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.label).fontWeight(.medium)
                            Text([a.id, a.projectId].compactMap { $0 }.joined(separator: ", "))
                                .font(.system(size: Theme.sz(10.5))).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Label(has ? "Key saved" : "No key", systemImage: has ? "key.fill" : "key.slash")
                            .font(.system(size: Theme.sz(11))).foregroundStyle(has ? Theme.leaf : Theme.brick)
                        Button { removing = a } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("Remove \(a.label)")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Toggle("", isOn: $a.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                                .accessibilityLabel("Enable \(a.label)")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.label).fontWeight(.medium)
                                Text([a.id, a.projectId].compactMap { $0 }.joined(separator: ", "))
                                    .font(.system(size: Theme.sz(10.5))).foregroundStyle(.secondary)
                            }
                        }
                        FlowLayout(spacing: 10) {
                            Label(has ? "Key saved" : "No key", systemImage: has ? "key.fill" : "key.slash")
                                .font(.system(size: Theme.sz(11))).foregroundStyle(has ? Theme.leaf : Theme.brick)
                            Button("Remove", role: .destructive) { removing = a }
                                .accessibilityLabel("Remove \(a.label)")
                        }
                    }
                }
            }
            if !store.config.accounts.isEmpty {
                FlowLayout(spacing: 10) {
                    Button(testingGemini ? "Testing…" : "Test Saved Keys") { runGeminiTest() }
                        .disabled(testingGemini)
                    if let geminiTestResult {
                        Text(geminiTestResult).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } header: {
            Text("Google AI Studio accounts")
        } footer: {
            Text("Free-tier keys are rotated automatically: each request uses the account with the most daily quota left.")
                .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
        }

        Section("Add a free Gemini key") {
            TextField("Short name", text: $newID, prompt: Text("e.g. personal"))
            TextField("Label (optional)", text: $newLabel, prompt: Text("e.g. Gmail address"))
            SecureField("API key", text: $newKey, prompt: Text("Paste key from Google AI Studio"))
            ViewThatFits(in: .horizontal) {
                HStack {
                    Link("Get a free key in Google AI Studio ↗", destination: URL(string: "https://aistudio.google.com/apikey")!)
                        .font(.system(size: Theme.sz(12)))
                    Spacer()
                    if !geminiStatus.isEmpty {
                        Text(geminiStatus).font(.system(size: Theme.sz(11))).foregroundStyle(.secondary)
                    }
                    Button("Save Key") { addGeminiAccount() }
                        .disabled(newID.trimmingCharacters(in: .whitespaces).isEmpty || newKey.trimmingCharacters(in: .whitespacesAndNewlines).count < 25)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Link("Get a free key in Google AI Studio ↗", destination: URL(string: "https://aistudio.google.com/apikey")!)
                        .font(.system(size: Theme.sz(12)))
                    FlowLayout(spacing: 10) {
                        Button("Save Key") { addGeminiAccount() }
                            .disabled(newID.trimmingCharacters(in: .whitespaces).isEmpty || newKey.trimmingCharacters(in: .whitespacesAndNewlines).count < 25)
                        if !geminiStatus.isEmpty {
                            Text(geminiStatus).font(.system(size: Theme.sz(11))).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func refreshClaudeState() async {
        hasClaudeKey = await Task.detached(priority: .userInitiated) { KeyStore.anthropicKey != nil }.value
        spentToday = await store.reader.spendUSD(day: QuotaDay.today, provider: "claude")
    }

    private func saveClaudeKey() {
        let key = claudeKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        claudeKeyStatus = "Saving…"
        Task {
            let ok = await Task.detached(priority: .userInitiated) {
                KeyStore.save(key, for: "default", service: KeyStore.anthropicService)
            }.value
            if ok {
                claudeKeyDraft = ""
                hasClaudeKey = true
                claudeKeyStatus = "Saved to Keychain."
            } else {
                claudeKeyStatus = "Couldn't save to Keychain."
            }
        }
    }

    private func removeClaudeKey() {
        Task {
            await Task.detached(priority: .userInitiated) {
                KeyStore.delete("default", service: KeyStore.anthropicService)
            }.value
            hasClaudeKey = false
            claudeKeyStatus = "Key removed."
        }
    }

    private func runClaudeTest() {
        testingClaude = true; claudeTestResult = nil
        let model = store.config.claudeModel, effort = store.config.claudeEffort
        Task {
            let key = await Task.detached(priority: .userInitiated) { KeyStore.anthropicKey }.value
            guard let key else { hasClaudeKey = false; testingClaude = false; claudeTestResult = "No key saved."; return }
            let msg: String = await Task.detached {
                do {
                    let r = try await ClaudeClient().selfTest(model: model, key: key, effort: effort)
                    let usd = ClaudeModels.cost(model: r.model, input: r.usage.input, output: r.usage.output,
                                                cacheRead: r.usage.cacheRead, cacheWrite: r.usage.cacheWrite)
                    try? Database().addSpend(day: QuotaDay.today, provider: "claude", model: r.model, input: r.usage.input,
                                             output: r.usage.output, cacheRead: r.usage.cacheRead,
                                             cacheWrite: r.usage.cacheWrite, usd: usd)
                    return String(format: "Connected! %@ responded (cost $%.4f).", r.model.friendlyModel, usd)
                } catch { return "Test failed: \(error.localizedDescription)" }
            }.value
            claudeTestResult = msg; testingClaude = false
            spentToday = await store.reader.spendUSD(day: QuotaDay.today, provider: "claude")
        }
    }

    private func refreshGeminiKeys() async {
        let ids = store.config.accounts.map(\.id)
        keyPresent = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: ids.map { ($0, KeyStore.key(for: $0) != nil) })
        }.value
    }

    private func addGeminiAccount() {
        let id = newID.trimmingCharacters(in: .whitespaces)
        let key = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = newLabel.trimmingCharacters(in: .whitespaces)
        geminiStatus = "Saving…"
        Task {
            let ok = await Task.detached(priority: .userInitiated) { KeyStore.save(key, for: id) }.value
            guard ok else { geminiStatus = "Couldn't save to Keychain."; return }
            if let i = store.config.accounts.firstIndex(where: { $0.id == id }) {
                store.config.accounts[i].label = label.isEmpty ? id : label
            } else {
                store.config.accounts.append(Account(id: id, label: label.isEmpty ? id : label))
            }
            try? store.config.save()
            newKey = ""; newID = ""; newLabel = ""; geminiStatus = "Saved \(id)."
            await refreshGeminiKeys()
        }
    }

    private func runGeminiTest() {
        let enabled = store.config.accounts.filter(\.enabled)
        guard !enabled.isEmpty else { geminiTestResult = "Enable at least one account first."; return }
        testingGemini = true; geminiTestResult = nil
        Task {
            let results: [String] = await Task.detached(priority: .userInitiated) {
                var out: [String] = []
                for acct in enabled {
                    guard let key = KeyStore.key(for: acct.id) else {
                        out.append("\(acct.id): no key")
                        continue
                    }
                    var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!)
                    req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
                    req.timeoutInterval = 15
                    do {
                        try AppConfig.requireNetwork()
                        let (_, resp) = try await URLSession.shared.data(for: req)
                        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                        out.append(code == 200 ? "\(acct.id): OK" : "\(acct.id): HTTP \(code)")
                    } catch {
                        out.append("\(acct.id): offline/error")
                    }
                }
                return out
            }.value
            geminiTestResult = results.joined(separator: " · ")
            testingGemini = false
        }
    }
}

/// Combined People, Face Recognition & Protection settings.
struct PeopleAndProtectionSettings: View {
    @Environment(LibraryStore.self) private var store
    @State private var newTag = ""
    @State private var newPerson = ""
    @State private var importNote: String?

    private func importPeople() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Keepwise library to import people from"
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
        panel.directoryURL = store.db.url.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.standardizedFileURL != store.db.url.standardizedFileURL else { importNote = "That's the library you're using now."; return }
        importNote = "Importing people…"
        let targetURL = store.db.url
        Task {
            do {
                let (n, f) = try await Task.detached(priority: .userInitiated) {
                    let other = try Database(url: url, cache: false)
                    let target = try Database(url: targetURL)
                    return try PeopleEngine.importPeople(from: other, into: target)
                }.value
                importNote = "Imported \(n) people with \(f) reference faces. Recognising them in your photos…"
                store.reload(); store.recheck(matchFaces: true)
            } catch {
                importNote = "Couldn't import: \(error.localizedDescription)"
            }
        }
    }

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Protect photos of core family and people close to them", isOn: $store.config.protection.protectImportant)
                Picker("When a protected photo is suggested for cleanup", selection: $store.config.protection.askInsteadOfKeep) {
                    Text("Ask me first (put it in Review)").tag(true)
                    Text("Always keep it").tag(false)
                }
                Toggle("Also protect photos where the person is only suggested", isOn: $store.config.protection.includeSuggestions)
            } header: {
                Text("Family safety")
            } footer: {
                Text("Protected photos are never moved out of the library unless you explicitly include them. Exact copies can still be cleaned up because the original stays safe.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
            }

            Section("Protected people") {
                let known = store.knownNames
                if known.isEmpty {
                    Text("Name faces in Details or on the People page, and they'll appear here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(known, id: \.self) { n in
                    Toggle(isOn: Binding(get: { store.isProtected(person: n) }, set: { store.setProtected($0, person: n) })) {
                        HStack {
                            Text(n)
                            let count = store.people.first { $0.0 == n.lowercased() }?.1 ?? 0
                            let sug = store.suggestedCounts[n.lowercased()] ?? 0
                            Text(sug > 0 ? "\(count) photos, \(sug) suggested" : "\(count) photos")
                                .font(.system(size: Theme.sz(11))).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    TextField("Add a name", text: $newPerson).onSubmit(addPerson)
                    Button("Protect", action: addPerson).disabled(newPerson.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            Section("Protected tags") {
                FlowLayout(spacing: 6) {
                    ForEach(store.config.protection.tags, id: \.self) { t in
                        HStack(spacing: 5) {
                            Text("#\(t)")
                            Button {
                                store.config.protection.tags.removeAll { $0 == t }
                                store.saveConfigAndRecheck()
                            } label: {
                                Image(systemName: "xmark").font(.system(size: Theme.sz(9), weight: .bold))
                                    .frame(width: 18, height: 18).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove protected tag \(t)")
                        }
                        .font(.system(size: Theme.sz(12), weight: .medium)).foregroundStyle(.white)
                        .padding(.leading, 9).padding(.trailing, 4).padding(.vertical, 3)
                        .background(Theme.indigo, in: Capsule())
                    }
                }
                HStack {
                    TextField("Add a tag", text: $newTag).onSubmit(addTag)
                    Button("Add", action: addTag).disabled(newTag.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            Section {
                Picker("Face recognition model", selection: Binding(
                    get: { store.config.faceModelSetting ?? "" },
                    set: { newValue in
                        if newValue.isEmpty || FaceEmbedder.isInstalled(newValue) {
                            store.config.faceModelSetting = newValue.isEmpty ? nil : newValue
                        }
                    })) {
                    Text("Automatic (best installed)").tag("")
                    ForEach(FaceEmbedder.catalog) { m in
                        let installed = FaceEmbedder.isInstalled(m.id)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title + (installed ? "" : " — not installed"))
                            Text(m.summary).font(.system(size: Theme.sz(11))).foregroundStyle(.secondary)
                        }
                        .tag(m.id)
                        .disabled(!installed)
                    }
                }
                .pickerStyle(.radioGroup)
                Button("Import People from Another Library…", action: importPeople)
                if let importNote { Text(importNote).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary) }
            } header: {
                Text("On-device face recognition")
            } footer: {
                Text("Runs completely on this Mac — no faces are ever uploaded. Switching models re-reads faces once automatically.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: store.config.faceModelSetting) { try? store.config.save(); store.recheck(matchFaces: true) }
        .onChange(of: store.config.protection.protectImportant) { store.saveConfigAndRecheck() }
        .onChange(of: store.config.protection.askInsteadOfKeep) { store.saveConfigAndRecheck() }
        .onChange(of: store.config.protection.includeSuggestions) { store.saveConfigAndRecheck() }
    }

    private func addTag() {
        let t = newTag.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !t.isEmpty, !store.config.protection.tags.contains(where: { $0.lowercased() == t.lowercased() }) else { newTag = ""; return }
        store.config.protection.tags.append(t); newTag = ""
        store.saveConfigAndRecheck()
    }

    private func addPerson() {
        let n = newPerson.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        store.setProtected(true, person: n); newPerson = ""
    }
}

/// Which kinds of file a scan picks up (always keeps at least one type enabled).
struct ScanKindsSettings: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        Form {
            Section {
                ForEach(MediaKind.allCases, id: \.self) { k in
                    let isOnly = store.config.scanKinds.count == 1 && store.config.scanKinds.contains(k)
                    Toggle(isOn: Binding(
                        get: { store.config.scanKinds.contains(k) },
                        set: { on in
                            var s = store.config.scanKinds
                            if on { s.insert(k) } else if s.count > 1 { s.remove(k) }
                            store.config.scanKinds = s
                            try? store.config.save()
                        })) {
                        HStack(spacing: 10) {
                            Image(systemName: k.symbol).foregroundStyle(k.tint).frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(k.title)
                                Text(k.detail).font(.system(size: Theme.sz(11))).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let n = store.kindCounts.first(where: { $0.0 == k })?.1 {
                                Text("\(n.formatted()) in library").font(.system(size: Theme.sz(11)).monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(isOnly)
                }
            } header: {
                Text("Scan these kinds of file")
            } footer: {
                Text("Documents, spreadsheets, presentations and text can be reviewed by AI just like photos. Audio, archives and installers are judged privately on this Mac. At least one file type must stay selected.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Library storage, thumbnail cache management, and one-click backup restore.
struct AboutSettings: View {
    @Environment(LibraryStore.self) private var store
    @State private var backups: [(url: URL, name: String, date: Date)] = []
    @State private var cacheBytes: Int64?
    @State private var clearingCache = false
    @State private var restoring: (url: URL, name: String, date: Date)?
    @State private var restoreStatus: String?
    @State private var lastSnapshot: String?
    @State private var checkingBackup = false
    @AppStorage("restoreOnLaunch." + Keepwise.defaultDatabaseURL.path) private var pendingRestore = ""

    private func chooseSnapshotFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.message = "Choose a folder for the daily copy of your library (for example inside Google Drive)"
        p.prompt = "Use This Folder"
        if p.runModal() == .OK, let u = p.url {
            store.config.snapshotCopyFolder = u.path
            try? store.config.save()
        }
    }

    private func loadLastSnapshot() {
        let dir = store.db.url.deletingLastPathComponent().appendingPathComponent("backups/nightly")
        let newest = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { ($0.hasPrefix("keepwise-nightly-") || $0.hasPrefix(Keepwise.Legacy.nightlyPrefix)) && $0.hasSuffix(".sqlite") }
            .max { Maintenance.snapshotStamp($0) < Maintenance.snapshotStamp($1) }
        lastSnapshot = newest.map(Maintenance.snapshotStamp)
    }

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Where your library lives") {
                LabeledContent("Database") { pathText(Keepwise.defaultDatabaseURL) }
                LabeledContent("Settings") { pathText(AppConfig.url) }
                Button("Show Data Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Keepwise.supportDirectory]) }
            }

            Section {
                LabeledContent("Last snapshot") { Text(lastSnapshot ?? "Not yet (made once a day)").foregroundStyle(.secondary) }
                LabeledContent("Also copy it to") {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            if let f = store.config.snapshotCopyFolder { pathText(URL(fileURLWithPath: f)) } else { Text("Nowhere else").foregroundStyle(.secondary) }
                            Button(store.config.snapshotCopyFolder == nil ? "Choose Folder…" : "Change…") { chooseSnapshotFolder() }
                            if store.config.snapshotCopyFolder != nil {
                                Button("Stop Copying") {
                                    store.config.snapshotCopyFolder = nil
                                    try? store.config.save()
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            if let f = store.config.snapshotCopyFolder { pathText(URL(fileURLWithPath: f)) } else { Text("Nowhere else").foregroundStyle(.secondary) }
                            FlowLayout(spacing: 8) {
                                Button(store.config.snapshotCopyFolder == nil ? "Choose Folder…" : "Change…") { chooseSnapshotFolder() }
                                if store.config.snapshotCopyFolder != nil {
                                    Button("Stop Copying") {
                                        store.config.snapshotCopyFolder = nil
                                        try? store.config.save()
                                    }
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Daily snapshot")
            } footer: {
                Text("Once a day Keepwise keeps a copy of your library (choices, AI results, people), the newest 7 days. Choose a folder that Google Drive or iDrive backs up, and a copy also leaves this Mac. Your photos are not copied, only the library.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Recognise folders after you rename or move them", isOn: $store.config.folderMarkers)
            } header: {
                Text("Folders you add")
            } footer: {
                Text("Keepwise leaves one small hidden file in each folder you add (in a folder named .keepwise). It holds only a random number, nothing about your photos. It is never written on FAT drives, which TVs and cameras use, or on locked drives. Turning this off doesn't delete files already written.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Thumbnail cache")
                        Text(cacheBytes.map { $0 > 0 ? "\($0.bytesText) on disk (auto-capped at 500 MB)" : "Empty" } ?? "Calculating…")
                            .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(clearingCache ? "Clearing…" : "Clear Cache") {
                        clearingCache = true
                        Task {
                            await ThumbnailStore.shared.clearDiskCache()
                            cacheBytes = await ThumbnailStore.shared.cacheSizeBytes()
                            clearingCache = false
                        }
                    }
                    .disabled(clearingCache || (cacheBytes ?? 0) == 0)
                }
            } header: {
                Text("Storage & speed")
            } footer: {
                Text("Clearing the thumbnail cache frees disk space immediately. Previews are rebuilt automatically as you browse.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
            }

            Section {
                if !pendingRestore.isEmpty {
                    Text("Restore scheduled for the next launch. Close other Keepwise apps and MCP clients, then quit and reopen Keepwise.")
                    Button("Cancel Scheduled Restore") {
                        UserDefaults.standard.removeObject(forKey: "restoreOnLaunch." + Keepwise.defaultDatabaseURL.path)
                        restoreStatus = nil
                    }
                }
                if backups.isEmpty {
                    Text("None yet. A safety copy is saved automatically before each scan, re-check or move.").foregroundStyle(.secondary)
                } else {
                    ForEach(backups, id: \.url) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(reason(item.name)).fontWeight(.medium)
                                Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore…") { restoring = item }
                                .controlSize(.small)
                                .disabled(checkingBackup || !pendingRestore.isEmpty || store.jobs?.running == true)
                        }
                    }
                }
                if let restoreStatus {
                    Text(restoreStatus).font(.system(size: Theme.sz(11.5))).foregroundStyle(Theme.indigo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Safety copies")
            } footer: {
                Text("Restoring a safety copy saves a backup of your current library first, then brings back the older choices and notes. Original photos on disk are never touched.")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
            }

            Section {
                Text("Original photos and files are never edited or deleted. Use Activity & Recovery to put moved files back. Recover trashed files in Finder before emptying Trash. The command-line tool and MCP server share this database.")
                    .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: store.config.snapshotCopyFolder) { try? store.config.save() }
        .onChange(of: store.config.folderMarkers) { try? store.config.save() }
        .task {
            loadLastSnapshot()
            await loadBackups()
            cacheBytes = await ThumbnailStore.shared.cacheSizeBytes()
        }
        .confirmationDialog("Restore safety copy from \(restoring?.date.formatted(date: .abbreviated, time: .shortened) ?? "")?",
                            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                            presenting: restoring) { item in
            Button("Restore on Next Launch", role: .destructive) { restoreBackup(item.url) }
            Button("Cancel", role: .cancel) { restoring = nil }
        } message: { _ in
            Text("Quit and reopen Keepwise to restore. It will verify this copy and back up your current library first. The restore stops if another Keepwise process is using the library.")
        }
    }

    private func pathText(_ url: URL) -> some View {
        Text(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(url.path)
    }

    private func reason(_ file: String) -> String {
        if file.contains("nightly") { return "Daily snapshot" }
        if file.contains("before-scan") { return "Before a scan" }
        if file.contains("before-reanalyse") { return "Before AI re-check" }
        if file.contains("before-move") { return "Before moving files" }
        if file.contains("before-restore") { return "Before a restore" }
        if file.contains("before-remove") { return "Before removing a folder" }
        return "Safety copy"
    }

    private func loadBackups() async {
        let dir = Keepwise.defaultDatabaseURL.deletingLastPathComponent().appendingPathComponent("backups")
        backups = await Task.detached(priority: .utility) {
            let files = [dir, dir.appendingPathComponent("nightly"), dir.appendingPathComponent("before-restore")].flatMap { folder in
                (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
            }
            return files.filter { $0.pathExtension == "sqlite" }
                .compactMap { u in (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { (u, u.lastPathComponent, $0) } }
                .sorted { $0.date > $1.date }
        }.value
    }

    private func restoreBackup(_ backupURL: URL) {
        checkingBackup = true
        restoreStatus = "Checking the safety copy…"
        Task {
            defer { checkingBackup = false }
            do {
                try await Task.detached(priority: .userInitiated) { try LibraryRecovery.validate(backupURL) }.value
                pendingRestore = backupURL.path
                restoreStatus = nil
            } catch {
                restoreStatus = "Couldn’t schedule restore. \(error.localizedDescription)"
            }
        }
    }
}
