import Foundation

/// Progress of a scan or AI check running in another process (the `keepwise` command or the MCP server),
/// shared with the app through small JSON files next to the library. One file per job; names only, never contents.
public struct WorkStatus: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var pid: Int32
    public var kind: String          // "scan", "ai", "privacy", "rules", …
    public var title: String         // e.g. "Scanning eon"
    public var folder: String?
    public var done: Int
    public var total: Int
    public var failed: Int
    public var tokens: Int
    public var current: String
    public var startedAt: Date
    public var updatedAt: Date
    public var finishedAt: Date?
    public var summary: String?
    public var log: [String]

    public init(id: String, pid: Int32, kind: String, title: String, folder: String?, done: Int, total: Int, failed: Int,
                tokens: Int, current: String, startedAt: Date, updatedAt: Date, finishedAt: Date?, summary: String?, log: [String]) {
        self.id = id; self.pid = pid; self.kind = kind; self.title = title; self.folder = folder; self.done = done
        self.total = total; self.failed = failed; self.tokens = tokens; self.current = current; self.startedAt = startedAt
        self.updatedAt = updatedAt; self.finishedAt = finishedAt; self.summary = summary; self.log = log
    }

    public var fraction: Double { total == 0 ? 0 : min(1, Double(done) / Double(total)) }
    public var isAlive: Bool { finishedAt == nil && (kill(pid, 0) == 0 || errno == EPERM) }

    public static func directory(for database: URL) -> URL {
        database.deletingLastPathComponent().appendingPathComponent("work", isDirectory: true)
    }

    /// Every job file: running ones first, then finished ones newest first. Drops files of jobs that died
    /// without finishing (marks them stopped) and finished ones older than a week.
    public static func readAll(database: URL) -> [WorkStatus] {
        let dir = directory(for: database), fm = FileManager.default
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        var out: [WorkStatus] = []
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f), var s = try? dec.decode(WorkStatus.self, from: d) else { continue }
            if s.finishedAt == nil && !s.isAlive {
                s.finishedAt = s.updatedAt
                s.summary = s.summary ?? "Stopped before it finished"
            }
            if let e = s.finishedAt, Date().timeIntervalSince(e) > 7 * 86400 { try? fm.removeItem(at: f); continue }
            out.append(s)
        }
        return out.sorted {
            ($0.finishedAt == nil ? 0 : 1, -($0.finishedAt ?? $0.startedAt).timeIntervalSince1970)
                < ($1.finishedAt == nil ? 0 : 1, -($1.finishedAt ?? $1.startedAt).timeIntervalSince1970)
        }
    }
}

/// Writes one job's WorkStatus file, at most once a second (and always on log lines and at the end).
public final class WorkReporter: @unchecked Sendable {
    private var status: WorkStatus
    private let file: URL
    private let lock = NSLock()
    private var lastWrite = Date.distantPast
    private static let timeFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    public init(database: URL, kind: String, title: String, folder: String? = nil) {
        let now = Date(), pid = ProcessInfo.processInfo.processIdentifier
        let id = "\(Int(now.timeIntervalSince1970))-\(pid)-\(kind)"
        status = WorkStatus(id: id, pid: pid, kind: kind, title: title, folder: folder, done: 0, total: 0, failed: 0,
                            tokens: 0, current: "", startedAt: now, updatedAt: now, finishedAt: nil, summary: nil, log: [])
        let dir = WorkStatus.directory(for: database)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent(id + ".json")
        note("Started: \(title)")
    }

    public func progress(done: Int, total: Int, failed: Int = 0, tokens: Int = 0, current: String, lastError: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        if failed > status.failed {
            status.log.append("\(Self.timeFmt.string(from: Date()))  Problem with \(current): \(lastError ?? "unknown")")
            if status.log.count > 300 { status.log.removeFirst(status.log.count - 300) }
        }
        let firstTotal = status.total == 0 && total > 0
        if firstTotal { status.log.append("\(Self.timeFmt.string(from: Date()))  Found \(total.formatted()) items to go through") }
        let failedNow = failed > status.failed
        status.done = done; status.total = total; status.failed = failed; status.tokens = tokens; status.current = current
        writeLocked(force: failedNow || firstTotal)
    }

    public func note(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        status.log.append("\(Self.timeFmt.string(from: Date()))  \(line)")
        if status.log.count > 300 { status.log.removeFirst(status.log.count - 300) }
        writeLocked(force: true)
    }

    public func finish(_ summary: String) {
        lock.lock(); defer { lock.unlock() }
        status.log.append("\(Self.timeFmt.string(from: Date()))  Finished: \(summary)")
        status.summary = summary; status.finishedAt = Date(); status.current = ""
        writeLocked(force: true)
    }

    private func writeLocked(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastWrite) >= 1 else { return }
        lastWrite = now; status.updatedAt = now
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(status) { try? d.write(to: file, options: .atomic) }
    }
}
