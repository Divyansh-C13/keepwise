import SwiftUI
import KeepwiseCore

/// Checks a pasted key with its service, then keeps it in the Keychain. Used everywhere a key can be added.
enum AIKeySetup {
    struct Problem: Equatable, Sendable {
        let text: String
        /// The service couldn't be asked just now, so the key may well be right.
        var canSaveAnyway = false
    }

    static func clean(_ secret: String) -> String { secret.filter { !$0.isWhitespace } }

    /// Nil once the key is saved. `others` are the keys already there, so the same one isn't added twice.
    static func save(_ key: String, for provider: AIProvider, id: String, others: [(id: String, label: String)], model: String, force: Bool) async -> Problem? {
        if let real = AIProvider.owner(ofKey: key), real != provider {
            return Problem(text: "This is a key for \(real.shortName), not \(provider.shortName).")
        }
        if provider == .claude {
            guard key.hasPrefix("sk-ant-") else { return Problem(text: "That doesn’t look like a Claude key. They start with “sk-ant-”.") }
            guard !key.hasPrefix("sk-ant-admin") else { return Problem(text: "That is an Admin key, which can’t check photos. Create a normal API key instead.") }
        }
        return await Task.detached(priority: .userInitiated) { () -> Problem? in
            let service = provider == .claude ? KeyStore.anthropicService : KeyStore.service
            if let twin = others.first(where: { KeyStore.key(for: $0.id, service: service) == key }) {
                return Problem(text: "This key is already saved as “\(twin.label)”.")
            }
            if !force, let why = await verify(key, for: provider, model: model) { return why }
            return KeyStore.save(key, for: id, service: service) ? nil : Problem(text: "macOS wouldn’t save the key in your Keychain.")
        }.value
    }

    /// Asks the service whether the key works. Free, and no file is sent. Nil when it does.
    static func verify(_ key: String, for provider: AIProvider, model: String) async -> Problem? {
        do {
            if provider == .claude { try await ClaudeClient().verify(model: model, key: key) } else { try await GeminiClient().verify(key: key) }
            return nil
        } catch {
            var refused = false
            if case .auth? = error as? GeminiError { refused = true }
            return Problem(text: provider == .claude ? ClaudeKeysSection.plain(error, model: model) : plainGoogle(error), canSaveAnyway: !refused)
        }
    }

    private static func plainGoogle(_ error: Error) -> String {
        switch error as? GeminiError {
        case .auth?: "Google didn’t accept this key. Copy it again from Google AI Studio."
        case .transport?: "Couldn’t reach Google. Check your internet connection."
        case .overloaded?: "Google is busy right now. Try again in a minute."
        case .rateLimited?: "This key is being used too fast. Try again in a minute."
        case let e?: e.description
        case nil: (error as? AppConfig.NetworkDisabled)?.description ?? error.localizedDescription
        }
    }
}

/// One choice in a list where exactly one is picked.
struct RadioRow<Extra: View>: View {
    let on: Bool
    let symbol: String
    let title: String
    let detail: String
    var badge: String?
    let action: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: Theme.sz(14))).foregroundStyle(on ? AnyShapeStyle(Theme.indigo) : AnyShapeStyle(.secondary))
                    .padding(.top, 1)
                Image(systemName: symbol).font(.system(size: Theme.sz(14))).foregroundStyle(on ? AnyShapeStyle(Theme.indigo) : AnyShapeStyle(.secondary))
                    .frame(width: Theme.sz(20)).padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: Theme.sz(13), weight: on ? .semibold : .regular))
                        if let badge {
                            Text(badge).font(.system(size: Theme.sz(10.5), weight: .semibold)).foregroundStyle(Theme.indigo)
                                .padding(.horizontal, 7).padding(.vertical, 1.5).background(Theme.indigo.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(detail).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
                    extra
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(on ? Theme.indigo.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel([title, badge].compactMap(\.self).joined(separator: ", ")).accessibilityHint(detail)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

extension RadioRow where Extra == EmptyView {
    init(on: Bool, symbol: String, title: String, detail: String, badge: String? = nil, action: @escaping () -> Void) {
        self.init(on: on, symbol: symbol, title: title, detail: detail, badge: badge, action: action) { EmptyView() }
    }
}

/// Everything needed to start with AI on one page: which service, where its key comes from, and a place to paste it.
struct AISetupSheet: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SetupChoice.key) private var choice = ""

    @State private var provider: AIProvider = .gemini
    @State private var secret = ""
    @State private var limit = 5.0
    @State private var problem: AIKeySetup.Problem?
    @State private var busy = false
    @FocusState private var typing: Bool

    private var key: String { AIKeySetup.clean(secret) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Set up AI").font(Theme.caption(21, weight: .bold))
                        Text("Keepwise already finds copies, similar shots and problem photos on this Mac. AI adds descriptions you can search and better suggestions.")
                            .font(.system(size: Theme.sz(12.5))).foregroundStyle(.secondary)
                    }
                    VStack(spacing: 4) {
                        ForEach(AIProvider.allCases, id: \.self) { p in
                            RadioRow(on: provider == p, symbol: p == .gemini ? "gift" : "creditcard", title: p.name, detail: p.dataUse, badge: p.priceNote) { provider = p }
                        }
                    }
                    .accessibilityElement(children: .contain).accessibilityLabel("AI service")
                    step(1, provider == .gemini ? "Get a free key" : "Get a key",
                         provider == .gemini ? "Sign in with a Google account, choose Create API key and copy it."
                            : "Sign in to the Claude Console, create a key and copy it. The account needs some credit first.") {
                        Link(provider == .gemini ? "Open Google AI Studio ↗" : "Open the Claude Console ↗", destination: provider.keyPage)
                            .font(.system(size: Theme.sz(12.5)))
                    }
                    step(2, "Paste it here", "It is kept in the Keychain on this Mac. Keepwise first asks \(provider.company) if it works, which is free and sends no files.") {
                        SecureField("API key", text: $secret, prompt: Text(provider == .gemini ? "Your Gemini key" : "sk-ant-…"))
                            .labelsHidden().textFieldStyle(.roundedBorder).focused($typing).accessibilityLabel("API key")
                            .onSubmit { if key.count >= 20 { save() } }
                            .onChange(of: secret) {
                                problem = nil
                                // Pasted the other service's key: that is the one you mean.
                                if let real = AIProvider.owner(ofKey: key) { provider = real }
                            }
                        if let problem {
                            Label(problem.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.brick)
                                .font(.system(size: Theme.sz(12)))
                        }
                    }
                    if provider == .claude {
                        HStack(alignment: .top, spacing: 12) {
                            step(3, "Choose a daily limit", "Checking stops for the day when it is reached. 0 means no limit.") { EmptyView() }
                            TextField("Daily limit", value: $limit, format: .currency(code: "USD"))
                                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: Theme.sz(90)).accessibilityLabel("Daily limit")
                        }
                    }
                    Label("Keepwise asks before every send. It sends a small preview or the text of a file, with its name, date, camera, rough place and your folder description. Private files stay on this Mac.",
                          systemImage: "hand.raised")
                        .font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 12) {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Not Now") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(problem?.canSaveAnyway == true ? "Save Anyway" : "Check and Save") { save() }
                    .keyboardShortcut(.defaultAction).mainButton().disabled(busy || key.count < 20 || limit < 0)
            }
            .controlSize(.large).padding(16).background(.bar)
        }
        .frame(width: min(640, Theme.sz(520)), height: min(720, Theme.sz(provider == .claude ? 660 : 580)))
        .onAppear { provider = store.config.aiProvider; limit = store.config.claudeDailyBudget }
        .onChange(of: provider) { problem = nil }
    }

    private func step(_ n: Int, _ title: String, _ detail: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(Theme.caption(13, weight: .bold)).foregroundStyle(Theme.indigo)
                .frame(width: Theme.sz(24), height: Theme.sz(24)).background(Theme.indigo.opacity(0.14), in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: Theme.sz(13), weight: .semibold))
                Text(detail).font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
                control()
            }
        }
    }

    private func save() {
        let p = provider, key = key, force = problem?.canSaveAnyway == true, config = store.config
        busy = true; problem = nil
        Task {
            let others = p == .claude ? config.claudeKeys.map { ($0.id, $0.label) } : config.accounts.map { ($0.id, $0.label) }
            let spot = await Task.detached { config.spot(forNew: p) }.value
            if let why = await AIKeySetup.save(key, for: p, id: spot.id, others: others.filter { $0.0 != spot.id }, model: config.claudeModel, force: force) {
                busy = false; problem = why
                return
            }
            if p == .claude { store.config.claudeDailyBudget = limit }
            store.config.add(spot, for: p)
            try? store.config.save()
            choice = SetupChoice.ai
            secret = ""; busy = false
            dismiss()
            store.showToast("\(p.shortName) is ready. Nothing is sent until you choose Check with AI.")
        }
    }
}

/// What you answered on the first screen. Empty until you did.
enum SetupChoice {
    static let key = "setupChoice"
    static let mac = "mac", ai = "ai"
}

/// Opens the AI setup from the first screen, the Welcome Guide, or Check with AI when there is no key yet.
private struct AISetupHost: ViewModifier {
    @Environment(LibraryStore.self) private var store
    @State private var showing = false
    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showing) { AISetupSheet().environment(store).textSizeRoot() }
            .onReceive(NotificationCenter.default.publisher(for: .setUpAI)) { _ in showing = true }
    }
}

extension View {
    func aiSetup() -> some View { modifier(AISetupHost()) }
}
