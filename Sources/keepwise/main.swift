import Foundation
import KeepwiseCore

// keepwise — command-line front end for the Keepwise engine.
//   keepwise scan <folder> [--db FILE] [--rescan] [--geocode | --no-geocode] [--jobs N]
//   keepwise analyze [--limit N] [--no-describe] [--embed] [--force] [--yes] [--provider gemini|claude] [--jobs N] [--from-end] [--fill-descriptions] [<file>…]
//   keepwise quota [--db FILE]
//   keepwise move --to <dest> [--verdict X] [--include-protected] [--yes] [<file>…]
//   keepwise undo <move-log.jsonl> [--db FILE]
//   keepwise reconnect </Volumes/DriveName> [--db FILE]
//   keepwise places [--db FILE]
//   keepwise dupes [--db FILE] [--threshold 0.4]
//   keepwise stats [--db FILE]
//   keepwise show <file> [--db FILE]
//   keepwise export <out.json | out.csv> [--overwrite] [--include-private] [--db FILE]
//   keepwise folder reviewed|unreviewed <path> [--keep-rest]
//   keepwise folder describe <path> [--type personal|project|samples|papers|downloads|none] [--about "…"] [--ai on|off]
//   keepwise rank [--by priority|relevance|keep|size] [--asc] [--limit N] [--verdict X]
//   keepwise queue [--limit N]            review queue grouped into clusters
//   keepwise safe-to-clear [--paths]      junk with keep < 5%, not protected/sensitive, by reason
//   keepwise expiring [--days 60]         expired and soon-expiring documents
//   keepwise suggest                      rules learned from your own verdicts
//   keepwise score-check                  calibration cases for the keep model
//   keepwise score <file>                 score breakdown for one file
//   keepwise rescore [--dry-run]          recompute scores for the whole library (dry run: just time it)
//   keepwise score-plan                   EXPLAIN QUERY PLAN for the scoring SQL
//   keepwise chapters                     life chapters from photo places

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool { if let i = args.firstIndex(of: name) { args.remove(at: i); return true }; return false }
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
func expand(_ p: String) -> String { Keepwise.canonicalPath(p) }
func fail(_ msg: String) -> Never { FileHandle.standardError.write(Data((msg + "\n").utf8)); exit(1) }
func confirmOrFail(_ prompt: String, assumeYes: Bool) {
    if assumeYes { return }
    guard isatty(STDIN_FILENO) != 0 else {
        fail("\(prompt)\nRefusing to proceed non-interactively without --yes.")
    }
    FileHandle.standardError.write(Data("\(prompt) [y/N] ".utf8))
    let ans = (readLine(strippingNewline: true) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard ans == "y" || ans == "yes" else { fail("Cancelled.") }
}

let dbURL = option("--db").map { URL(fileURLWithPath: expand($0)) } ?? Keepwise.defaultDatabaseURL
let helpText = """
Keepwise on the command line. It shares its library with the app and never changes or deletes your files;
"move" puts files in a folder you choose, and "undo" brings them back.

Start
  scan <folder>                    read a folder or drive into the library
  stats                            what the library holds
  search <words>                   find files
  show <file>                      everything known about one file

Clean up
  safe-to-clear [--paths]          files that look ready to go, by reason
  dupes                            exact copies and similar shots
  verdict <choice> <file>…         keep, review, junk, document or clear
  move --to <folder> [<file>…]     move files (or --verdict junk) to a folder, after asking
  undo <log file>                  put a move back

People, places, folders
  people, person, places, tag, untag, protect, unprotect
  folders, folder reviewed <path>, reconnect </Volumes/Drive>

AI (optional, uses your own keys; asks before anything is sent)
  analyze [--limit N]              describe files and suggest what to do
  usage                            what Claude has cost, by day and key
  quota                            what is left of today's Gemini allowance

More
  export <file.json | file.csv>    write the library to a file, private items left out
  rank, queue, expiring, suggest, chapters, recheck, maintenance, journal, privacy-check

Add --db <file> to use another library. Run a command without its arguments to see how it is used.
Library: \(dbURL.path)
"""
if args.isEmpty || args[0] == "help" || args.contains("--help") || args.contains("-h") { print(helpText); exit(0) }
let command = args[0]
args.removeFirst()

let db: Database
do { db = try Database(url: dbURL) } catch { fail("cannot open database: \(error)") }

func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "0%" : String(format: "%.0f%%", Double(a) * 100 / Double(b)) }

switch command {
case "scan":
    var opts = LocalPipeline.Options()
    opts.rescanUnchanged = flag("--rescan")
    let noGeocode = flag("--no-geocode")
    let wantGeocode = flag("--geocode")
    if let j = option("--jobs").flatMap(Int.init) { opts.concurrency = j }
    guard let folder = args.first else { fail("usage: keepwise scan <folder>") }
    let cfg = AppConfig.load()
    if wantGeocode && !noGeocode && cfg.localOnly { fail("\(AppConfig.NetworkDisabled())") }
    opts.geocode = !noGeocode && (wantGeocode || cfg.lookupPlaces)
    let root = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
    let pipeline = LocalPipeline(db: db, options: opts)
    let start = Date()
    var lastPrint = Date.distantPast
    let work = WorkReporter(database: dbURL, kind: "scan", title: "Scanning \(root.lastPathComponent)", folder: root.path)
    do {
        let p = try await pipeline.scan(root) { p in
            work.progress(done: p.done + p.skipped, total: p.total, failed: p.failed, current: p.current)
            if Date().timeIntervalSince(lastPrint) > 0.5 || p.done == p.total - p.skipped {
                lastPrint = Date()
                let line = "\r[\(p.done + p.skipped)/\(p.total)] \(pct(p.done + p.skipped, p.total))  failed \(p.failed)  \(p.current.prefix(50))"
                FileHandle.standardError.write(Data((line.padding(toLength: 110, withPad: " ", startingAt: 0)).utf8))
            }
        }
        let secs = Date().timeIntervalSince(start)
        print("\nscanned \(p.done) new, skipped \(p.skipped) unchanged, \(p.failed) with errors, in \(Int(secs)) s"
              + (p.done > 0 ? String(format: " (%.2f s/file)", secs / Double(p.done)) : ""))
        if let r = p.remappedDrive { print("drive \(r.from) is now \(r.to): rows, choices and AI results moved over") }
        if let m = p.movedFolder { print("folder \(m.from) is now \(m.to): rows, choices and AI results moved over") }
        if let c = p.copiedFrom { print("this is a copy of \(c): treated as a separate folder") }
        if p.journalAI > 0 { print("took back \(p.journalAI) AI result(s) from the journal on the drive") }
        if p.reused > 0 { print("reused earlier AI results for \(p.reused) file(s)") }
        if p.restoredChoices > 0 { print("brought back your earlier choices for \(p.restoredChoices) file(s)") }
        print("database: \(dbURL.path)")
        work.finish("\(p.done.formatted()) new, \(p.skipped.formatted()) unchanged, \(p.failed) with errors, in \(Int(secs / 60)) min")
    } catch { work.finish("Failed: \(error)"); fail("scan failed: \(error)") }

case "places":
    do { try await LocalPipeline(db: db).resolvePlaces { print($0) } } catch { fail("\(error)") }

case "dupes":
    let t = option("--threshold").flatMap(Float.init) ?? 0.4
    do {
        let s = try DuplicateFinder.run(db: db, threshold: t)
        print("exact duplicate files: \(s.exactDuplicateFiles)\nnear-duplicate groups: \(s.nearGroups) (\(s.filesInNearGroups) files)")
    } catch { fail("\(error)") }

case "stats":
    do {
        func n(_ sql: String) throws -> Int { (try db.query(sql).first?.values.first as? Int64).map(Int.init) ?? 0 }
        let total = try n("SELECT COUNT(*) FROM listing")
        print("files                     \(total)")
        for r in try db.query("SELECT kind, COUNT(*) c FROM listing GROUP BY kind ORDER BY c DESC") {
            let k = (r["kind"] as? String).flatMap(MediaKind.init(rawValue:))
            let c = r["c"] as? Int64 ?? 0
            print("  " + (k?.title ?? "?").padding(toLength: 24, withPad: " ", startingAt: 0) + "\(c)")
        }
        print("\nverdicts:                 files    size")
        Scores.ensureIndexes(db: db)
        var bytes: [String: Int64] = [:]
        for r in try db.query(ScoreSQL.bytesByVerdict) { bytes[r["v"] as? String ?? "?"] = r["b"] as? Int64 ?? 0 }
        for r in try db.query("SELECT COALESCE(verdict, CASE WHEN exact_dup_of IS NOT NULL THEN 'duplicate' ELSE 'not yet' END) v, COUNT(*) c FROM listing GROUP BY v ORDER BY c DESC") {
            let v = r["v"] as? String ?? "?"
            let c = r["c"] as? Int64 ?? 0
            print("  " + v.padding(toLength: 24, withPad: " ", startingAt: 0) + "\(c)".padding(toLength: 9, withPad: " ", startingAt: 0)
                  + (bytes[v].map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""))
        }
        print("")
        print("camera originals          \(try n("SELECT COUNT(*) FROM listing WHERE camera_original=1"))")
        print("WhatsApp (score ≥ 0.5)    \(try n("SELECT COUNT(*) FROM listing WHERE whatsapp>=0.5"))")
        print("screenshots (≥ 0.5)       \(try n("SELECT COUNT(*) FROM listing WHERE screenshot>=0.5"))")
        print("Apple 'utility' images    \(try n("SELECT COUNT(*) FROM media WHERE utility=1"))")
        print("documents (likely)        \(try n("SELECT COUNT(*) FROM media WHERE document_likely=1"))")
        print("with faces                \(try n("SELECT COUNT(*) FROM listing WHERE faces>0"))")
        print("with GPS                  \(try n("SELECT COUNT(*) FROM listing WHERE lat IS NOT NULL"))")
        print("with place name           \(try n("SELECT COUNT(*) FROM listing WHERE place IS NOT NULL"))")
        print("exact duplicates          \(try n("SELECT COUNT(*) FROM listing WHERE exact_dup_of IS NOT NULL"))")
        print("in near-duplicate groups  \(try n("SELECT COUNT(*) FROM listing WHERE near_dup_group IS NOT NULL"))")
        print("\ntop places:")
        for r in try db.query("SELECT place, COUNT(*) c FROM listing WHERE place IS NOT NULL GROUP BY place ORDER BY c DESC LIMIT 10") {
            let c = r["c"] as? Int64 ?? 0
            let place = r["place"] as? String ?? "(unknown)"
            print("  \(c)  \(place)")
        }
        print("\ncameras:")
        for r in try db.query("SELECT json_extract(record,'$.camera.make') mk, json_extract(record,'$.camera.model') md, COUNT(*) c FROM media GROUP BY mk, md ORDER BY c DESC LIMIT 12") {
            let c = r["c"] as? Int64 ?? 0
            print("  \(c)  \(r["mk"] as? String ?? "(none)") \(r["md"] as? String ?? "")")
        }
    } catch { fail("\(error)") }

case "show":
    guard let p = args.first else { fail("usage: keepwise show <file>") }
    let path = expand(p)
    do {
        guard let rec = try db.record(path: path) else { fail("not in database: \(path)") }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        print(String(data: try e.encode(rec), encoding: .utf8) ?? "{}")
    } catch { fail("\(error)") }

case "export":
    let overwrite = flag("--overwrite")
    let includePrivate = flag("--include-private")
    guard let out = args.first else { fail("usage: keepwise export <file.json | file.csv> [--overwrite] [--include-private]") }
    let outPath = expand(out)
    if FileManager.default.fileExists(atPath: outPath), !overwrite {
        fail("file already exists: \(outPath) (pass --overwrite to replace it)")
    }
    do {
        let all = try db.allRecords()
        let recs = includePrivate ? all : all.filter { $0.sensitive != true }
        let excluded = all.count - recs.count
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        let writeOpts: Data.WritingOptions = overwrite ? .atomic : .withoutOverwriting
        let asCSV = (outPath as NSString).pathExtension.lowercased() == "csv"
        try (asCSV ? Data(LibraryActions.csv(recs, includePrivate: includePrivate).utf8) : e.encode(recs)).write(to: URL(fileURLWithPath: outPath), options: writeOpts)
        let note = excluded > 0 ? " (\(excluded) private item\(excluded == 1 ? "" : "s") omitted; pass --include-private to include)" : ""
        print("exported \(recs.count) records to \(outPath)\(note)")
    } catch { fail("\(error)") }

case "analyze":
    var o = AIPipeline.Options()
    o.describe = !flag("--no-describe")
    o.embed = flag("--embed")
    o.force = flag("--force")
    let assumeYes = flag("--yes")
    o.limit = option("--limit").flatMap(Int.init).map { max(1, $0) }
    o.reverse = flag("--from-end")
    o.fillDescriptions = flag("--fill-descriptions")
    if o.fillDescriptions && !o.describe { fail("--fill-descriptions and --no-describe don't go together") }
    let providerOverride = option("--provider")
    let jobs = option("--jobs").flatMap(Int.init)
    if !args.isEmpty { o.paths = args.map(expand) }
    var cfg = AppConfig.load()
    if let pv = providerOverride {
        guard let v = AIProvider(rawValue: pv) else { fail("unknown provider \(pv) (gemini or claude)") }
        cfg.aiProvider = v
    }
    if let jobs { if cfg.aiProvider == .claude { cfg.claudeConcurrencySetting = jobs } else { cfg.concurrency = max(1, min(jobs, 32)) } }
    if cfg.localOnly { fail("\(AppConfig.NetworkDisabled())") }
    let scopeDesc = o.paths.map { "\($0.count) specified file(s)" } ?? (o.fillDescriptions
        ? (o.limit.map { "up to \($0) file(s) missing a description" } ?? "all files missing a description")
        : (o.limit.map { "up to \($0) unanalysed file(s)" } ?? "all unanalysed files"))
    let costNote = cfg.aiProvider == .claude
        ? "Claude (\(cfg.claudeModel), daily cap \(cfg.claudeDailyBudget > 0 ? String(format: "$%.2f", cfg.claudeDailyBudget) : "none"))"
        : "Gemini (free tier)"
    confirmOrFail("Sends previews, dates, general region, and extracted text to \(costNote).\nSend \(scopeDesc) to \(costNote)?", assumeYes: assumeYes)
    do {
        let pipe = try AIPipeline(db: db, config: cfg)
        let start = Date()
        let work = WorkReporter(database: dbURL, kind: "ai", title: "Checking with AI (\(cfg.aiProvider == .claude ? "Claude" : "Gemini"))")
        let p = try await pipe.run(o) { p in
            work.progress(done: p.done, total: p.total, failed: p.failed, tokens: p.tokens, current: p.current, lastError: p.lastError)
            let line = "\r[\(p.done)/\(p.total)] failed \(p.failed)\(p.skipped > 0 ? "  done elsewhere \(p.skipped)" : "")  tokens \(p.tokens)  \(p.current.prefix(40))"
            FileHandle.standardError.write(Data(line.padding(toLength: 100, withPad: " ", startingAt: 0).utf8))
        }
        print("\nanalysed \(p.done) in \(Int(Date().timeIntervalSince(start))) s, \(p.failed) with errors, \(p.tokens) tokens")
        work.finish("\(p.done.formatted()) checked, \(p.failed) with errors, \(p.tokens.formatted()) tokens" + (p.stoppedReason.map { " — stopped: \($0)" } ?? ""))
        if let e = p.lastError { print("last error: \(e)") }
        if let s = p.stoppedReason { print("stopped: \(s)") }
    } catch { fail("analyze failed: \(error)") }

case "quota":
    let config = AppConfig.load()
    do {
        let q = QuotaManager(config: config, usedToday: try db.quotaRows(day: QuotaDay.today), sharedDatabase: db.url)
        let spentToday = (try? db.spendUSD(day: QuotaDay.today, provider: "claude")) ?? 0
        let monthAgo = QuotaDay.day(Date().addingTimeInterval(-30 * 86_400))
        let rows30 = (try? db.spendRows(since: monthAgo)) ?? []
        let spent30 = rows30.reduce(0.0) { $0 + (($1["usd"] as? Double) ?? 0) }
        print("Active AI provider: \(config.aiProvider.rawValue)")
        let claudeKeys = config.readyClaudeKeys().map(\.key)
        print("Claude: model \(config.claudeModel), effort \(config.claudeEffort), \(claudeKeys.isEmpty ? "no key set" : "keys: " + claudeKeys.map(\.label).joined(separator: ", "))")
        print(String(format: "  budget %@/day  spent today $%.4f  last 30 days $%.4f",
                     config.claudeDailyBudget > 0 ? String(format: "$%.2f", config.claudeDailyBudget) : "unlimited",
                     spentToday, spent30))
        if claudeKeys.count > 1, let byKey = try? db.claudeSpentToday() {
            for k in claudeKeys {
                print(String(format: "  %@: spent today $%.4f%@", k.label, byKey[k.id] ?? 0, k.dailyLimit.map { String(format: " of $%.2f", $0) } ?? ""))
            }
        }
        print("\nGemini quota day \(QuotaDay.today) (resets midnight Pacific). Accounts with keys: \(await q.accountIDs.joined(separator: ", "))")
        print("model".padding(toLength: 26, withPad: " ", startingAt: 0) + "account  used/day      tokens")
        for s in await q.snapshot() where s.requestsToday > 0 || config.describeChain.contains(s.model) || s.model == config.decisionModel {
            print(s.model.padding(toLength: 26, withPad: " ", startingAt: 0) + s.account.padding(toLength: 9, withPad: " ", startingAt: 0)
                  + "\(s.requestsToday)/\(s.limit.rpd)".padding(toLength: 14, withPad: " ", startingAt: 0) + "\(s.tokensToday)"
                  + (s.exhausted ? "  EXHAUSTED" : ""))
        }
    } catch { fail("\(error)") }

case "move":
    guard let dest = option("--to") else { fail("usage: keepwise move --to <dest> [--verdict X] [--include-protected] [--yes] [<file>…]") }
    let verdictFilter = option("--verdict")
    if let v = verdictFilter, Verdict(rawValue: v) == nil { fail("unknown verdict: \(v)") }
    let includeProtected = flag("--include-protected")
    let assumeYes = flag("--yes")
    let destURL = URL(fileURLWithPath: expand(dest))
    if let why = LibraryActions.destinationRejectionReason(destURL) { fail(why) }
    do {
        var paths = args.map(expand)
        if let v = verdictFilter { paths += try db.allRecords(where: "verdict=?", [v]).map(\.path) }
        guard !paths.isEmpty else { fail("nothing matched to move (pass file paths or --verdict)") }
        let split = try LibraryActions.partition(paths, db: db, destination: destURL, captureFingerprints: true)
        let targets = split.targets(includeProtected: includeProtected)
        let bytes = includeProtected ? split.movableBytes + split.protectedBytes : split.movableBytes
        print("Destination: \(destURL.path)")
        print("Would move \(targets.count) file(s) (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))), protected kept: \(includeProtected ? 0 : split.protected.count), skipped: \(split.skipped.count)")
        guard !targets.isEmpty else { exit(0) }
        confirmOrFail("Move \(targets.count) file(s) to \(destURL.path)?", assumeYes: assumeYes)
        let res = try LibraryActions.moveFiles(paths: targets, to: destURL, db: db, includeProtected: includeProtected,
                                               approvedFingerprints: split.fingerprints)
        print("moved \(res.moves.count) file(s), failed \(res.failures.count), skipped \(res.skipped.count)")
        if let log = res.log { print("undo log: \(log.path)") }
        for f in res.failures.prefix(20) { print("  failed: \(f.path) — \(f.reason)") }
    } catch { fail("move failed: \(error)") }

case "undo":
    guard let logArg = args.first else { fail("usage: keepwise undo <move-log.jsonl>") }
    let logURL = URL(fileURLWithPath: expand(logArg))
    do {
        let res = try LibraryActions.undoMoves(log: logURL, db: db)
        if !res.restoredPaths.isEmpty {
            let records = res.restoredPaths.compactMap { try? db.record(path: $0) }
            Learning.recordRestoreBatch(db: db, records: records)
        }
        print("restored \(res.restored) file(s), skipped \(res.skipped.count), failed \(res.failures.count)")
        for f in res.failures.prefix(20) { print("  failed: \(f.path) — \(f.reason)") }
    } catch { fail("undo failed: \(error)") }

case "reconnect":
    guard let root = args.first else { fail("usage: keepwise reconnect </Volumes/DriveName>") }
    do {
        let (restored, unresolved) = try DriveRecovery.reconnect(expand(root), db: db)
        print("reconnected \(restored) file(s), \(unresolved) still missing")
    } catch { fail("reconnect failed: \(error)") }

case "search":
    let q = args.joined(separator: " ")
    do {
        for p in try db.search(q, limit: 50) {
            let r = try db.record(path: p)
            print("\(r?.effectiveVerdict?.rawValue ?? "-")\t\(r?.ai?.description?.title ?? "")\t\(p)")
        }
    } catch { fail("\(error)") }

case "verdict":
    guard args.count >= 2, args[0] == "clear" || Verdict(rawValue: args[0]) != nil else {
        fail("usage: keepwise verdict keep|review|junk|document|duplicate|clear <file>…")
    }
    let v = Verdict(rawValue: args[0])
    do {
        for p in args.dropFirst() {
            let path = expand(p)
            if try Learning.setVerdict(db: db, path: path, verdict: v) { print("\(v?.rawValue ?? "cleared")\t\(path)") }
            else { print("not in database: \(path)") }
        }
    } catch { fail("\(error)") }

case "face-embed":
    // Compute ArcFace vectors for faces (Core ML, on-device).
    do {
        let name = option("--model")
        guard let e = name.flatMap({ try? FaceEmbedder(name: $0) }) ?? FaceEmbedder.shared() else { fail("no face model installed in \(FaceEmbedder.modelsDirectory.path)") }
        let t0 = Date()
        let s = try FaceEmbedPass.run(db: db, embedder: e) { d, n in if d % 25 == 0 || d == n { FileHandle.standardError.write(Data("\r[\(d)/\(n)] files".utf8)) } }
        print("\n\(e.modelName): \(s.faces) faces from \(s.files) files, \(s.failed) without landmarks, \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    } catch { fail("\(error)") }

case "face-eval":
    // Photo-level accuracy against Google Photos names: references = photos with one name and one face.
    do {
        let model = option("--model") ?? FaceEmbedder.shared()?.tag ?? ""
        let rows = try db.query("SELECT id, sha256, pixels, embedding FROM faces WHERE emb_model=? AND embedding IS NOT NULL", [model])
        var names: [String: [String]] = [:]
        for r in try db.allRecords() where !(r.takeout?.people ?? []).isEmpty {
            names[r.sha256] = (r.takeout?.people ?? []).map { $0.lowercased() }
        }
        let faces: [(sha: String, px: Int, v: [Float])] = rows.compactMap { row in
            guard let sha = row["sha256"] as? String, let data = row["embedding"] as? Data else { return nil }
            return (sha: sha, px: Int(row["pixels"] as? Int64 ?? 0), v: FaceEmbedder.decode(data))
        }
        let bySha = Dictionary(grouping: faces, by: \.sha)
        var seeds: [(sha: String, name: String, v: [Float])] = []
        for (sha, fs) in bySha { if let n = names[sha], n.count == 1, fs.filter({ $0.px >= 48 }).count == 1, let f = fs.first(where: { $0.px >= 48 }) { seeds.append((sha, n[0], f.v)) } }
        print("model \(model): \(faces.count) faces, \(seeds.count) reference faces:", Dictionary(grouping: seeds, by: \.name).mapValues(\.count))
        var same: [Float] = [], diff: [Float] = []
        for i in seeds.indices { for j in seeds.indices where j > i { let c = FaceEmbedder.cosine(seeds[i].v, seeds[j].v); (seeds[i].name == seeds[j].name ? { same.append(c) } : { diff.append(c) })() } }
        func q(_ a: [Float], _ p: Double) -> String { let s = a.sorted(); return s.isEmpty ? "-" : String(format: "%.2f", s[min(s.count - 1, Int(Double(s.count) * p))]) }
        print("cosine same person p10/p50/p90: \(q(same, 0.1)) \(q(same, 0.5)) \(q(same, 0.9))   different: \(q(diff, 0.1)) \(q(diff, 0.5)) \(q(diff, 0.9))")
        let known = Set(seeds.map(\.name))
        for t in stride(from: Float(0.25), through: 0.6, by: 0.05) {
            var tp = 0, fp = 0, fn = 0
            for (sha, truth) in names {
                guard let photoFaces = bySha[sha] else { continue }
                let truthSet = Set(truth).intersection(known)
                var pred = Set<String>()
                for f in photoFaces where f.px >= 32 {
                    var best: (String, Float) = ("", -1)
                    for s in seeds where s.sha != sha { let c = FaceEmbedder.cosine(f.v, s.v); if c > best.1 { best = (s.name, c) } }
                    if best.1 >= t { pred.insert(best.0) }
                }
                tp += pred.intersection(truthSet).count; fp += pred.subtracting(truthSet).count; fn += truthSet.subtracting(pred).count
            }
            print(String(format: "threshold %.2f: precision %.0f%%  recall %.0f%%  (correct %d, wrong %d, missed %d)", t,
                         Double(tp) * 100 / Double(max(1, tp + fp)), Double(tp) * 100 / Double(max(1, tp + fn)), tp, fp, fn))
        }
    } catch { fail("\(error)") }

case "folders":
    // keepwise folders [--todo]: every scanned folder, files, still to decide, reviewed or not.
    do {
        let reviews = try db.folderReviews(), notes = try db.folderNotes()
        let todoOnly = flag("--todo")
        var done = 0, total = 0
        for s in try db.folderStats() {
            total += 1
            let r = reviews[s.path]
            if r != nil { done += 1 }
            if todoOnly && r != nil { continue }
            let mark = r == nil ? "  " : "✓ "
            let extra = r.map { "reviewed \($0.reviewedAt.prefix(10))" + (s.newSinceReview > 0 ? ", \(s.newSinceReview) new" : "") } ?? "\(s.toDecide) to decide"
            print("\(mark)\(String(format: "%6d", s.files)) files  \(extra.padding(toLength: 26, withPad: " ", startingAt: 0))  \(s.path)\(notes.purpose(of: s.path).map { "  [\($0.rawValue)]" } ?? "")")
        }
        print("\(done) of \(total) folders reviewed")
    } catch { fail("\(error)") }

case "folder":
    // keepwise folder reviewed|unreviewed <path> [--keep-rest]
    // keepwise folder describe <path> [--type …] [--about "…"] [--ai on|off]: only what you give changes.
    let keepRest = flag("--keep-rest")
    if args.first == "describe" {
        let type = option("--type"), about = option("--about"), ai = option("--ai")
        let types = FolderPurpose.allCases.map(\.rawValue)
        guard args.count == 2, type.map({ ($0 == "none") || types.contains($0) }) ?? true, ai.map({ ["on", "off"].contains($0) }) ?? true else {
            fail("usage: keepwise folder describe <path> [--type \(types.joined(separator: "|"))|none] [--about \"…\"] [--ai on|off]")
        }
        let path = expand(args[1])
        do {
            let old = try db.folderNotes()[path] ?? FolderNote(path: path)
            let note = FolderNote(path: path, purpose: type.map(FolderPurpose.init(rawValue:)) ?? old.purpose, about: about ?? old.about, aiOff: ai.map { $0 == "off" } ?? old.aiOff)
            try db.describeFolder(note, config: AppConfig.load())
            let now = try db.folderNotes()
            print("\(path): \(now.purpose(of: path)?.title ?? "no type")\(now.about(path).map { " — \($0)" } ?? "")\(now.aiOff(path) ? " — never sent to AI" : "")")
        } catch { fail("\(error)") }
        break
    }
    guard args.count >= 2, ["reviewed", "unreviewed"].contains(args[0]) else { fail("usage: keepwise folder reviewed|unreviewed <path> [--keep-rest]") }
    let path = expand(args[1])
    do {
        if args[0] == "reviewed" {
            var kept = 0
            if keepRest {
                let (c, cArgs) = FolderScope.condition(path)
                let paths = try db.query("SELECT path FROM listing WHERE \(c) AND \(ScoreSQL.keepRest)", cArgs)
                    .compactMap { $0["path"] as? String }
                for p in paths { _ = try Learning.setVerdict(db: db, path: p, verdict: .keep) }
                kept = paths.count
                _ = try Rules.reapply(db: db, config: AppConfig.load(), paths: paths)
            }
            let n = try db.markFolderReviewed(path)
            print("marked \(n) folder\(n == 1 ? "" : "s") reviewed\(kept > 0 ? "; \(kept) undecided files set to Keep" : "")")
        } else {
            try db.unmarkFolderReviewed(path); print("unmarked \(path)")
        }
    } catch { fail("\(error)") }

case "maintenance":
    // keepwise maintenance [--force]: tidy long-gone files, drop unused prints, keep today's snapshot.
    do {
        let due = try Maintenance.isDue(db: db)
        guard flag("--force") || due else { print("already done in the last 20 hours (use --force)"); break }
        let r = try Maintenance.run(db: db)
        print("tidied away \(r.tidied) long-missing file(s); dropped \(r.prints) unused print(s)")
        if let s = r.snapshot { print("snapshot: \(s.path)") }
        if let c = r.copied { print("copied to: \(c.path)") }
        if let p = r.copyProblem { print(p) }
    } catch { fail("\(error)") }

case "journal":
    // keepwise journal on|off <added folder>   |   keepwise journal sync
    do {
        if args.first == "sync" { print("wrote \(try DriveJournal.sync(db: db)) line(s)"); break }
        guard args.count >= 2, ["on", "off"].contains(args[0]) else { fail("usage: keepwise journal on|off <folder> | journal sync") }
        let path = expand(args[1])
        try DriveJournal.setEnabled(args[0] == "on", db: db, root: path)
        if args[0] == "on" { print("journal on for \(path); wrote \(try DriveJournal.sync(db: db)) line(s)") } else { print("journal off for \(path)") }
    } catch { fail("\(error)") }

case "usage":
    // AI use per day: Gemini (free) and Claude (paid).
    do {
        print("quota day (your time)            gemini-checks   gemini-tokens  claude-checks  claude-$")
        for d in try db.usageHistory(days: Int(option("--days") ?? "") ?? 14) {
            print(String(format: "%@  %13d  %14d  %13d  %8.2f", QuotaDay.localSpan(d.day).padding(toLength: 31, withPad: " ", startingAt: 0), d.geminiRequests, d.geminiTokens, d.claudeRequests, d.claudeUSD))
        }
        if let p = option("--log") {
            print("\n\(p) per day and model:")
            for l in try db.aiDailyLog(provider: p) {
                print("  \(l.day)  \(l.model)  \(l.account ?? "")  checks \(l.requests)  tokens \(l.tokens)" + (l.usd.map { String(format: "  $%.2f", $0) } ?? "  errors \(l.errors)"))
            }
            print("\nlatest files checked:")
            for c in try db.recentAIChecks(provider: p, limit: 10) { print("  \(c.at)  \(c.verdict ?? "-")  \(c.filename)  [\(c.steps.joined(separator: ", "))]") }
        }
    } catch { fail("\(error)") }

case "rule-gate":
    // Every "not needed" scan rule against the AI's earlier verdicts. A rule ships only with 0 AI keep/document hits.
    do {
        var byReason: [String: (hits: Int, aiKeep: Int, aiDoc: Int, bytes: Int64)] = [:]
        var bad: [String] = []
        for r in try db.allRecords() {
            guard let hit = ScanRules.check(r) else { continue }
            let key = hit.reason.replacingOccurrences(of: #"\([^)]*\)"#, with: "(…)", options: .regularExpression)
            var v = byReason[key] ?? (0, 0, 0, 0)
            v.hits += 1; v.bytes += r.sizeBytes
            if let d = r.ai?.decision {
                if (d.keep ?? 0) >= 0.5 { v.aiKeep += 1; bad.append("keep \(r.path)") }
                if d.category == "document" || r.ai?.verdict == .document { v.aiDoc += 1; bad.append("document \(r.path)") }
            }
            byReason[key] = v
        }
        for (k, v) in byReason.sorted(by: { $0.value.hits > $1.value.hits }) {
            print(String(format: "%6d  %8.2f GB  AI keep %d  AI document %d  %@", v.hits, Double(v.bytes) / 1e9, v.aiKeep, v.aiDoc, k))
        }
        for b in bad.prefix(60) { print("  ", b) }
        if flag("--apply") {
            let skip = option("--skip").map(expand)
            let paths = try db.allRecords().filter { r in ScanRules.check(r) != nil && (skip.map { !r.path.hasPrefix($0 + "/") } ?? true) }.map(\.path)
            print("\(try Rules.reapply(db: db, config: AppConfig.load(), paths: paths)) verdict(s) updated")
        }
    } catch { fail("\(error)") }

case "privacy-check":
    // Mark files private under today's rules (names, stored text, photo text). Deletes nothing; no AI, no file reads.
    do {
        let apply = flag("--apply")
        let work = apply ? WorkReporter(database: dbURL, kind: "privacy", title: "Marking private files") : nil
        if apply { _ = try? db.backup(reason: "before-privacy-check") }
        let found = try PrivacyCheck.run(db: db, apply: apply)
        defer { work?.finish("\(found.count.formatted()) file(s) marked private") }
        var by: [String: (Int, Int)] = [:]
        for f in found { let v = by[f.reason] ?? (0, 0); by[f.reason] = (v.0 + 1, v.1 + (f.analysed ? 1 : 0)) }
        for (k, v) in by.sorted(by: { $0.value.0 > $1.value.0 }) { print(String(format: "%6d  %@  (%d already sent to AI earlier)", v.0, k, v.1)) }
        if flag("--paths") { for f in found { print("  \(f.reason): \(f.path)") } }
        print(apply ? "\(found.count) file(s) marked private" : "\(found.count) file(s) would be marked private (preview; add --apply)")
        if apply, !found.isEmpty { print("\(try Rules.reapply(db: db, config: AppConfig.load(), paths: found.map(\.path))) verdict(s) updated") }
    } catch { fail("\(error)") }

case "recheck":
    // Re-run verdict rules (protection, blur, thresholds) on stored data. No API calls.
    do {
        let n = try Rules.reapply(db: db, config: AppConfig.load())
        print("\(n) records changed")
    } catch { fail("\(error)") }

case "faces", "people":
    // Recognise faces, group unknown ones, score closeness to the core family.
    do {
        let t0 = Date()
        let s = try PeopleEngine.refresh(db: db) { FileHandle.standardError.write(Data("\r\($0)…            ".utf8)) }
        try Rules.reapply(db: db, config: AppConfig.load())
        print("\r\(s.faces) faces: \(s.seeds) learned from Google Photos names, \(s.recognised) recognised, \(s.suggested) suggestions, \(s.groups) unnamed groups; \(s.people) people in \(s.photos) photos (\(String(format: "%.1f", Date().timeIntervalSince(t0))) s)")
        let ps = try db.persons().filter { $0.photoCount > 0 && !$0.hidden }.sorted { ($0.tier.rank, -$0.score) < ($1.tier.rank, -$1.score) }
        for p in ps.prefix(flag("--all") ? 10_000 : 40) {
            let name = p.displayName + (p.aliases.isEmpty ? "" : " (\(p.aliases.joined(separator: ", ")))")
            print("  " + name.padding(toLength: 34, withPad: " ", startingAt: 0) + p.tier.title.padding(toLength: 14, withPad: " ", startingAt: 0)
                  + String(format: "closeness %3.0f%%  score %5.1f  %4d photos", p.closeness * 100, p.score, p.photoCount)
                  + (p.core ? "" : "") + (p.policy == .auto ? "" : "  [\(p.policy.title)]"))
        }
    } catch { fail("\(error)") }

case "person":
    // keepwise person add <name> [--alias A]… [--core]   |  core <name> on|off  |  alias <name> <alias>
    // keepwise person rename <name|#id> <new>  |  merge <from> <into>  |  policy <name> auto|always|never
    // keepwise person hide|show <name|#id>  |  graph <name|#id>
    guard let sub = args.first else { fail("usage: keepwise person add|core|alias|rename|merge|policy|hide|show|graph …") }
    args.removeFirst()
    func find(_ s: String) throws -> Person {
        if s.hasPrefix("#"), let id = Int64(s.dropFirst()), let p = try db.person(id: id) { return p }
        guard let p = try db.person(named: s) else { fail("no person called \(s)") }
        return p
    }
    do {
        switch sub {
        case "add":
            var aliases: [String] = []
            while let a = option("--alias") { aliases.append(a) }
            let core = flag("--core")
            guard let name = args.first else { fail("usage: keepwise person add <name> [--alias A] [--core]") }
            var p = try db.ensurePerson(named: name)
            if p.name != name, p.matches(name) == false { p.name = name }
            for a in aliases { try PeopleEngine.addAlias(a, to: p.id, db: db) }
            p = try db.person(id: p.id) ?? p
            if core { p.core = true; try db.savePerson(p) }
            print("\(p.displayName)\(p.aliases.isEmpty ? "" : " aka " + p.aliases.joined(separator: ", "))\(p.core ? " — core family" : "")")
        case "import":
            // keepwise person import <other-library.sqlite>: names, core family and face references from a backup.
            guard let path = args.first else { fail("usage: keepwise person import <other-library.sqlite>") }
            let other = try Database(url: URL(fileURLWithPath: (path as NSString).expandingTildeInPath), cache: false)
            let (n, f) = try PeopleEngine.importPeople(from: other, into: db)
            print("imported \(n) people with \(f) reference faces; re-recognising…")
            let s = try PeopleEngine.refresh(db: db)
            print("recognised \(s.recognised) faces, \(s.suggested) suggestions, \(s.groups) unnamed groups")
            _ = try Rules.reapply(db: db, config: AppConfig.load())
        case "core":
            guard args.count >= 1 else { fail("usage: keepwise person core <name> [on|off]") }
            var p = try find(args[0]); p.core = args.count < 2 || args[1] != "off"; try db.savePerson(p)
            print("\(p.displayName): core family \(p.core ? "on" : "off")")
        case "alias":
            guard args.count == 2 else { fail("usage: keepwise person alias <name> <alias>") }
            let p = try find(args[0]); try PeopleEngine.addAlias(args[1], to: p.id, db: db)
            let updated = try db.person(id: p.id) ?? p
            print("\(updated.displayName) aka \(updated.aliases.joined(separator: ", "))")
        case "rename":
            guard args.count == 2 else { fail("usage: keepwise person rename <name|#id> <new name>") }
            try PeopleEngine.rename(person: try find(args[0]).id, to: args[1], db: db); print("renamed")
        case "merge":
            guard args.count == 2 else { fail("usage: keepwise person merge <from> <into>") }
            try PeopleEngine.merge(try find(args[0]).id, into: try find(args[1]).id, db: db); print("merged")
        case "policy":
            guard args.count == 2, let pol = PersonPolicy(rawValue: args[1]) else { fail("usage: keepwise person policy <name> auto|always|never") }
            var p = try find(args[0]); p.policy = pol; try db.savePerson(p); print("\(p.displayName): \(pol.title)")
        case "hide", "show":
            guard let n = args.first else { fail("usage: keepwise person hide|show <name|#id>") }
            var p = try find(n); p.hidden = sub == "hide"; try db.savePerson(p); print("\(p.displayName) \(sub == "hide" ? "hidden" : "shown")")
        case "graph":
            guard let n = args.first else { fail("usage: keepwise person graph <name|#id>") }
            let p = try find(n)
            let byId = Dictionary(uniqueKeysWithValues: try db.persons().map { ($0.id, $0) })
            print("\(p.displayName) — \(p.tier.title), \(p.photoCount) photos")
            for e in try db.edges().filter({ $0.a == p.id || $0.b == p.id }).sorted(by: { $0.weight > $1.weight }).prefix(30) {
                guard let o = byId[e.other(p.id)] else { continue }
                print("  " + o.displayName.padding(toLength: 28, withPad: " ", startingAt: 0) + o.tier.title.padding(toLength: 14, withPad: " ", startingAt: 0)
                      + String(format: "together %3d  beside %3d  weight %5.2f", e.photos, e.beside, e.weight))
            }
        default: fail("unknown: person \(sub)")
        }
        if sub != "graph" {
            _ = try PeopleEngine.run(db: db)
            try Rules.reapply(db: db, config: AppConfig.load())
        }
    } catch { fail("\(error)") }

case "tag", "untag":
    guard args.count >= 2 else { fail("usage: keepwise tag|untag <tag> <file>…") }
    let tag = args[0]
    do {
        var paths: [String] = []
        for p in args.dropFirst() {
            let path = expand(p)
            let ok = try db.modify(path) { r in
                var t = (r.userTags ?? []).filter { $0.lowercased() != tag.lowercased() }
                if command == "tag" { t.append(tag) }
                r.userTags = t.isEmpty ? nil : t
            }
            if ok { paths.append(path) } else { print("not in database: \(path)") }
        }
        try Rules.reapply(db: db, config: AppConfig.load(), paths: paths)
        print("\(command == "tag" ? "tagged" : "untagged") \(paths.count) files with \(tag)")
    } catch { fail("\(error)") }

case "protect", "unprotect":
    guard let what = args.first else { fail("usage: keepwise protect|unprotect <person name | #tag>") }
    var cfg = AppConfig.load()
    var p = cfg.protection
    if what.hasPrefix("#") {
        let t = String(what.dropFirst())
        p.tags = p.tags.filter { $0.lowercased() != t.lowercased() } + (command == "protect" ? [t] : [])
    } else {
        p.people = p.people.filter { $0.lowercased() != what.lowercased() } + (command == "protect" ? [what] : [])
    }
    cfg.protection = p
    do {
        try cfg.save()
        if !what.hasPrefix("#"), var person = try db.person(named: what) {
            if command == "protect" {
                person.policy = .always
                try db.savePerson(person)
            } else if person.policy == .always {
                person.policy = .auto
                try db.savePerson(person)
            }
        }
        let n = try Rules.reapply(db: db, config: cfg)
        print("protected people: \(p.people.joined(separator: ", ")); protected tags: \(p.tags.joined(separator: ", ")); \(n) records changed")
    } catch { fail("\(error)") }

case "rank", "queue", "safe-to-clear", "expiring", "suggest", "score-check", "score", "rescore", "score-plan", "chapters":
    func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    func col(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s.padding(toLength: n, withPad: " ", startingAt: 0) }
    func rcol(_ s: String, _ n: Int) -> String { String(repeating: " ", count: max(0, n - s.count)) + s }
    func p2(_ x: Double?) -> String { x.map { String(format: "%.2f", $0) } ?? "  - " }
    func decode(_ row: [String: Any]) -> MediaRecord? {
        (row["record"] as? String).flatMap { try? Database.decoder.decode(MediaRecord.self, from: Data($0.utf8)) }
    }
    func short(_ folder: String) -> String {
        let home = NSHomeDirectory()
        let f = folder.hasPrefix(home) ? "~" + folder.dropFirst(home.count) : folder
        let parts = f.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count > 4 ? "…/" + parts.suffix(3).joined(separator: "/") : f
    }
    let t0 = Date()
    func took() -> String { String(format: "(%.0f ms)", Date().timeIntervalSince(t0) * 1000) }
    do {
        switch command {
        case "rank":
            Scores.ensureIndexes(db: db)
            let by = option("--by") ?? "priority"
            guard ["priority", "relevance", "keep", "size"].contains(by) else { fail("usage: keepwise rank [--by priority|relevance|keep|size] [--asc] [--limit N] [--verdict X]") }
            let limit = option("--limit").flatMap(Int.init) ?? 30
            let verdict = option("--verdict")
            if let v = verdict, Verdict(rawValue: v) == nil { fail("unknown verdict \(v)") }
            let asc = flag("--asc")
            let rows = try db.query(ScoreSQL.rank(by: by, verdict: verdict != nil, ascending: asc), (verdict.map { [$0] } ?? []) + [limit])
            print(" keep   rel  prio      size  verdict    file                                      why")
            for r in rows {
                let rec = decode(r)
                print(" " + p2(r["keep_p"] as? Double) + "  " + p2(r["relevance"] as? Double) + "  "
                      + p2((r["priority"] as? Double).map { $0 * 100 }).padding(toLength: 5, withPad: " ", startingAt: 0)
                      + rcol(size(r["size_bytes"] as? Int64 ?? 0), 9) + "  " + col(r["verdict"] as? String ?? "-", 9) + "  "
                      + col(r["filename"] as? String ?? "", 40) + "  " + (rec?.scores?.reasons ?? []).joined(separator: "; "))
            }
            if rows.isEmpty { print("  nothing scored yet — run `keepwise rescore` (or recheck once Rules computes scores)") }
            print("\(rows.count) files by \(by) \(took())")

        case "queue":
            Scores.ensureIndexes(db: db)
            let limit = option("--limit").flatMap(Int.init) ?? 20
            let rows = try db.query(ScoreSQL.queue, [limit])
            print("Review queue — clusters of similar undecided files, most worth your time first:\n")
            for r in rows {
                let folder = r["folder"] as? String ?? "", v = r["v"] as? String ?? "", k = r["k"] as? String ?? ""
                let n = Int(r["n"] as? Int64 ?? 0)
                print(rcol("\(n)", 6) + " files " + rcol(size(r["b"] as? Int64 ?? 0), 9) + "  keep ~" + p2(r["kp"] as? Double)
                      + "  " + col(v.isEmpty ? "not yet" : v, 8) + " " + col(k.replacingOccurrences(of: "_", with: " "), 18) + " " + short(folder))
                let ex = try db.query(ScoreSQL.queueExamples, [folder, v, k, 3])
                for e in ex {
                    let why = decode(e)?.scores?.reasons?.joined(separator: "; ") ?? ""
                    print("         · " + col(e["filename"] as? String ?? "", 40) + " " + why)
                }
            }
            if rows.isEmpty { print("  queue is empty (nothing scored, or everything decided)") }
            print("\n\(rows.count) clusters \(took())")

        case "safe-to-clear":
            Scores.ensureIndexes(db: db)
            let listPaths = flag("--paths")
            let rows = try db.query(ScoreSQL.safeToClear, [0.05])
            // The strongest junk reason of each file names its group.
            let order: [IssueKind] = [.empty, .temporary, .accidental, .meme, .promo, .installer, .forwarded, .blurry, .dark,
                                      .outdated, .olderVersion, .screenshot, .screenRecording, .similar, .duplicate,
                                      .washedOut, .tiny, .strangers, .whatsapp, .largeVideo, .largeFile]
            var groups: [String: (n: Int, b: Int64, paths: [String])] = [:]
            for r in rows {
                let have = Set(((r["issues"] as? String) ?? "").split(separator: ",").compactMap { IssueKind(rawValue: String($0)) })
                let key = order.first(where: have.contains)?.title ?? "Low keep score"
                var g = groups[key] ?? (0, 0, [])
                g.n += 1; g.b += r["size_bytes"] as? Int64 ?? 0
                if listPaths { g.paths.append(r["path"] as? String ?? "") }
                groups[key] = g
            }
            print("Safe to clear (junk, keep < 5%, not protected, not sensitive):\n")
            var total: Int64 = 0, files = 0
            for (k, g) in groups.sorted(by: { $0.value.b > $1.value.b }) {
                total += g.b; files += g.n
                print(rcol(String(format: "%.2f GB", Double(g.b) / 1e9), 10) + rcol("\(g.n)", 8) + " files  " + k)
                for p in g.paths { print("            \(p)") }
            }
            print(rcol(String(format: "%.2f GB", Double(total) / 1e9), 10) + rcol("\(files)", 8) + " files  total \(took())")

        case "expiring":
            Scores.ensureIndexes(db: db)
            let days = option("--days").flatMap(Double.init) ?? 60
            let now = Date(), iso = ISO8601DateFormatter()
            let rows = try db.query(ScoreSQL.expiring, [iso.string(from: now.addingTimeInterval(days * 86400))])
            let df = DateFormatter(); df.dateFormat = "d MMM yyyy"
            var expired = 0
            for (title, past) in [("Expired", true), ("Expiring in the next \(Int(days)) days", false)] {
                let sel = rows.filter { r in ((r["expires"] as? String).flatMap(iso.date(from:)).map { $0 < now } ?? false) == past }
                if past { expired = sel.count }
                print("\(title): \(sel.count)")
                for r in sel {
                    let e = (r["expires"] as? String).flatMap(iso.date(from:))
                    print("  " + col(e.map(df.string(from:)) ?? "?", 12) + col((r["doc_class"] as? String ?? "-").replacingOccurrences(of: "_", with: " "), 16)
                          + col(r["verdict"] as? String ?? "-", 9) + rcol(size(r["size_bytes"] as? Int64 ?? 0), 9) + "  " + (r["path"] as? String ?? ""))
                }
                print("")
            }
            print("\(expired) expired, \(rows.count - expired) expiring \(took())")

        case "suggest":
            let s = Learning.suggestionDetails(db: db)
            if s.isEmpty { print("No suggestions yet: they appear after you've given keep/junk verdicts to 5+ similar files.") }
            for x in s { print("• \(x)\n    key \(x.key)") }

        case "score-check":
            let results = ScoreCheck.run()
            print(col("case", 32) + "target  keep   prio     V    I    U    R    J    X   ai   prior   reasons")
            var failed = 0
            for r in results {
                let b = r.breakdown, s = r.scores
                if !r.pass { failed += 1 }
                print(col(r.name, 32) + (r.target.map { String(format: "%.2f  ", $0) } ?? "   -  ")
                      + String(format: "%.3f  %.3f  ", s.keep ?? 0, (s.priority ?? 0) * 100)
                      + [b.V, b.I, b.U, b.R, b.J, b.X].map { String(format: "%.2f", $0) }.joined(separator: " ")
                      + String(format: " %+.2f %+.2f  ", b.aiTerm, b.prior)
                      + (r.pass ? "" : "✗ ") + (s.reasons ?? []).joined(separator: "; "))
            }
            let w = ScoreWeights.standard
            print(String(format: "\nweights: bias %.2f  V %.2f  I %.2f  R %.2f  U %.2f  J −%.2f·j(J)  X −%.2f  ai %.2f (clip ±%.0f)",
                         w.bias, w.value, w.importance, w.relevance, w.use, w.junk, w.expiry, w.ai, w.aiClip))
            print(failed == 0 ? "all calibration targets hold (±\(ScoreCheck.tolerance))" : "\(failed) calibration targets missed")
            if failed > 0 { exit(1) }

        case "score":
            guard let p = args.first else { fail("usage: keepwise score <file>") }
            let path = expand(p)
            guard let rec = try db.record(path: path) else { fail("not in database: \(path)") }
            let ctx = ScoreContext.load(db: db)
            let loaded = Date().timeIntervalSince(t0)
            let (s, b) = Scores.breakdown(rec, context: ctx)
            print(String(format: "keep %.3f  priority %.4f  (z %.2f)", s?.keep ?? 0, s?.priority ?? 0, b.z))
            print(String(format: "use %.2f%@  folder heat %.2f  current place %.2f  relevance %.2f", b.U, b.usageKnown ? "" : " (usage unknown)", b.F, b.C, b.R))
            print(String(format: "value %.2f  importance %.2f  junk %.2f  expiry %.2f  gemini %+.2f  learned %+.2f  group of %d",
                         b.V, b.I, b.J, b.X, b.aiTerm, b.prior, b.groupSize))
            print("why: " + (s?.reasons ?? []).joined(separator: "; "))
            print(String(format: "(library context: %d folders with recent edits, %d review groups, %d learned keys — loaded in %.0f ms)",
                         ctx.folderHeat.count, ctx.groupSizes.count, ctx.priors.count, loaded * 1000))

        case "rescore":
            // Rules.reapply will do this as part of every recheck; this is the stand-alone version.
            let dry = flag("--dry-run")
            let ctx = ScoreContext.load(db: db)
            let loaded = Date()
            let recs = try db.allRecords()
            var changed = 0
            if dry {
                let c0 = Date()
                var sum = 0.0
                for r in recs { sum += Scores.compute(r, context: ctx)?.keep ?? 0 }
                let secs = Date().timeIntervalSince(c0)
                print(String(format: "computed %d scores in %.0f ms (%.1f µs/file, mean keep %.2f); context %.0f ms; decoding records %.1f s",
                             recs.count, secs * 1000, secs * 1e6 / Double(max(1, recs.count)), sum / Double(max(1, recs.count)),
                             loaded.timeIntervalSince(t0) * 1000, c0.timeIntervalSince(loaded)))
                break
            }
            try db.transaction {
                for var r in recs {
                    let s = Scores.compute(r, context: ctx)
                    if !Scores.materiallyDifferent(s, r.scores) { continue }
                    r.scores = s
                    try db.upsert(r, featurePrint: nil)
                    changed += 1
                }
            }
            print("scored \(recs.count) files, \(changed) changed " + String(format: "(context %.0f ms, total %.1f s)",
                  loaded.timeIntervalSince(t0) * 1000, Date().timeIntervalSince(t0)))

        case "score-plan":
            Scores.ensureIndexes(db: db)
            var bad = 0
            for (name, sql) in ScoreSQL.all {
                let plan = try db.query("EXPLAIN QUERY PLAN " + sql).compactMap { $0["detail"] as? String }
                // A full pass over rows (not a covering index) or the low-selectivity "live rows" index reads every record.
                let scan = plan.contains { ($0.hasPrefix("SCAN media") && !$0.contains("COVERING INDEX")) || $0.contains("media_missing") }
                if scan { bad += 1 }
                print((scan ? "✗ " : "✓ ") + name)
                for d in plan { print("    " + d) }
            }
            print(bad == 0 ? "no full scans of media" : "\(bad) queries scan the media table")

        case "chapters":
            let ch = Chapters.compute(db: db)
            let df = DateFormatter(); df.dateFormat = "MMM yyyy"; df.timeZone = TimeZone(identifier: "UTC")
            for c in ch { print(col(c.title, 30) + df.string(from: c.start) + " – " + df.string(from: c.end) + rcol("\(c.count)", 7) + " photos") }
            if ch.isEmpty { print("No chapters yet (needs photos with places spanning 3+ months).") }

        default: break
        }
    } catch { fail("\(error)") }

default:
    fail("Unknown command: \(command). Run \"keepwise help\" to see them all.")
}
