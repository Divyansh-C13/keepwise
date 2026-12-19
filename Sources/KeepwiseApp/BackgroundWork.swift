import SwiftUI
import Observation
import KeepwiseCore

/// Scans and AI checks running outside the app (the `keepwise` command, the MCP server), read from the
/// status files they write next to the library every second. Older programs that don't write one are still
/// noticed from the process list, without numbers.
@MainActor @Observable
final class BackgroundWork {
    private(set) var running: [WorkStatus] = []
    /// True while a scan or AI check outside the app is writing to the library (the store refreshes gently then).
    static var anyRunning = false
    private(set) var finished: [WorkStatus] = []
    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        let db = Keepwise.defaultDatabaseURL
        Task.detached(priority: .utility) {
            let all = WorkStatus.readAll(database: db)
            let tracked = all.filter { $0.finishedAt == nil }
            let known = Set(tracked.map(\.pid))
            let live = tracked + Self.untrackedProcesses().filter { !known.contains($0.pid) }
            let done = Array(all.filter { $0.finishedAt != nil }.prefix(20))
            await MainActor.run {
                if live != self.running { self.running = live }
                BackgroundWork.anyRunning = !live.isEmpty
                if done != self.finished { self.finished = done }
            }
        }
    }

    /// `keepwise` commands running without a status file (started by an older build).
    nonisolated static func untrackedProcesses() -> [WorkStatus] {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,etime=,command="]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        let skip: Set<String> = ["usage", "quota", "stats", "status", "help", "health"]
        let lines: [String] = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        return lines.compactMap { (line: String) -> WorkStatus? in
            let parts: [String] = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map { String($0) }
            guard parts.count == 3, let pid = Int32(parts[0]) else { return nil }
            let words: [String] = parts[2].components(separatedBy: " ").filter { !$0.isEmpty }
            guard let exe = words.first, exe.hasSuffix("/keepwise") || exe == "keepwise", words.count >= 2,
                  !skip.contains(words[1]) else { return nil }
            let cmd = words[1], rest = words.dropFirst(2).filter { !$0.hasPrefix("-") }
            let target = rest.first.map { URL(fileURLWithPath: $0).lastPathComponent }
            let title: String
            switch cmd {
            case "scan": title = "Scanning \(target ?? "a folder")"
            case "analyze": title = "Checking with AI"
            case "privacy-check": title = "Marking private files"
            default: title = "Running “\(cmd)”"
            }
            let started = Date().addingTimeInterval(-elapsed(parts[1]))
            return WorkStatus(id: "ps-\(pid)", pid: pid, kind: cmd, title: title, folder: rest.first, done: 0, total: 0,
                              failed: 0, tokens: 0, current: "Started by an older version, so no file-by-file progress — it is still working",
                              startedAt: started, updatedAt: Date(), finishedAt: nil, summary: nil, log: [])
        }
    }

    /// ps etime "[[dd-]hh:]mm:ss" in seconds.
    nonisolated static func elapsed(_ s: String) -> TimeInterval {
        var days = 0.0, rest = Substring(s)
        if let dash = s.firstIndex(of: "-") { days = Double(s[..<dash]) ?? 0; rest = s[s.index(after: dash)...] }
        let nums = rest.split(separator: ":").compactMap { Double($0) }
        let secs = nums.reversed().enumerated().reduce(0.0) { $0 + $1.element * pow(60, Double($1.offset)) }
        return days * 86400 + secs
    }
}

extension WorkStatus {
    var countsText: String {
        guard total > 0 else { return "" }
        var s = "\(done.formatted()) of \(total.formatted()) (\(Int((fraction * 100).rounded()))%)"
        if failed > 0 { s += " · \(failed) with problems" }
        if tokens > 0 { s += " · \(tokens.formatted()) tokens" }
        return s
    }
    var runningForText: String {
        let mins = Int(Date().timeIntervalSince(startedAt) / 60)
        return mins < 1 ? "just started" : mins < 60 ? "running \(mins) min" : "running \(mins / 60) h \(mins % 60) min"
    }
    /// Time left from the rate so far, once there is enough to go on.
    var etaText: String? {
        guard total > 0, done >= 20, done < total else { return nil }
        let rate = Double(done) / max(1, updatedAt.timeIntervalSince(startedAt))
        guard rate > 0 else { return nil }
        let mins = Int((Double(total - done) / rate / 60).rounded())
        return mins < 1 ? "under a minute left" : mins < 60 ? "about \(mins) min left" : "about \(mins / 60) h \(mins % 60) min left"
    }
}

/// Bar across the top of the main window while something runs in the background. Click it for details.
struct BackgroundWorkBanner: View {
    @Environment(BackgroundWork.self) private var work
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let w = work.running.first {
            Button { openWindow(id: "activity") } label: {
                HStack(alignment: .center, spacing: 12) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Working: \(w.title)").font(.system(size: Theme.sz(12.5), weight: .semibold))
                            if !w.countsText.isEmpty { Text(w.countsText).font(Theme.data).foregroundStyle(.secondary) }
                            if let eta = w.etaText { Text("· \(eta)").font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary) }
                            if work.running.count > 1 { Text("+ \(work.running.count - 1) more").font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary) }
                            Spacer(minLength: 8)
                            Text("Details ›").font(.system(size: Theme.sz(11.5), weight: .medium)).foregroundStyle(Theme.indigo)
                        }
                        Text(w.current.isEmpty ? w.runningForText : "\(w.current) · \(w.runningForText)")
                            .font(.system(size: Theme.sz(11))).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if w.total > 0 { ProgressView(value: w.fraction).progressViewStyle(.linear).tint(Theme.indigo) }
                        else { ProgressView().progressViewStyle(.linear).tint(Theme.indigo) }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
            .help("Click to see everything that is running, what it has done so far, and its log")
            .accessibilityLabel("Working: \(w.title). \(w.countsText). Open details")
        }
    }
}

/// Activity section: everything running in the background, then what finished recently, each with its log.
struct BackgroundWorkSection: View {
    @Environment(BackgroundWork.self) private var work

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Working in the background").font(Theme.caption(20, weight: .bold))
            if work.running.isEmpty {
                Text("Nothing is scanning or checking with AI right now.").foregroundStyle(.secondary)
            }
            ForEach(work.running) { WorkCard(w: $0) }
            if !work.finished.isEmpty {
                Text("Finished recently").font(.system(size: Theme.sz(15), weight: .semibold)).padding(.top, 6)
                ForEach(work.finished) { WorkCard(w: $0) }
            }
        }
    }
}

private struct WorkCard: View {
    let w: WorkStatus
    @State private var showLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if w.finishedAt == nil { ProgressView().controlSize(.small) }
                else {
                    Image(systemName: (w.summary ?? "").hasPrefix("Stopped") || (w.summary ?? "").hasPrefix("Failed")
                          ? "exclamationmark.triangle" : "checkmark.circle.fill")
                        .foregroundStyle((w.summary ?? "").hasPrefix("Stopped") || (w.summary ?? "").hasPrefix("Failed") ? Theme.marigold : Theme.leaf)
                }
                Text(w.title).font(.system(size: Theme.sz(13.5), weight: .semibold))
                Spacer()
                Text(w.finishedAt.map { "finished \($0.formatted(date: .abbreviated, time: .shortened))" }
                     ?? "started \(w.startedAt.formatted(date: .omitted, time: .shortened)) · \(w.runningForText)")
                    .font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary)
            }
            if let f = w.folder { Text(f).font(.system(size: Theme.sz(11.5))).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
            if w.finishedAt == nil {
                if w.total > 0 { ProgressView(value: w.fraction).progressViewStyle(.linear).tint(Theme.indigo) }
                else { ProgressView().progressViewStyle(.linear).tint(Theme.indigo) }
                HStack(spacing: 8) {
                    if !w.countsText.isEmpty { Text(w.countsText).font(Theme.data) }
                    if let eta = w.etaText { Text("· \(eta)").foregroundStyle(.secondary) }
                }.font(.system(size: Theme.sz(12)))
                if !w.current.isEmpty {
                    Text("Now: \(w.current)").font(.system(size: Theme.sz(12))).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
            } else if let s = w.summary {
                Text(s).font(.system(size: Theme.sz(12))).foregroundStyle(.secondary)
            }
            if !w.log.isEmpty {
                Toggle("Show log", isOn: $showLog).toggleStyle(.switch).controlSize(.small)
                if showLog {
                    ScrollView {
                        Text(w.log.reversed().joined(separator: "\n"))
                            .font(.system(size: Theme.sz(11), design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    .padding(8)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }
}
