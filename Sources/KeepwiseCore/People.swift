import Foundation
import Accelerate

/// How close someone is to your core family, from how often (and how near) they stand with them in photos.
public enum Tier: String, Codable, Sendable, CaseIterable {
    case core, close, familiar, acquaintance, stranger

    public var title: String {
        switch self {
        case .core: "Core family"
        case .close: "Often together"
        case .familiar: "Regularly together"
        case .acquaintance: "Sometimes together"
        case .stranger: "Rarely together"
        }
    }
    /// What a photo of this person is worth, 0…1.
    public var weight: Double {
        switch self {
        case .core: 1.0
        case .close: 0.85
        case .familiar: 0.6
        case .acquaintance: 0.3
        case .stranger: 0.1
        }
    }
    public var rank: Int { Tier.allCases.firstIndex(of: self)! }
}

/// Whether a person's photos are protected from being junked.
public enum PersonPolicy: String, Codable, Sendable, CaseIterable {
    /// Decided by closeness: core family and close people are protected.
    case auto
    /// Always protect, whatever the closeness.
    case always
    /// Never protect (their photos are judged on quality alone).
    case never

    public var title: String {
        switch self {
        case .auto: "Automatic"
        case .always: "Always protect"
        case .never: "Don't protect"
        }
    }
}

public struct Person: Sendable, Identifiable, Hashable {
    public var id: Int64
    /// Nil for an unnamed group of faces ("Who's this?").
    public var name: String?
    public var aliases: [String]
    public var core: Bool
    public var policy: PersonPolicy
    public var hidden: Bool
    public var score: Double
    public var closeness: Double
    public var tier: Tier
    public var photoCount: Int
    public var bestFaceId: Int64?

    public var displayName: String { name ?? "Unnamed #\(id)" }
    public var isNamed: Bool { name != nil }
    public func matches(_ n: String) -> Bool {
        let l = n.lowercased()
        return name?.lowercased() == l || aliases.contains { $0.lowercased() == l }
    }
}

public struct PersonEdge: Sendable, Hashable {
    public var a: Int64, b: Int64
    /// Sum over shared photos of (1 + 1.5 × proximity) / √(other faces in the photo).
    public var weight: Double
    public var photos: Int
    /// Photos where they stand right next to each other.
    public var beside: Int
    public func other(_ id: Int64) -> Int64 { a == id ? b : a }
}

// MARK: - storage

extension Database {
    public func persons(includeMerged: Bool = false) throws -> [Person] {
        try query("SELECT * FROM persons" + (includeMerged ? "" : " WHERE merged_into IS NULL") + " ORDER BY id").map(Self.person)
    }

    public func person(id: Int64) throws -> Person? {
        try query("SELECT * FROM persons WHERE id=?", [id]).first.map(Self.person)
    }

    static func person(_ r: [String: Any]) -> Person {
        let aliases = (r["aliases"] as? String).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
        return Person(id: r["id"] as? Int64 ?? 0, name: r["name"] as? String, aliases: aliases,
                      core: (r["core"] as? Int64 ?? 0) != 0,
                      policy: PersonPolicy(rawValue: r["policy"] as? String ?? "") ?? .auto,
                      hidden: (r["hidden"] as? Int64 ?? 0) != 0,
                      score: r["score"] as? Double ?? 0, closeness: r["closeness"] as? Double ?? 0,
                      tier: Tier(rawValue: r["tier"] as? String ?? "") ?? .stranger,
                      photoCount: Int(r["photo_count"] as? Int64 ?? 0), bestFaceId: r["best_face_id"] as? Int64)
    }

    /// The person called `name` (or with it as an alias).
    public func person(named name: String) throws -> Person? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return nil }
        return try persons().first { $0.matches(n) }
    }

    /// Finds or creates the person called `name`.
    @discardableResult
    public func ensurePerson(named name: String) throws -> Person {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw DBError.sqlite("person name cannot be empty") }
        if let p = try person(named: n) { return p }
        try run("INSERT INTO persons(name, aliases, core, policy, created_at) VALUES(?, '[]', 0, 'auto', ?)",
                [n, ISO8601DateFormatter().string(from: Date())])
        return try person(id: lastInsertId())!
    }

    func newUnnamedPerson() throws -> Int64 {
        try run("INSERT INTO persons(name, aliases, core, policy, created_at) VALUES(NULL, '[]', 0, 'auto', ?)",
                [ISO8601DateFormatter().string(from: Date())])
        return lastInsertId()
    }

    func lastInsertId() -> Int64 {
        let row = (try? query("SELECT last_insert_rowid() AS id"))?.first
        return row?["id"] as? Int64 ?? 0
    }

    public func savePerson(_ p: Person) throws {
        let aliases = String(data: try JSONEncoder().encode(p.aliases), encoding: .utf8)
        try run("UPDATE persons SET name=?, aliases=?, core=?, policy=?, hidden=? WHERE id=?",
                [p.name, aliases, p.core ? 1 : 0, p.policy.rawValue, p.hidden ? 1 : 0, p.id])
        if let n = p.name { try run("UPDATE faces SET person=? WHERE person_id=?", [n, p.id]) }
    }

    public func edges() throws -> [PersonEdge] {
        try query("SELECT a, b, weight, photos, beside FROM person_edges").map {
            PersonEdge(a: $0["a"] as? Int64 ?? 0, b: $0["b"] as? Int64 ?? 0, weight: $0["weight"] as? Double ?? 0,
                       photos: Int($0["photos"] as? Int64 ?? 0), beside: Int($0["beside"] as? Int64 ?? 0))
        }
    }

    /// Face rows of one person (best first).
    public func faceIds(person id: Int64, limit: Int = 200) throws -> [(id: Int64, sha: String, status: String?)] {
        try query("""
            SELECT id, sha256, status FROM faces WHERE person_id=? AND status IN ('confirmed','seed','auto','cluster','suggested')
            ORDER BY CASE status WHEN 'confirmed' THEN 0 WHEN 'seed' THEN 1 WHEN 'auto' THEN 2 WHEN 'cluster' THEN 3 ELSE 4 END,
                     COALESCE(quality,0) * pixels DESC LIMIT ?
            """, [id, limit]).map { ($0["id"] as? Int64 ?? 0, $0["sha256"] as? String ?? "", $0["status"] as? String) }
    }
}

/// Everything the rules need to know about people, keyed by any spelling of their name.
public struct PeopleIndex: Sendable {
    public var byName: [String: Person] = [:]
    public var hasCore = false

    public init() {}
    public init(_ persons: [Person]) {
        for p in persons where p.name != nil {
            for n in [p.name!] + p.aliases { byName[n.lowercased()] = p }
            if p.core { hasCore = true }
        }
    }
    public static func load(_ db: Database) -> PeopleIndex { PeopleIndex((try? db.persons()) ?? []) }
    public subscript(_ name: String) -> Person? { byName[name.lowercased()] }
    public func canonical(_ name: String) -> String { self[name]?.name ?? name }
}

// MARK: - engine

/// Turns faces into people and people into closeness scores. Runs on-device, no API calls:
///
/// 1. Seeds each named person from photos Google Photos tagged with them, keeping only faces that agree with
///    each other (so a wrong Takeout name, or the other people in a group photo, don't become references).
/// 2. Recognises every other face against those people with ArcFace vectors: confident → recognised,
///    likely → a suggestion to confirm.
/// 3. Groups the remaining faces into unnamed people you can name later.
/// 4. Scores how close everyone is to the core family: each shared photo counts, standing right beside
///    them counts more, and a crowded photo counts less.
/// 5. Gives every photo an importance from the people in it.
public enum PeopleEngine {
    public static var autoThreshold: Float = 0.45
    public static var suggestThreshold: Float = 0.32
    public static var margin: Float = 0.06
    static let clusterThreshold: Float = 0.5
    static let seedThreshold: Float = 0.3
    static let minAutoPixels = 40
    static let minClusterPixels = 48

    public struct Summary: Sendable {
        public var faces = 0, seeds = 0, recognised = 0, suggested = 0, groups = 0, people = 0, photos = 0
    }

    struct Face {
        var id: Int64, sha: String
        var x: Double, y: Double, w: Double, h: Double
        var quality: Float, pixels: Int
        var v: [Float]?
        var personId: Int64?, status: String?, sim: Double?
        var rejected: Set<Int64>
        var oldPerson: String?
        var cx: Double { x + w / 2 }
        var cy: Double { y + h / 2 }
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        var r: Float = 0; vDSP_dotpr(a, 1, b, 1, &r, vDSP_Length(a.count)); return r
    }

    static func normalised(_ v: [Float]) -> [Float] {
        let n = dot(v, v).squareRoot(); return n > 0 ? v.map { $0 / n } : v
    }

    static func mean(_ vs: [[Float]]) -> [Float]? {
        guard let first = vs.first, !first.isEmpty else { return nil }
        var s = [Float](repeating: 0, count: first.count)
        var count = 0
        for v in vs where v.count == s.count {
            vDSP_vadd(s, 1, v, 1, &s, 1, vDSP_Length(s.count))
            count += 1
        }
        return count > 0 ? normalised(s) : nil
    }

    /// Similarity of a face to a person: the better of the centroid and the mean of the 3 closest references
    /// (people change with age; the closest references catch that).
    struct Model {
        var centroid: [Float]
        var refs: [[Float]]
        func score(_ v: [Float]) -> Float {
            let c = PeopleEngine.dot(v, centroid)
            let top = refs.map { PeopleEngine.dot(v, $0) }.sorted(by: >).prefix(3)
            return max(c, top.isEmpty ? c : top.reduce(0, +) / Float(top.count))
        }
    }

    /// Embeds any new faces (when the face model is installed), then runs the engine.
    @discardableResult
    public static func refresh(db: Database, progress: (String) -> Void = { _ in }) throws -> Summary {
        var activeModel: String?
        if let e = FaceEmbedder.shared() {
            activeModel = e.tag
            progress("reading faces")
            try FaceEmbedPass.run(db: db, embedder: e) { d, n in
                if d % 10 == 0 || d == n { progress("reading faces (\(d)/\(n))") }
            }
        }
        return try run(db: db, model: activeModel, progress: progress)
    }

    @discardableResult
    public static func run(db: Database, model: String? = nil, progress: (String) -> Void = { _ in }) throws -> Summary {
        var s = Summary()
        // ---- load
        let recs = try db.allRecords()   // videos too: their Google Photos names resolve to people
        var recsBySha: [String: [MediaRecord]] = [:]
        var activeShas: Set<String> = []
        for r in recs where !r.sha256.isEmpty {
            recsBySha[r.sha256, default: []].append(r)
            if r.missing != true && r.movedTo == nil { activeShas.insert(r.sha256) }
        }

        let faceRows = try db.query("""
            SELECT id, sha256, x, y, w, h, quality, pixels, embedding, emb_model, person_id, person, status, distance, rejected_ids FROM faces
            """)
        // Never compare vectors from two different ArcFace models against each other.
        let targetModel: String? = {
            if let model { return model }
            var counts: [String: Int] = [:]
            for r in faceRows where r["embedding"] != nil {
                if let m = r["emb_model"] as? String, !m.isEmpty { counts[m, default: 0] += 1 }
            }
            guard counts.count > 1 else { return nil }
            if let pref = AppConfig.load().faceModelSetting.map({ $0 + "/2" }), counts[pref] != nil { return pref }
            return counts.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
        }()

        var faces: [Face] = faceRows.map { r in
            let rej = (r["rejected_ids"] as? String).flatMap { try? JSONDecoder().decode([Int64].self, from: Data($0.utf8)) } ?? []
            let rowModel = r["emb_model"] as? String
            let usableEmb: [Float]? = {
                if let targetModel, rowModel != targetModel { return nil }
                guard let d = r["embedding"] as? Data else { return nil }
                let vec = FaceEmbedder.decode(d)
                return vec.isEmpty ? nil : vec
            }()
            return Face(id: r["id"] as? Int64 ?? 0, sha: r["sha256"] as? String ?? "",
                        x: r["x"] as? Double ?? 0, y: r["y"] as? Double ?? 0, w: r["w"] as? Double ?? 0, h: r["h"] as? Double ?? 0,
                        quality: Float(r["quality"] as? Double ?? 0), pixels: Int(r["pixels"] as? Int64 ?? 0),
                        v: usableEmb,
                        personId: r["person_id"] as? Int64, status: r["status"] as? String, sim: r["distance"] as? Double,
                        rejected: Set(rej), oldPerson: r["person"] as? String)
        }
        // Faces in a client's photos or in stock pictures aren't your people: they stay out, unless you confirmed one.
        let notes = try db.folderNotes()
        if !notes.isEmpty {
            let elsewhere = Set(recsBySha.filter { $0.value.allSatisfy { !notes.isPersonal($0.folder) } }.keys)
            let out = faces.filter { elsewhere.contains($0.sha) && $0.status != "confirmed" }
            try db.transaction {
                for f in out where f.personId != nil || f.status != nil || f.oldPerson != nil {
                    try db.run("UPDATE faces SET person_id=NULL, person=NULL, status=NULL, distance=NULL WHERE id=?", [f.id])
                }
            }
            let ids = Set(out.map(\.id))
            faces.removeAll { ids.contains($0.id) }
        }
        s.faces = faces.count
        let before = Dictionary(uniqueKeysWithValues: faces.map { ($0.id, ($0.personId, $0.status, $0.sim)) })

        // ---- 1. named people from Google Photos, your own names and confirmed faces
        progress("finding people")
        for r in recs { for n in (r.takeout?.people ?? []) + (r.userPeople ?? []) where !n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { try db.ensurePerson(named: n) } }
        for i in faces.indices where faces[i].status == "confirmed" {
            if faces[i].personId == nil, let n = faces[i].oldPerson, !n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                faces[i].personId = try db.ensurePerson(named: n).id
            }
            if faces[i].personId == nil { faces[i].status = nil }
        }
        // Legacy rejections (feature-print era): the face's photo lists the rejected name.
        for i in faces.indices where faces[i].status == "rejected" { faces[i].status = nil; faces[i].personId = nil }
        var persons = try db.persons()
        let index = PeopleIndex(persons)
        var personById = Dictionary(uniqueKeysWithValues: persons.map { ($0.id, $0) })
        // Merged people: follow the link.
        var mergedInto: [Int64: Int64] = [:]
        for row in try db.query("SELECT id, merged_into FROM persons WHERE merged_into IS NOT NULL") {
            if let a = row["id"] as? Int64, let b = row["merged_into"] as? Int64 { mergedInto[a] = b }
        }
        func live(_ id: Int64?) -> Int64? {
            var id = id, hops = 0
            while let i = id, let n = mergedInto[i], hops < 10 { id = n; hops += 1 }
            return id
        }
        for i in faces.indices { faces[i].personId = live(faces[i].personId); faces[i].rejected = Set(faces[i].rejected.compactMap(live)) }

        // Who each photo says is in it, and who you said isn't.
        func namedIn(_ sha: String) -> (Set<Int64>, Set<Int64>) {
            var yes = Set<Int64>(), no = Set<Int64>()
            for r in recsBySha[sha] ?? [] {
                for n in (r.takeout?.people ?? []) + (r.userPeople ?? []) { if let p = index[n] { yes.insert(p.id) } }
                for n in r.rejectedPeople ?? [] { if let p = index[n] { no.insert(p.id) } }
            }
            return (yes.subtracting(no), no)
        }
        var named: [String: Set<Int64>] = [:], denied: [String: Set<Int64>] = [:]
        for sha in recsBySha.keys { let (y, n) = namedIn(sha); if !y.isEmpty { named[sha] = y }; if !n.isEmpty { denied[sha] = n } }

        let facesBySha = Dictionary(grouping: faces.indices, by: { faces[$0].sha })
        func allowed(_ f: Face, _ pid: Int64) -> Bool { !f.rejected.contains(pid) && !(denied[f.sha]?.contains(pid) ?? false) }

        // Clear everything the engine decides, keep what you decided.
        for i in faces.indices where faces[i].status != "confirmed" {
            faces[i].status = nil; faces[i].sim = nil
            faces[i].personId = faces[i].personId.flatMap { personById[$0]?.isNamed == false ? $0 : nil }  // keep unnamed-group hint
        }

        // ---- 2. seeds: per named person, the faces that agree across the photos tagged with them
        progress("learning faces")
        var models: [Int64: Model] = [:]
        var refsByPerson: [Int64: [[Float]]] = [:]
        for f in faces where f.status == "confirmed" { if let p = f.personId, let v = f.v { refsByPerson[p, default: []].append(v) } }
        var seedClaims: [Int: (Int64, Float)] = [:]   // face index → (person, similarity)
        for p in persons where p.isNamed {
            let shas = named.filter { $0.value.contains(p.id) }.map(\.key).sorted()
            let confirmedShas = Set(faces.filter { $0.status == "confirmed" && $0.personId == p.id }.map(\.sha))
            var candidates: [[Int]] = []   // per photo, usable face indices
            for sha in shas where !confirmedShas.contains(sha) {
                let idx = (facesBySha[sha] ?? []).filter { i in
                    let f = faces[i]
                    return f.v != nil && f.pixels >= minAutoPixels && f.status != "confirmed" && allowed(f, p.id)
                }
                if !idx.isEmpty { candidates.append(idx) }
            }
            var centroid = mean(refsByPerson[p.id] ?? [])
            if centroid == nil {
                // Anchor: the face that has a look-alike in the most other tagged photos.
                let sample = Array(candidates.prefix(300))
                var best: (Int, Int, Float) = (-1, -1, -1)   // (face, support, quality)
                for (pi, photo) in sample.enumerated() {
                    for i in photo {
                        var support = 0
                        for (qi, other) in sample.enumerated() where qi != pi {
                            if other.contains(where: { dot(faces[i].v!, faces[$0].v!) >= 0.35 }) { support += 1 }
                        }
                        // A single-face photo is strong evidence on its own.
                        let score = support * 2 + (photo.count == 1 ? 1 : 0)
                        if score > best.1 || (score == best.1 && faces[i].quality > best.2) { best = (i, score, faces[i].quality) }
                    }
                }
                guard best.0 >= 0, best.1 >= 2 || (sample.count == 1 && sample[0].count == 1) else { continue }
                var group = [faces[best.0].v!]
                for photo in sample {
                    let m = photo.map { ($0, dot(faces[best.0].v!, faces[$0].v!)) }.max { $0.1 < $1.1 }!
                    if m.0 != best.0, m.1 >= 0.35 { group.append(faces[m.0].v!) }
                }
                centroid = mean(group)
            }
            guard var c = centroid else { continue }
            var seeds: [(Int, Float)] = []
            for _ in 0..<2 {
                seeds = candidates.compactMap { photo in
                    let m = photo.map { ($0, dot(c, faces[$0].v!)) }.max { $0.1 < $1.1 }!
                    return m.1 >= seedThreshold ? m : nil
                }
                let vs = seeds.map { faces[$0.0].v! } + (refsByPerson[p.id] ?? []) + (refsByPerson[p.id] ?? [])
                if let m = mean(vs) { c = m }
            }
            for (i, sim) in seeds where sim > (seedClaims[i]?.1 ?? -1) { seedClaims[i] = (p.id, sim) }
        }
        for (i, (pid, sim)) in seedClaims {
            faces[i].personId = pid; faces[i].status = "seed"; faces[i].sim = Double(sim); s.seeds += 1
        }
        for p in persons where p.isNamed {
            let vs = faces.filter { $0.personId == p.id && ($0.status == "confirmed" || $0.status == "seed") }
                .sorted { $0.quality * Float($0.pixels) > $1.quality * Float($1.pixels) }.compactMap(\.v)
            if let c = mean(vs) { models[p.id] = Model(centroid: c, refs: Array(vs.prefix(60))) }
        }

        // ---- 3. recognise everyone else
        progress("recognising faces")
        for i in faces.indices where faces[i].status == nil {
            guard let v = faces[i].v else { continue }
            var best: (Int64, Float)? = nil, second: Float = -1
            for (pid, m) in models where allowed(faces[i], pid) {
                let sc = m.score(v)
                if sc > (best?.1 ?? -1) { second = best?.1 ?? -1; best = (pid, sc) } else if sc > second { second = sc }
            }
            guard let (pid, sc) = best else { continue }
            if sc >= autoThreshold, sc - second >= margin, faces[i].pixels >= minAutoPixels {
                faces[i].personId = pid; faces[i].status = "auto"; faces[i].sim = Double(sc)
            } else if sc >= suggestThreshold {
                faces[i].personId = pid; faces[i].status = "suggested"; faces[i].sim = Double(sc)
            }
        }
        // One person appears once per photo: keep the strongest face, demote the rest.
        for (_, idx) in facesBySha {
            var bestFor: [Int64: Int] = [:]
            let rank = ["confirmed": 4.0, "seed": 3.0, "auto": 2.0, "suggested": 1.0]
            for i in idx {
                guard let pid = faces[i].personId, let r = rank[faces[i].status ?? ""] else { continue }
                if let j = bestFor[pid] {
                    let rj = rank[faces[j].status ?? ""]! + (faces[j].sim ?? 0), ri = r + (faces[i].sim ?? 0)
                    let loser = ri > rj ? j : i
                    if ri > rj { bestFor[pid] = i }
                    if faces[loser].status != "confirmed" { faces[loser].personId = nil; faces[loser].status = nil; faces[loser].sim = nil }
                } else { bestFor[pid] = i }
            }
        }
        s.recognised = faces.filter { $0.status == "auto" }.count
        s.suggested = faces.filter { $0.status == "suggested" }.count

        // ---- 4. unnamed groups from the faces nobody matched
        progress("grouping unknown faces")
        let loose = faces.indices.filter { i in
            faces[i].status == nil && faces[i].v != nil && faces[i].pixels >= minClusterPixels && faces[i].quality >= 0.2
        }.sorted { (faces[$0].quality, -faces[$0].id) > (faces[$1].quality, -faces[$1].id) }
        var clusters: [(sum: [Float], norm: [Float], members: [Int], shas: Set<String>)] = []
        for i in loose {
            let v = faces[i].v!
            var best = -1, bestSim: Float = clusterThreshold
            for (k, c) in clusters.enumerated() where !c.shas.contains(faces[i].sha) && c.norm.count == v.count {   // nobody appears twice in a photo
                let sim = dot(v, c.norm)
                if sim >= bestSim { best = k; bestSim = sim }
            }
            if best >= 0 {
                vDSP_vadd(clusters[best].sum, 1, v, 1, &clusters[best].sum, 1, vDSP_Length(v.count))
                clusters[best].norm = normalised(clusters[best].sum)
                clusters[best].members.append(i); clusters[best].shas.insert(faces[i].sha)
            } else { clusters.append((v, normalised(v), [i], [faces[i].sha])) }
        }
        var claimed = Set<Int64>()
        for c in clusters {
            let shas = Set(c.members.map { faces[$0].sha })
            guard shas.count >= 2 else { for i in c.members { faces[i].personId = nil }; continue }
            // Keep the id of the unnamed person most of these faces belonged to last time.
            let votes = Dictionary(grouping: c.members.compactMap { faces[$0].personId }, by: { $0 }).mapValues(\.count)
            var pid = votes.filter { !claimed.contains($0.key) && personById[$0.key]?.isNamed == false }.max { $0.value < $1.value }?.key
            if pid == nil { pid = try db.newUnnamedPerson() }
            claimed.insert(pid!)
            let centroid = normalised(c.sum)
            for i in c.members { faces[i].personId = pid; faces[i].status = "cluster"; faces[i].sim = Double(dot(faces[i].v!, centroid)) }
        }
        for i in faces.indices where faces[i].status == nil { faces[i].personId = nil }
        s.groups = claimed.count

        // Unnamed people with no faces left go away (unless you set something on them).
        persons = try db.persons()
        let used = Set(faces.compactMap(\.personId))
        for p in persons where !p.isNamed && !used.contains(p.id) && p.policy == .auto && !p.hidden && !p.core {
            try db.run("DELETE FROM persons WHERE id=?", [p.id])
        }
        persons = try db.persons()
        personById = Dictionary(uniqueKeysWithValues: persons.map { ($0.id, $0) })

        // ---- write faces that changed
        try db.transaction {
            for f in faces {
                let old = before[f.id]
                if old?.0 == f.personId && old?.1 == f.status && abs((old?.2 ?? -9) - (f.sim ?? -9)) < 0.0005 { continue }
                try db.run("UPDATE faces SET person_id=?, person=?, status=?, distance=? WHERE id=?",
                           [f.personId, f.personId.flatMap { personById[$0]?.name }, f.status, f.sim, f.id])
            }
        }

        // ---- 5. who is in each photo, closeness and importance
        progress("scoring closeness")
        let present: Set<String> = ["confirmed", "seed", "auto", "cluster"]
        struct Seen { var pid: Int64; var face: Face? }
        var photoPeople: [String: [Seen]] = [:]
        var faceCount: [String: Int] = [:]
        for (sha, idx) in facesBySha { faceCount[sha] = idx.filter { faces[$0].pixels >= 24 }.count }
        for sha in Set(recsBySha.keys) {
            var seen: [Int64: Seen] = [:]
            for i in facesBySha[sha] ?? [] where present.contains(faces[i].status ?? "") {
                if let p = faces[i].personId { seen[p] = Seen(pid: p, face: faces[i]) }
            }
            for pid in named[sha] ?? [] where seen[pid] == nil { seen[pid] = Seen(pid: pid, face: nil) }
            if !seen.isEmpty { photoPeople[sha] = Array(seen.values) }
        }
        let coreIds = Set(persons.filter(\.core).map(\.id))
        var edges: [Pair: PersonEdge] = [:]
        var photoCount: [Int64: Int] = [:]
        var score: [Int64: Double] = [:]
        for (sha, ppl) in photoPeople where activeShas.contains(sha) {
            for p in ppl { photoCount[p.pid, default: 0] += 1 }
            guard ppl.count >= 2 else { continue }
            let n = max(faceCount[sha] ?? 0, ppl.count)
            let crowd = Double(max(1, n - 1)).squareRoot()
            // Closeness: each photo with the core family counts once, more when standing right beside one of
            // them, more again with several of them, less in a crowd.
            for p in ppl {
                let core = ppl.filter { $0.pid != p.pid && coreIds.contains($0.pid) }
                guard !core.isEmpty else { continue }
                let prox = core.map { proximity(p.face, $0.face) }.max() ?? 0
                score[p.pid, default: 0] += (1 + 1.5 * prox) / crowd * (1 + 0.25 * Double(core.count - 1))
            }
            for i in 0..<ppl.count {
                for j in (i + 1)..<ppl.count {
                    let prox = proximity(ppl[i].face, ppl[j].face)
                    let key = Pair(ppl[i].pid, ppl[j].pid)
                    var e = edges[key] ?? PersonEdge(a: key.a, b: key.b, weight: 0, photos: 0, beside: 0)
                    e.weight += (1 + 1.5 * prox) / crowd
                    e.photos += 1
                    if prox >= 0.5 { e.beside += 1 }
                    edges[key] = e
                }
            }
        }
        var tiers: [Int64: Tier] = [:]
        try db.transaction {
            try db.exec("DELETE FROM person_edges")
            for e in edges.values {
                try db.run("INSERT INTO person_edges(a, b, weight, photos, beside) VALUES(?,?,?,?,?)",
                           [e.a, e.b, e.weight, e.photos, e.beside])
            }
            for p in persons {
                let count = photoCount[p.id] ?? 0
                // You are often behind the camera: photos of someone on their own count a little too.
                let sc = (score[p.id] ?? 0) + 0.25 * log2(1 + Double(count))
                let closeness = p.core ? 1 : 1 - exp(-sc / 5)
                let tier: Tier = p.core ? .core : closeness >= 0.8 ? .close : closeness >= 0.5 ? .familiar
                    : closeness >= 0.2 ? .acquaintance : .stranger
                tiers[p.id] = tier
                let best = faces.filter { $0.personId == p.id && present.contains($0.status ?? "") && activeShas.contains($0.sha) }
                    .max { $0.quality * Float(min($0.pixels, 400)) < $1.quality * Float(min($1.pixels, 400)) }?.id
                try db.run("UPDATE persons SET score=?, closeness=?, tier=?, photo_count=?, best_face_id=? WHERE id=?",
                           [sc, closeness, tier.rawValue, count, best, p.id])
            }
        }
        s.people = persons.filter { (photoCount[$0.id] ?? 0) > 0 }.count

        // ---- 6. mirror onto the photos (batched transactions; skip no-op rewrites on 0-face non-people records)
        progress("updating photos")
        struct PhotoUpdate { let path: String; let names: [String]?; let sugg: [String: Double]?; let importance: Double? }
        var pendingUpdates: [PhotoUpdate] = []
        for (sha, rs) in recsBySha {
            let ppl = photoPeople[sha] ?? []
            let names = ppl.compactMap { personById[$0.pid]?.name }
                .sorted {
                    let r0 = tiers[index[$0]?.id ?? -1]?.rank ?? 9
                    let r1 = tiers[index[$1]?.id ?? -1]?.rank ?? 9
                    return r0 != r1 ? r0 < r1 : $0.lowercased() < $1.lowercased()
                }
            var sugg: [String: Double] = [:]
            for i in facesBySha[sha] ?? [] where faces[i].status == "suggested" {
                if let pid = faces[i].personId, let n = personById[pid]?.name, !names.contains(n) { sugg[n] = max(sugg[n] ?? 0, faces[i].sim ?? 0) }
            }
            let importance: Double? = ppl.isEmpty ? nil
                : 1 - ppl.reduce(1.0) { $0 * (1 - (tiers[$1.pid] ?? .stranger).weight) }
            let newSugg = sugg.isEmpty ? nil : sugg
            for r in rs {
                let newNames: [String]? = (names.isEmpty && r.recognizedPeople == nil && r.vision.faceCount == 0) ? nil : names
                if r.recognizedPeople == newNames && r.suggestedPeople == newSugg && r.importance.map({ ($0 * 1000).rounded() }) == importance.map({ ($0 * 1000).rounded() }) { continue }
                pendingUpdates.append(PhotoUpdate(path: r.path, names: newNames, sugg: newSugg, importance: importance))
            }
        }
        for start in stride(from: 0, to: pendingUpdates.count, by: 200) {
            let chunk = pendingUpdates[start..<min(start + 200, pendingUpdates.count)]
            try db.transaction {
                for u in chunk {
                    guard var rec = try db.record(path: u.path) else { continue }
                    rec.recognizedPeople = u.names
                    rec.suggestedPeople = u.sugg
                    rec.importance = u.importance
                    try db.upsert(rec, featurePrint: nil)
                }
            }
        }
        s.photos = photoPeople.count
        return s
    }

    struct Pair: Hashable {
        let a: Int64, b: Int64
        init(_ x: Int64, _ y: Int64) { a = min(x, y); b = max(x, y) }
    }

    /// 1 when two faces are side by side, falling to 0 at ~5 face-widths apart.
    static func proximity(_ f: Face?, _ g: Face?) -> Double {
        guard let f, let g else { return 0 }
        let fw = (f.w + g.w) / 2, fh = (f.h + g.h) / 2
        guard fw > 0, fh > 0 else { return 0 }
        let d = (pow((f.cx - g.cx) / fw, 2) + pow((f.cy - g.cy) / fh, 2)).squareRoot()
        return max(0, min(1, 1 - (d - 1.6) / 3.4))
    }

    // MARK: - your corrections

    /// "This face is <name>": confirm it, put the name on the photo and its exact copies.
    public static func name(face id: Int64, as name: String, db: Database) throws {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let sha = try db.query("SELECT sha256 FROM faces WHERE id=?", [id]).first?["sha256"] as? String else { return }
        let p = try db.ensurePerson(named: n)
        try db.run("UPDATE faces SET person_id=?, person=?, status='confirmed', distance=NULL WHERE id=?", [p.id, p.name, id])
        for path in try db.paths(sha: sha) {
            try db.modify(path) { r in
                var u = r.userPeople ?? []
                if !u.contains(where: { p.matches($0) }) { u.append(p.name!) }
                r.userPeople = u
                r.rejectedPeople = r.rejectedPeople?.filter { !p.matches($0) }
            }
        }
    }

    /// "That's not them": never put this face (or this photo) under that person again.
    public static func reject(face id: Int64, db: Database) throws {
        guard let row = try db.query("SELECT sha256, person_id, rejected_ids FROM faces WHERE id=?", [id]).first,
              let sha = row["sha256"] as? String else { return }
        guard let pid = row["person_id"] as? Int64 else { return }
        var rej = (row["rejected_ids"] as? String).flatMap { try? JSONDecoder().decode([Int64].self, from: Data($0.utf8)) } ?? []
        if !rej.contains(pid) { rej.append(pid) }
        try db.run("UPDATE faces SET person_id=NULL, person=NULL, status=NULL, distance=NULL, rejected_ids=? WHERE id=?",
                   [String(data: try JSONEncoder().encode(rej), encoding: .utf8), id])
        guard let p = try db.person(id: pid), let name = p.name else { return }
        // Only reject the name for the whole photo if no other face there is them.
        let others = try db.query("SELECT 1 FROM faces WHERE sha256=? AND person_id=? AND id<>? AND status IN ('confirmed','seed','auto')",
                                  [sha, pid, id])
        guard others.isEmpty else { return }
        for path in try db.paths(sha: sha) {
            try db.modify(path) { r in
                var rr = r.rejectedPeople ?? []
                if !rr.contains(where: { p.matches($0) }) { rr.append(name) }
                r.rejectedPeople = rr
                r.userPeople = r.userPeople?.filter { !p.matches($0) }
                r.suggestedPeople = r.suggestedPeople?.filter { !p.matches($0.key) }
            }
        }
    }

    /// Give a person (often an unnamed group) a name. If someone already has that name, the two are merged.
    public static func rename(person id: Int64, to name: String, db: Database) throws {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, var p = try db.person(id: id) else { return }
        if let other = try db.person(named: n), other.id != id {
            try merge(id, into: other.id, db: db); return
        }
        if let old = p.name, old.lowercased() != n.lowercased(), !p.aliases.contains(where: { $0.lowercased() == old.lowercased() }) {
            p.aliases.append(old)   // keep the old spelling so Google Photos' name still maps here
        }
        p.name = n
        p.aliases.removeAll { $0.lowercased() == n.lowercased() }
        try db.savePerson(p)
        // Unnamed group faces become confirmed references once you name the group.
        try db.run("UPDATE faces SET status='confirmed' WHERE person_id=? AND status='cluster'", [id])
    }

    /// Two people are the same: move `from` into `into`, keeping all names as aliases.
    public static func merge(_ from: Int64, into: Int64, db: Database) throws {
        // Resolve any prior merge chain on `into` and prevent self-cycles.
        var target = into
        var hops = 0
        while hops < 10,
              let next = try db.query("SELECT merged_into FROM persons WHERE id=?", [target]).first?["merged_into"] as? Int64 {
            if next == from { return }
            target = next
            hops += 1
        }
        guard from != target, let a = try db.person(id: from), var b = try db.person(id: target) else { return }
        for n in ([a.name].compactMap { $0 } + a.aliases) where !b.matches(n) { b.aliases.append(n) }
        b.core = b.core || a.core
        if b.policy == .auto { b.policy = a.policy }
        let clusterStatus = b.isNamed ? "confirmed" : "cluster"
        try db.transaction {
            try db.savePerson(b)
            try db.run("UPDATE faces SET person_id=?, person=?, status=CASE WHEN status='cluster' THEN ? ELSE status END WHERE person_id=?",
                       [target, b.name, clusterStatus, from])
            try db.run("UPDATE persons SET merged_into=? WHERE id=?", [target, from])
        }
    }

    /// Bring people over from another Keepwise library (e.g. a backup taken before starting a fresh one): their
    /// names, other names, core-family flag and protection, plus up to `perPerson` of their clearest face vectors as
    /// recognition references. The reference faces are stored under `ref:<sha>` so they never count as photos in
    /// this library; they only teach recognition who's who. Run `refresh` afterwards. Returns (people, faces).
    @discardableResult
    public static func importPeople(from other: Database, into db: Database, perPerson: Int = 40) throws -> (Int, Int) {
        var people = 0, refs = 0
        let theirs = try other.persons().filter(\.isNamed)
        var have = Set(try db.query("SELECT person_id, sha256 FROM faces WHERE sha256 LIKE 'ref:%'").compactMap { r -> String? in
            guard let pid = r["person_id"] as? Int64, let sha = r["sha256"] as? String else { return nil }
            return "\(pid)|\(sha)"
        })
        for o in theirs {
            guard let name = o.name else { continue }
            var p = try db.ensurePerson(named: name)
            for a in o.aliases where !p.matches(a) { p.aliases.append(a) }
            p.core = p.core || o.core
            if p.policy == .auto { p.policy = o.policy }
            p.hidden = p.hidden && o.hidden
            try db.savePerson(p)
            people += 1
            let rows = try other.query("""
                SELECT sha256, x, y, w, h, quality, pixels, embedding, emb_model FROM faces
                WHERE person_id=? AND status IN ('confirmed','seed','auto') AND embedding IS NOT NULL
                ORDER BY (CASE status WHEN 'confirmed' THEN 3 WHEN 'seed' THEN 2 ELSE 1 END) DESC,
                         quality * MIN(pixels, 400) DESC
                LIMIT ?
                """, [o.id, perPerson])
            try db.transaction {
                for r in rows {
                    guard let sha = r["sha256"] as? String else { continue }
                    let refSha = sha.hasPrefix("ref:") ? sha : "ref:" + sha
                    let key = "\(p.id)|\(refSha)"
                    guard have.insert(key).inserted else { continue }
                    try db.run("""
                        INSERT INTO faces(sha256, x, y, w, h, quality, pixels, embedding, emb_model, person_id, person, status)
                        VALUES(?,?,?,?,?,?,?,?,?,?,?, 'confirmed')
                        """, [refSha, r["x"], r["y"], r["w"], r["h"], r["quality"], r["pixels"], r["embedding"],
                              r["emb_model"], p.id, p.name])
                    refs += 1
                }
            }
        }
        return (people, refs)
    }

    /// Forget another spelling (e.g. a typo added by mistake). The main name can't be removed this way.
    public static func removeAlias(_ alias: String, from id: Int64, db: Database) throws {
        guard var p = try db.person(id: id) else { return }
        let before = p.aliases.count
        p.aliases.removeAll { $0.lowercased() == alias.lowercased() }
        if p.aliases.count != before { try db.savePerson(p) }
    }

    /// Add another spelling ("Papa" for Rajesh). Anyone already called that is merged in.
    public static func addAlias(_ alias: String, to id: Int64, db: Database) throws {
        let n = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, var p = try db.person(id: id), !p.matches(n) else { return }
        if let other = try db.person(named: n), other.id != id { try merge(other.id, into: id, db: db); return }
        p.aliases.append(n)
        try db.savePerson(p)
    }
}
