import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import KeepwiseCore

/// Thumbnails: separate grid & hero memory caches → sharded disk cache (Application Support/Keepwise/thumbs/<aa>/<key>.jpg) → generate.
/// Disk JPEGs are decoded off the main thread via ImageIO; decodes are concurrency-capped; writes happen asynchronously
/// after returning the image; disk cache is LRU-pruned to stay under 500 MB.
actor ThumbnailStore {
    static let shared = ThumbnailStore()

    private let gridMemory = NSCache<NSString, NSImage>()
    private let heroMemory = NSCache<NSString, NSImage>()
    private let dir: URL

    private enum Outcome: Sendable { case image(NSImage, Int), failed, cancelled }
    private final class Flight {
        let task: Task<Outcome, Never>
        var waiters = Set<UUID>()
        init(_ t: Task<Outcome, Never>) { task = t }
    }
    private var inFlight: [String: Flight] = [:]
    /// Failed keys expire after 60 s so transient network/drive hiccups recover automatically.
    private var failed: [String: Date] = [:]
    private let failedTTL: TimeInterval = 60

    // Bounded decode concurrency so fast scrolling never floods the CPU/disk with 100+ simultaneous decodes.
    private let maxConcurrentDecodes = 6
    private var activeDecodes = 0
    private var decodeWaiters: [(id: UUID, cont: CheckedContinuation<Bool, Never>)] = []

    private var writesSincePrune = 0
    private var pruning = false
    private let maxDiskBytes: Int64 = 500 * 1024 * 1024
    private let pruneTargetBytes: Int64 = 400 * 1024 * 1024
    private var pressureSource: DispatchSourceMemoryPressure?

    /// Sizes up to this are written to the disk cache; larger (inspector, review) live only in heroMemory.
    static let diskMaxSize = 720

    init() {
        dir = Keepwise.supportDirectory.appendingPathComponent("thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        gridMemory.totalCostLimit = 220 * 1024 * 1024
        gridMemory.countLimit = 2000
        heroMemory.totalCostLimit = 64 * 1024 * 1024
        heroMemory.countLimit = 16

        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        src.setEventHandler {
            Task { await ThumbnailStore.shared.evictMemory() }
        }
        src.resume()
        pressureSource = src

        // Schedule a gentle startup LRU check so existing bloated caches trim down without slowing launch.
        Task.detached(priority: .background) {
            try? await Task.sleep(for: .seconds(15))
            await ThumbnailStore.shared.pruneDiskIfNeeded(force: true)
        }
    }

    private func evictMemory() {
        gridMemory.removeAllObjects()
        heroMemory.removeAllObjects()
    }

    private func cache(for size: Int) -> NSCache<NSString, NSImage> {
        size > Self.diskMaxSize ? heroMemory : gridMemory
    }

    /// Stable across launches (String.hashValue is seeded per process): the content hash, else FNV-1a of the path.
    nonisolated static func key(path: String, sha: String, size: Int) -> String {
        if !sha.isEmpty {
            let safe = sha.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
            return "\(safe)-\(size)"
        }
        var h: UInt64 = 0xcbf29ce484222325
        for b in path.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return "p\(String(h, radix: 16))-\(size)"
    }

    private func diskFile(for key: String) -> (sharded: URL, legacy: URL) {
        let prefix = String(key.prefix(2))
        let shardDir = dir.appendingPathComponent(prefix, isDirectory: true)
        return (shardDir.appendingPathComponent(key + ".jpg"), dir.appendingPathComponent(key + ".jpg"))
    }

    private func acquireDecodeSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeDecodes < maxConcurrentDecodes {
            activeDecodes += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                decodeWaiters.append((id, cont))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let idx = decodeWaiters.firstIndex(where: { $0.id == id }) {
            let w = decodeWaiters.remove(at: idx)
            w.cont.resume(returning: false)
        }
    }

    private func releaseDecodeSlot() {
        if !decodeWaiters.isEmpty {
            let next = decodeWaiters.removeFirst()
            next.cont.resume(returning: true)
        } else {
            activeDecodes = max(0, activeDecodes - 1)
        }
    }

    /// Preview a disconnected drive without opening its source URL or waiting for a volume mount.
    func savedPreview(path: String, sha: String) -> NSImage? {
        let sizes = [480, 720, 240]
        for size in sizes {
            let key = Self.key(path: path, sha: sha, size: size)
            if let image = gridMemory.object(forKey: key as NSString) { return image }
        }
        for size in sizes {
            let key = Self.key(path: path, sha: sha, size: size)
            let files = diskFile(for: key)
            if let (image, cost) = Self.decodeCachedJPEG(files.sharded) ?? Self.decodeCachedJPEG(files.legacy) {
                gridMemory.setObject(image, forKey: key as NSString, cost: cost)
                return image
            }
        }
        return nil
    }

    func thumbnail(path: String, sha: String, kind: MediaKind, size: Int = 480,
                   priority: TaskPriority = .userInitiated) async -> NSImage? {
        let key = Self.key(path: path, sha: sha, size: size)
        let mem = cache(for: size)
        if let m = mem.object(forKey: key as NSString) { return m }
        if let failedAt = failed[key] {
            if Date().timeIntervalSince(failedAt) < failedTTL { return nil }
            failed[key] = nil
        }
        if Task.isCancelled { return nil }
        let flight: Flight
        if let f = inFlight[key] { flight = f } else {
            let files = diskFile(for: key)
            let persist = size <= Self.diskMaxSize
            flight = Flight(Task.detached(priority: priority) { [weak self] in
                guard let self else { return .cancelled }
                guard await self.acquireDecodeSlot() else { return .cancelled }
                defer { Task { await self.releaseDecodeSlot() } }
                return await Self.make(path: path, kind: kind, size: size,
                                       shardedFile: files.sharded, legacyFile: files.legacy,
                                       persist: persist)
            })
            inFlight[key] = flight
        }
        let id = UUID()
        flight.waiters.insert(id)
        let outcome = await withTaskCancellationHandler {
            await flight.task.value
        } onCancel: {
            Task { await self.leave(key, id) }
        }
        flight.waiters.remove(id)
        if inFlight[key] === flight { inFlight[key] = nil }
        switch outcome {
        case .image(let img, let cost):
            mem.setObject(img, forKey: key as NSString, cost: cost)
            return img
        case .failed:
            if failed.count > 5000 { failed.removeAll() }
            failed[key] = Date()
            return nil
        case .cancelled:
            return nil
        }
    }

    /// Warm the cache (review prefetch) at low priority.
    func prefetch(path: String, sha: String, kind: MediaKind, size: Int) {
        Task { _ = await thumbnail(path: path, sha: sha, kind: kind, size: size, priority: .utility) }
    }

    /// Forget failed keys (e.g. after Put Back or drive reconnect) so files are retried immediately.
    func forgetFailures() { failed.removeAll() }

    /// Current size of the on-disk thumbnail cache in bytes.
    func cacheSizeBytes() async -> Int64 {
        let root = dir
        return await Task.detached(priority: .utility) {
            var total: Int64 = 0
            let fm = FileManager.default
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
            while let u = e.nextObject() as? URL {
                if let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                    total += Int64(v.fileSize ?? 0)
                }
            }
            return total
        }.value
    }

    /// Removes all cached thumbnails from disk and memory.
    func clearDiskCache() async {
        evictMemory()
        failed.removeAll()
        let root = dir
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            if let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                for u in items { try? fm.removeItem(at: u) }
            }
        }.value
    }

    private func noteDiskWrite() {
        writesSincePrune += 1
        if writesSincePrune >= 500 {
            writesSincePrune = 0
            pruneDiskIfNeeded(force: false)
        }
    }

    private func pruneDiskIfNeeded(force: Bool) {
        guard !pruning else { return }
        pruning = true
        let root = dir, limit = maxDiskBytes, target = pruneTargetBytes
        Task.detached(priority: .background) {
            defer { Task { await ThumbnailStore.shared.finishPrune() } }
            let fm = FileManager.default
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]) else { return }
            var entries: [(url: URL, size: Int64, date: Date)] = []
            var total: Int64 = 0
            while let u = e.nextObject() as? URL {
                guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                      v.isRegularFile == true else { continue }
                let sz = Int64(v.fileSize ?? 0)
                total += sz
                entries.append((u, sz, v.contentModificationDate ?? .distantPast))
            }
            guard total > limit || (force && total > limit) else { return }
            entries.sort { $0.date < $1.date }
            for entry in entries {
                if total <= target { break }
                try? fm.removeItem(at: entry.url)
                total -= entry.size
            }
        }
    }

    private func finishPrune() { pruning = false }

    private func leave(_ key: String, _ id: UUID) {
        guard let f = inFlight[key] else { return }
        f.waiters.remove(id)
        if f.waiters.isEmpty { f.task.cancel(); inFlight[key] = nil }
    }

    /// Decodes a cached JPEG eagerly off the main thread via ImageIO (avoids main-thread JPEG decompression during draw).
    private static func decodeCachedJPEG(_ file: URL) -> (NSImage, Int)? {
        guard let src = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), cg.width * cg.height * 4)
    }

    /// Writes a thumbnail JPEG atomically in the background using ImageIO (faster than NSBitmapImageRep).
    private static func writeJPEGAsync(_ cg: CGImage, to file: URL) {
        Task.detached(priority: .background) {
            let fm = FileManager.default
            let parent = file.deletingLastPathComponent()
            if !fm.fileExists(atPath: parent.path) {
                try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            let tmp = parent.appendingPathComponent(".tmp-\(UUID().uuidString).jpg")
            guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { try? fm.removeItem(at: tmp); return }
            if fm.fileExists(atPath: file.path) {
                _ = try? fm.replaceItemAt(file, withItemAt: tmp)
            } else {
                try? fm.moveItem(at: tmp, to: file)
            }
            await ThumbnailStore.shared.noteDiskWrite()
        }
    }

    @MainActor
    private static var extensionIcons: [String: NSImage] = [:]

    @MainActor
    private static func fileIcon(for path: String) -> NSImage {
        let ext = (path as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let cached = extensionIcons[ext] { return cached }
        let icon: NSImage
        if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
            icon = NSWorkspace.shared.icon(for: type)
        } else {
            icon = NSWorkspace.shared.icon(forFile: path)
        }
        icon.size = NSSize(width: 256, height: 256)
        if !ext.isEmpty { extensionIcons[ext] = icon }
        return icon
    }

    private static func make(path: String, kind: MediaKind, size: Int, shardedFile: URL, legacyFile: URL, persist: Bool) async -> Outcome {
        if Task.isCancelled { return .cancelled }
        if let (img, cost) = decodeCachedJPEG(shardedFile) ?? decodeCachedJPEG(legacyFile) {
            return .image(img, cost)
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return .failed }
        // Never trigger iCloud downloads by opening evicted placeholders while scrolling.
        if CloudPlaceholder.isDataless(url) {
            let icon = await fileIcon(for: path)
            return .image(icon, 256 * 256 * 4)
        }
        var cg: CGImage?
        if !kind.isVisualMedia {
            if let q = await FileReader.preview(url, maxPixel: size) { cg = q }
            else {
                let icon = await fileIcon(for: path)
                return .image(icon, 256 * 256 * 4)   // not cached on disk: icons have transparency, and JPEG would turn it black
            }
        } else if kind == .video {
            let asset = AVURLAsset(url: url)
            let dur = (try? await asset.load(.duration)).flatMap { $0.isNumeric && $0.seconds.isFinite && $0.seconds > 0 ? $0.seconds : nil }
            let targetSec = dur.map { min(1.0, $0 / 2) } ?? 1.0
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: size, height: size)
            gen.requestedTimeToleranceBefore = .positiveInfinity
            gen.requestedTimeToleranceAfter = .positiveInfinity
            cg = await withTaskCancellationHandler {
                try? await gen.image(at: CMTime(seconds: targetSec, preferredTimescale: 600)).image
            } onCancel: {
                gen.cancelAllCGImageGeneration()
            }
        } else {
            cg = ImageMetadata.thumbnail(url, maxPixel: size)
        }
        if Task.isCancelled { return .cancelled }
        guard let cg else { return .failed }
        if persist { writeJPEGAsync(cg, to: shardedFile) }
        return .image(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), cg.width * cg.height * 4)
    }
}
