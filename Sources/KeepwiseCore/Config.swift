import Foundation
import Security

public struct ModelLimit: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var rpm: Int
    public var tpm: Int
    public var rpd: Int
}

public struct Account: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var label: String
    public var projectId: String?
    public var enabled = true
    public init(id: String, label: String, projectId: String? = nil, enabled: Bool = true) {
        self.id = id; self.label = label; self.projectId = projectId; self.enabled = enabled
    }

    /// A short id made from the name you typed: it names the Keychain entry, so it has to be new and stay the same.
    public static func newID(for label: String, taken: [String]) -> String {
        let words = label.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-")
        let base = words.isEmpty ? "key" : String(words.prefix(24))
        var id = base, n = 2
        while taken.contains(id) { id = "\(base)-\(n)"; n += 1 }
        return id
    }
    /// The id and project, when they say more than the name.
    public var detail: String? {
        let parts = [Account.newID(for: label, taken: []) == id ? nil : id, projectId].compactMap { $0 }.filter { $0 != label }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// App settings, stored as JSON in Application Support. Limits come from AI Studio's Rate Limit page (free tier).
public struct AppConfig: Codable, Sendable {
    /// Optional keys keep legacy settings files decodable. Place lookup is always opt-in.
    public var localOnlySetting: Bool?
    public var lookupPlacesSetting: Bool?
    public var localOnly: Bool {
        get { localOnlySetting ?? false }
        set { localOnlySetting = newValue }
    }
    public var lookupPlaces: Bool {
        get { !localOnly && (lookupPlacesSetting ?? false) }
        set { lookupPlacesSetting = newValue }
    }

    private static func readSavedForGate() throws -> AppConfig {
        let target = url
        do {
            let data = try Data(contentsOf: target)
            return try JSONDecoder().decode(Self.self, from: data)
        } catch let err as NSError where (err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError)
            || (err.domain == NSPOSIXErrorDomain && err.code == Int(ENOENT)) {
            return AppConfig()
        } catch {
            throw NetworkDisabled()
        }
    }

    /// Recheck at the network boundary so another process can turn off cloud work during a batch.
    public static func requireNetwork() throws {
        let saved = try readSavedForGate()
        guard !saved.localOnly else { throw NetworkDisabled() }
    }

    /// Place lookup requires both cloud access (`!localOnly`) and the opt-in `lookupPlaces` toggle.
    public static func requirePlaceLookup() throws {
        let saved = try readSavedForGate()
        guard !saved.localOnly else { throw NetworkDisabled() }
        guard saved.lookupPlaces else { throw PlaceLookupDisabled() }
    }

    public struct NetworkDisabled: LocalizedError, CustomStringConvertible {
        public init() {}
        public var description: String { "Cloud access is off or privacy settings could not be read. Check Settings → General." }
        public var errorDescription: String? { description }
    }

    public struct PlaceLookupDisabled: LocalizedError, CustomStringConvertible {
        public init() {}
        public var description: String { "Place name lookup is off. Turn on \"Look up place names\" in Settings → General." }
        public var errorDescription: String? { description }
    }

    public var accounts: [Account] = []
    public init() {}
    public var models: [ModelLimit] = AppConfig.freeTierModels
    public var decisionModel = "gemini-decision-2"
    /// Tried in order; on overload/quota the next one is used.
    public var describeChain = ["gemma-4-31b-it", "gemma-4-26b-a4b-it", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite"]
    public var embeddingModel = "gemini-embedding-2"
    public var imageMaxPixel = 1024
    public var concurrency = 10
    /// Verdict thresholds on Decision 1 probabilities.
    public var keepThreshold = 0.70
    public var junkThreshold = 0.30
    /// Optional so settings files written by older versions still load.
    public var protectionSettings: ProtectionSettings?
    /// Which AI writes decisions and descriptions: "gemini" (default) or "claude".
    public var aiProviderSetting: String?
    public var aiProvider: AIProvider {
        get { aiProviderSetting.flatMap(AIProvider.init(rawValue:)) ?? .gemini }
        set { aiProviderSetting = newValue == .gemini ? nil : newValue.rawValue }
    }
    /// Claude model id (see ClaudeModels.catalog). Nil: ClaudeModels.defaultModel.
    public var claudeModelSetting: String?
    public var claudeModel: String {
        get { claudeModelSetting ?? ClaudeModels.defaultModel }
        set { claudeModelSetting = newValue == ClaudeModels.defaultModel ? nil : newValue }
    }
    /// Claude keys added in Settings (names and limits only; see ClaudeKeys.swift). Nil: just the first one.
    public var claudeKeysSetting: [ClaudeKey]?
    public var claudeShareKeysSetting: Bool?
    /// Names of keys you removed, so past use still says whose it was.
    public var claudeRemovedKeys: [String: String]?
    /// Claude effort: low (default, enough for sorting), medium or high.
    public var claudeEffortSetting: String?
    public var claudeEffort: String {
        get { claudeEffortSetting ?? "low" }
        set { claudeEffortSetting = newValue == "low" ? nil : newValue }
    }
    /// Claude runs stop for the day once this much (US$) has been spent today. Nil: $5. 0: no limit.
    public var claudeDailyBudgetSetting: Double?
    public var claudeDailyBudget: Double {
        get { max(0, claudeDailyBudgetSetting ?? 5) }
        set {
            let clamped = max(0, newValue)
            claudeDailyBudgetSetting = clamped == 5 ? nil : clamped
        }
    }
    /// A folder that also gets the nightly snapshot of the library (e.g. one Google Drive or iDrive syncs). Nil: none.
    public var snapshotCopyFolder: String?
    /// Leave a small hidden `.keepwise` file in each folder you add, so a renamed or moved folder is recognised.
    /// Nil: on. Never written on FAT drives or read-only drives.
    public var folderMarkersSetting: Bool?
    public var folderMarkers: Bool {
        get { folderMarkersSetting ?? true }
        set { folderMarkersSetting = newValue ? nil : false }
    }
    /// Parallel Claude requests. Nil: 4.
    public var claudeConcurrencySetting: Int?
    public var claudeConcurrency: Int { max(1, min(claudeConcurrencySetting ?? 4, 16)) }
    /// Face-recognition model id (see FaceEmbedder.catalog). Nil: the best one installed.
    public var faceModelSetting: String?
    /// Kinds of file to scan (raw values of MediaKind). Nil: everything.
    public var scanKindsSetting: [String]?
    public var scanKinds: Set<MediaKind> {
        get { scanKindsSetting.map { Set($0.compactMap(MediaKind.init(rawValue:))) } ?? Set(MediaKind.allCases) }
        set { scanKindsSetting = newValue.count == MediaKind.allCases.count ? nil : newValue.map(\.rawValue).sorted() }
    }
    public var protection: ProtectionSettings {
        get { protectionSettings ?? ProtectionSettings() }
        set { protectionSettings = newValue }
    }

    public static let freeTierModels: [ModelLimit] = [
        .init(id: "gemini-decision-2", name: "Gemini Decision 2", rpm: 200, tpm: 50_000, rpd: 10_000),
        .init(id: "gemini-decision-1", name: "Gemini Decision 1", rpm: 200, tpm: 50_000, rpd: 10_000),
        .init(id: "gemma-4-31b-it", name: "Gemma 4 31B", rpm: 30, tpm: 16_000, rpd: 14_400),
        .init(id: "gemma-4-26b-a4b-it", name: "Gemma 4 26B", rpm: 30, tpm: 16_000, rpd: 14_400),
        .init(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash Lite", rpm: 15, tpm: 250_000, rpd: 500),
        .init(id: "gemini-3.1-flash-lite", name: "Gemini 3.1 Flash Lite", rpm: 15, tpm: 250_000, rpd: 500),
        .init(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", rpm: 5, tpm: 250_000, rpd: 20),
        .init(id: "gemini-embedding-2", name: "Gemini Embedding 2", rpm: 100, tpm: 30_000, rpd: 1_000),
    ]

    public func limit(_ model: String) -> ModelLimit? { models.first { $0.id == model } }

    /// Decision 2 replaced Decision 1 (same questions and answers, a bit quicker and surer). Settings saved before
    /// the switch still name Decision 1 and lack its limits: move them over.
    public mutating func upgradeDecisionModel() {
        if let d1 = models.firstIndex(where: { $0.id == "gemini-decision-1" }), !models.contains(where: { $0.id == "gemini-decision-2" }) {
            var d2 = models[d1]; d2.id = "gemini-decision-2"; d2.name = "Gemini Decision 2"
            models.insert(d2, at: d1)
        } else if !models.contains(where: { $0.id == "gemini-decision-2" }) {
            models.insert(AppConfig.freeTierModels[0], at: 0)
        }
        if decisionModel == "gemini-decision-1" { decisionModel = "gemini-decision-2" }
    }

    private static let urlLock = NSLock()
    nonisolated(unsafe) private static var _urlOverride: URL?
    package static var urlOverride: URL? {
        get { urlLock.lock(); defer { urlLock.unlock() }; return _urlOverride }
        set { urlLock.lock(); defer { urlLock.unlock() }; _urlOverride = newValue }
    }

    public static var url: URL {
        if let override = urlOverride { return override }
        return Keepwise.supportDirectory.appendingPathComponent("config.json")
    }

    public static func load() -> AppConfig {
        let target = url
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
            do {
                let d = try Data(contentsOf: target)
                do {
                    var c = try JSONDecoder().decode(AppConfig.self, from: d)
                    c.upgradeDecisionModel()
                    return c
                } catch {
                    // Never overwrite a settings file we can't decode: keep a copy and fail closed (localOnly = true).
                    let f = DateFormatter()
                    f.locale = Locale(identifier: "en_US_POSIX")
                    f.dateFormat = "yyyyMMdd-HHmmss"
                    let backup = target.deletingLastPathComponent()
                        .appendingPathComponent("config.unreadable-\(f.string(from: Date()))-\(UUID().uuidString.prefix(4)).json")
                    try? d.write(to: backup, options: .atomic)
                    var safe = AppConfig()
                    safe.localOnlySetting = true
                    safe.lookupPlacesSetting = false
                    return safe
                }
            } catch {
                // Settings file exists but couldn't be read (e.g. permissions): do not overwrite, fail closed.
                var safe = AppConfig()
                safe.localOnlySetting = true
                safe.lookupPlacesSetting = false
                return safe
            }
        }
        var c = AppConfig()
        // First run: pick up accounts set up in ~/Keepwise/config/accounts.json (or ~/PhotoSense/… from before the rename).
        let legacy = ["Keepwise", "PhotoSense"].map { fm.homeDirectoryForCurrentUser.appendingPathComponent("\($0)/config/accounts.json") }
            .first { fm.fileExists(atPath: $0.path) } ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Keepwise/config/accounts.json")
        if let d = try? Data(contentsOf: legacy),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let accts = j["accounts"] as? [[String: Any]] {
            c.accounts = accts.compactMap { a in
                guard let id = a["id"] as? String else { return nil }
                return Account(id: id, label: (a["google_account"] as? String) ?? id, projectId: a["project_id"] as? String)
            }
        }
        try? c.save()
        return c
    }

    public func save() throws {
        let target = AppConfig.url
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: target, options: .atomic)
    }
}

public enum AIProvider: String, Codable, Sendable, CaseIterable {
    case gemini, claude
    public var name: String { self == .gemini ? "Google Gemini" : "Anthropic Claude" }
    public var shortName: String { self == .gemini ? "Gemini" : "Claude" }
    public var company: String { self == .gemini ? "Google" : "Anthropic" }
    /// Where you make a key.
    public var keyPage: URL { URL(string: self == .gemini ? "https://aistudio.google.com/apikey" : "https://platform.claude.com/settings/keys")! }
    public var priceNote: String { self == .gemini ? "Free key" : "Paid per use" }
    /// What the service may do with what it is sent (Gemini API terms of 23 March 2026; Anthropic commercial terms).
    public var dataUse: String {
        self == .gemini
            ? "Free every day, up to Google’s limit. With a free key, Google may use what you send to improve its products, and people there may see it. Google says it doesn’t with a paid key."
            : "You pay Anthropic for what you use and set a daily limit. Anthropic doesn’t train its models on what you send unless you allow it."
    }
    /// Whose key this is, when its beginning gives it away.
    public static func owner(ofKey key: String) -> AIProvider? {
        key.hasPrefix("sk-ant-") ? .claude : key.hasPrefix("AIza") ? .gemini : nil
    }
}

/// Who and what must never be junked without asking.
public struct ProtectionSettings: Codable, Sendable, Equatable {
    /// Names (as shown in People) whose photos are protected, e.g. family.
    public var people: [String] = []
    /// Your tags that protect a photo.
    public var tags: [String] = ["family", "keep", "important"]
    /// true: a protected photo that looks like junk goes to Review (ask me). false: it is kept.
    public var askInsteadOfKeep = true
    /// Also protect photos where a protected person is only a face-match suggestion (safer).
    public var includeSuggestions = true
    /// Protect photos of core family and people close to them (nil = yes).
    public var protectImportantSetting: Bool?
    public var protectImportant: Bool {
        get { protectImportantSetting ?? true }
        set { protectImportantSetting = newValue }
    }
    public init() {}
}

/// Gemini API keys live in the macOS Keychain (service "Keepwise.gemini", account = account id).
/// Items are read and written through Apple's `/usr/bin/security` tool: the items' access list trusts that
/// tool, so the app, CLI and MCP server all get the key without a Keychain prompt after every rebuild.
public enum KeyStore {
    /// `KEEPWISE_KEYCHAIN` gives a development copy its own names, so trying out Settings can't touch your real keys.
    private static let prefix = ProcessInfo.processInfo.environment["KEEPWISE_KEYCHAIN"].flatMap { $0.isEmpty ? nil : $0 } ?? "Keepwise"
    public static let service = prefix + ".gemini"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String] = [:]

    /// Claude (Anthropic) keys: service "Keepwise.anthropic", account = ClaudeKey.id. Added in Settings or with
    /// scripts/add-claude-key.sh, and never printed or logged.
    public static let anthropicService = prefix + ".anthropic"

    public static func key(for account: String, service: String = KeyStore.service) -> String? {
        lock.lock(); defer { lock.unlock() }
        let ck = service + "\u{1}" + account
        if let k = cache[ck] { return k }
        // Keys saved before the rename live under "PhotoSense.…": read them there when the new name has none.
        var out = run(["find-generic-password", "-s", service, "-a", account, "-w"])
        if out?.status != 0, let old = legacy(service) {
            out = run(["find-generic-password", "-s", old, "-a", account, "-w"])
        }
        guard let out, out.status == 0 else { return nil }
        let k = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return nil }
        cache[ck] = k
        return k
    }

    public static func invalidateCache(service: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let service {
            cache = cache.filter { !$0.key.hasPrefix(service + "\u{1}") }
        } else {
            cache.removeAll()
        }
    }

    @discardableResult
    public static func save(_ key: String, for account: String, service: String = KeyStore.service) -> Bool {
        lock.lock(); defer { lock.unlock() }
        cache[service + "\u{1}" + account] = nil
        _ = run(["delete-generic-password", "-s", service, "-a", account])
        let label = service == anthropicService ? "Keepwise Claude API key" : "Keepwise Gemini key (\(account))"
        // -w as the last argument makes `security` read the secret from stdin, so it never appears in a process list.
        let ok = run(["add-generic-password", "-s", service, "-a", account, "-l", label, "-w"],
                     stdin: key + "\n" + key + "\n")?.status == 0
        if ok { cache[service + "\u{1}" + account] = key }
        return ok
    }

    public static func delete(_ account: String, service: String = KeyStore.service) {
        lock.lock(); defer { lock.unlock() }
        cache[service + "\u{1}" + account] = nil
        for name in names(service) { _ = run(["delete-generic-password", "-s", name, "-a", account]) }
    }

    /// Every name a key of this service may be saved under. Removing one has to clear them all: key(for:) also reads
    /// the name from before the rename, so a key left there would seem to come back.
    package static func names(_ service: String) -> [String] { [service] + (legacy(service).map { [$0] } ?? []) }

    private static func legacy(_ service: String) -> String? {
        service.hasPrefix("Keepwise.") ? Keepwise.Legacy.keychainPrefix + service.dropFirst("Keepwise.".count) : nil
    }

    private static func run(_ args: [String], stdin: String? = nil) -> (status: Int32, stdout: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = args
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        let inp = Pipe()
        if stdin != nil { p.standardInput = inp }
        do { try p.run() } catch { return nil }
        if let stdin { inp.fileHandleForWriting.write(Data(stdin.utf8)); try? inp.fileHandleForWriting.close() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
