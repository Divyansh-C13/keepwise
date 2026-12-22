import AppKit
import KeepwiseCore
import Observation

/// Looks for a newer Keepwise once a day, downloads and verifies it in the background, and swaps it in when you quit
/// or choose Restart. It never interrupts a scan, an AI check or a move.
@MainActor @Observable
final class Updater {
    static let shared = Updater()

    enum Phase: Equatable {
        case idle, checking, upToDate
        /// `why` is set when this copy can't replace itself: the button then opens the download page.
        case available(AppUpdate, why: String?)
        case downloading(AppUpdate, Double)
        case ready(AppUpdate)
        case failed(String)

        var update: AppUpdate? {
            switch self {
            case .available(let u, _), .downloading(let u, _), .ready(let u): u
            default: nil
            }
        }
    }
    private(set) var phase = Phase.idle
    /// Set on the first launch after an update.
    private(set) var justUpdated: (version: String, notes: String)?

    static let current = AppVersion(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") ?? AppVersion("0")!

    private enum Key { static let checks = "updateChecks", installs = "updateInstalls", last = "updateLastCheck", skipped = "updateSkipped", ran = "updateLastRun", notes = "updateNotes" }
    private let defaults = UserDefaults.standard

    var checksAutomatically: Bool = UserDefaults.standard.object(forKey: Key.checks) as? Bool ?? true {
        didSet { defaults.set(checksAutomatically, forKey: Key.checks); if checksAutomatically { checkIfDue() } }
    }
    var installsAutomatically: Bool = UserDefaults.standard.object(forKey: Key.installs) as? Bool ?? true {
        didSet {
            defaults.set(installsAutomatically, forKey: Key.installs)
            if installsAutomatically, case .available(let u, nil) = phase { download(u, asked: false) }
        }
    }
    private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: Key.last) as? Date
    /// Local Only promises that nothing leaves this Mac, so only a check you ask for goes out.
    var pausedByLocalOnly: Bool { AppConfig.load().localOnly }

    private var fresh: URL?
    private var workspace: URL?
    private var work: Task<Void, Never>?
    private var timer: Timer?

    // MARK: checking

    func start() {
        guard timer == nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let version = Self.current.description
        if let ran = defaults.string(forKey: Key.ran), let before = AppVersion(ran), before < Self.current {
            justUpdated = (version, defaults.string(forKey: Key.notes) ?? "")
        }
        defaults.set(version, forKey: Key.ran)
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        Task { try? await Task.sleep(for: .seconds(5)); checkIfDue() }
    }

    private func checkIfDue() {
        guard checksAutomatically, !pausedByLocalOnly, phase.update == nil, phase != .checking else { return }
        if let lastCheck, abs(lastCheck.timeIntervalSinceNow) < 86_400 { return }
        check(asked: false)
    }

    /// `asked`: from the menu or Settings, so the answer is always shown.
    func check(asked: Bool = true) {
        switch phase {
        case .checking, .downloading, .ready: return
        default: break
        }
        phase = .checking
        work = Task {
            do {
                let found = try await fetch(asked: asked)
                lastCheck = Date()
                defaults.set(lastCheck, forKey: Key.last)
                guard let (update, verified) = found, update.isNewer(than: Self.current),
                      asked || (update.runsOnThisMac && defaults.string(forKey: Key.skipped) != update.version) else { phase = .upToDate; return }
                guard update.runsOnThisMac else { phase = .available(update, why: "It needs macOS \(update.minimumSystem) or later."); return }
                let why = UpdateInstaller.obstacle(app: Bundle.main.bundleURL, version: Self.current)
                    ?? (verified ? nil : "Download it from the Keepwise page and replace the copy in your Applications folder.")
                phase = .available(update, why: why)
                if why == nil, installsAutomatically { download(update, asked: asked) }
            } catch is CancellationError { phase = .idle } catch {
                // Offline is normal: an automatic check just tries again in an hour.
                phase = asked ? .failed(Self.words(error)) : .idle
            }
        }
    }

    private func session(asked: Bool) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.httpAdditionalHeaders = ["User-Agent": "Keepwise"]
        // On a phone hotspot or in Low Data Mode, wait until you ask.
        c.allowsExpensiveNetworkAccess = asked
        c.allowsConstrainedNetworkAccess = asked
        return URLSession(configuration: c)
    }

    private func fetch(asked: Bool) async throws -> (AppUpdate, Bool)? {
        let s = session(asked: asked)
        defer { s.finishTasksAndInvalidate() }
        let (data, response) = try await s.data(from: Source.feed)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status == 404 { return nil }   // a release from before Keepwise could update itself
        guard status == 200, data.count < 1_000_000 else { throw URLError(.badServerResponse) }
        return try AppUpdate.read(data, trusting: Source.keys)
    }

    // MARK: downloading

    func download(_ update: AppUpdate, asked: Bool = true) {
        if case .downloading = phase { return }
        phase = .downloading(update, 0)
        work = Task {
            var folder: URL?
            do {
                let app = Bundle.main.bundleURL
                let space = try UpdateInstaller.workspace(for: app)
                folder = space
                let s = session(asked: asked)
                defer { s.finishTasksAndInvalidate() }
                let watcher = ProgressWatcher { [weak self] done in
                    Task { @MainActor in if case .downloading = self?.phase { self?.phase = .downloading(update, done) } }
                }
                let (file, response) = try await s.download(from: Source.download(update), delegate: watcher)
                defer { try? FileManager.default.removeItem(at: file) }
                guard (response as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { throw URLError(.badServerResponse) }
                fresh = try await Task.detached { try UpdateInstaller.prepare(zip: file, update: update, replacing: app, in: space) }.value
                try Task.checkCancellation()
                workspace = space
                phase = .ready(update)
            } catch {
                if let folder { try? FileManager.default.removeItem(at: folder) }
                if Task.isCancelled { phase = .available(update, why: nil) }
                else if asked || error is AppUpdate.Problem { phase = .failed(Self.words(error)) }
                else { phase = .available(update, why: nil) }
            }
        }
    }

    func cancelDownload() { work?.cancel() }

    func skip(_ update: AppUpdate) {
        defaults.set(update.version, forKey: Key.skipped)
        phase = .idle
    }

    // MARK: installing

    func restart() { AppRestart.now() }

    /// Called as the app quits, after any question about running work.
    func installOnQuit() {
        guard case .ready(let update) = phase, let fresh else { return }
        let app = Bundle.main.bundleURL
        do {
            try UpdateInstaller.install(fresh, over: app)
            defaults.set(update.notes, forKey: Key.notes)
        } catch { NSLog("Keepwise: update not installed: \(error.localizedDescription)") }
        if let workspace { try? FileManager.default.removeItem(at: workspace) }
    }

    func seenWhatsNew() { justUpdated = nil }

    private static func words(_ error: Error) -> String {
        if let p = error as? AppUpdate.Problem { return p.localizedDescription }
        if let u = error as? URLError, [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dataNotAllowed].contains(u.code) {
            return "Keepwise could not reach GitHub. Check your internet connection and try again."
        }
        return "Keepwise could not get the update from GitHub. Try again in a little while."
    }

    /// Where updates come from. Only a debug build can be pointed somewhere else, to test updating.
    private enum Source {
        #if DEBUG
        private static let test = ProcessInfo.processInfo.environment["KEEPWISE_UPDATE_FEED"].flatMap(URL.init(string:))
        static var feed: URL { test ?? AppUpdate.feed }
        static var keys: [String] { ProcessInfo.processInfo.environment["KEEPWISE_UPDATE_KEY"].map { [$0] } ?? UpdateKey.trusted }
        static func download(_ u: AppUpdate) -> URL { test?.deletingLastPathComponent().appendingPathComponent("Keepwise.zip") ?? u.download }
        #else
        static let feed = AppUpdate.feed
        static let keys = UpdateKey.trusted
        static func download(_ u: AppUpdate) -> URL { u.download }
        #endif
    }
}

/// `URLSession.download` reports no progress of its own: watch the task it makes.
private final class ProgressWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var watching: NSKeyValueObservation?
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        watching = task.progress.observe(\.fractionCompleted) { [report] p, _ in report(p.fractionCompleted) }
    }
}

/// Quit and open again, for an update or a restore. Asks first when work is running, like any quit.
@MainActor enum AppRestart {
    private static var wanted = false

    static func now() {
        wanted = true
        NSApp.terminate(nil)
        wanted = false   // still here: you chose to let running work finish
    }

    /// The last thing done while quitting: a helper waits for this copy to be gone, then opens the app.
    static func reopenIfWanted() {
        guard wanted else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \"$0\" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$1\"", String(getpid()), Bundle.main.bundleURL.path]
        try? p.run()
    }
}
