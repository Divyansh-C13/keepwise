import Foundation
import CoreGraphics

/// Computes ArcFace vectors for faces that don't have one from the current model yet.
public enum FaceEmbedPass {
    public struct Summary { public var files = 0; public var faces = 0; public var failed = 0 }

    @discardableResult
    public static func run(db: Database, embedder: FaceEmbedder, maxPixel: Int = 1600,
                           progress: (Int, Int) -> Void = { _, _ in }) throws -> Summary {
        var s = Summary()
        let rows = try db.query("""
            SELECT f.id, f.sha256, f.x, f.y, f.w, f.h FROM faces f
            WHERE f.pixels >= 24 AND (f.emb_model IS NULL OR f.emb_model != ?) ORDER BY f.sha256
            """, [embedder.tag])
        guard !rows.isEmpty else { return s }

        struct FaceJob: Sendable { let id: Int64; let box: CGRect }
        struct FileJob: Sendable { let path: String; let faces: [FaceJob] }

        // Resolve local non-dataless paths in one pass before parallel decoding/embedding.
        let bySha = Dictionary(grouping: rows, by: { $0["sha256"] as? String ?? "" })
        var jobs: [FileJob] = []
        jobs.reserveCapacity(bySha.count)
        let fm = FileManager.default
        for (sha, faces) in bySha {
            guard !sha.isEmpty, !sha.hasPrefix("ref:"), !sha.hasPrefix("cloud:") else { continue }
            guard let path = try db.paths(sha: sha).first(where: { p in
                fm.fileExists(atPath: p) && !CloudPlaceholder.isDataless(URL(fileURLWithPath: p))
            }) else { continue }
            // Stored boxes are top-left based; Vision wants bottom-left.
            let mapped: [FaceJob] = faces.compactMap { f in
                guard let id = f["id"] as? Int64 else { return nil }
                let x = f["x"] as? Double ?? 0, y = f["y"] as? Double ?? 0, w = f["w"] as? Double ?? 0, h = f["h"] as? Double ?? 0
                return FaceJob(id: id, box: CGRect(x: x, y: 1 - y - h, width: w, height: h))
            }
            if !mapped.isEmpty { jobs.append(FileJob(path: path, faces: mapped)) }
        }
        guard !jobs.isEmpty else { return s }

        // Process in batches of 20 files: decode + landmarks run in parallel across cores, then commit in 1 transaction.
        let total = jobs.count
        var done = 0
        let chunkSize = 20
        for start in stride(from: 0, to: jobs.count, by: chunkSize) {
            if Task.isCancelled { break }
            let slice = Array(jobs[start..<min(start + chunkSize, jobs.count)])
            let resultsLock = NSLock()
            var batchResults: [(id: Int64, vector: [Float]?)] = []
            var batchFiles = 0
            let workerCap = DispatchSemaphore(value: min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)))
            DispatchQueue.concurrentPerform(iterations: slice.count) { idx in
                if Task.isCancelled { return }
                workerCap.wait(); defer { workerCap.signal() }
                autoreleasepool {
                    let job = slice[idx]
                    guard let img = ImageMetadata.thumbnail(URL(fileURLWithPath: job.path), maxPixel: maxPixel) else { return }
                    let vectors = embedder.embed(img, boxes: job.faces.map(\.box))
                    let pairs = zip(job.faces, vectors).map { ($0.id, $1) }
                    resultsLock.lock()
                    batchResults.append(contentsOf: pairs)
                    batchFiles += 1
                    resultsLock.unlock()
                }
            }
            if !batchResults.isEmpty {
                try db.transaction {
                    for (faceId, vec) in batchResults {
                        try db.saveEmbedding(face: faceId, vector: vec, model: embedder.tag)
                        if vec == nil { s.failed += 1 } else { s.faces += 1 }
                    }
                }
                s.files += batchFiles
            }
            done += slice.count
            progress(done, total)
        }
        return s
    }
}
