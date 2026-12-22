import Foundation
import CoreML
import Vision
import CoreGraphics
import ImageIO

/// Face identity vectors from an ArcFace model (InsightFace w600k, converted to Core ML; runs on the Neural Engine).
/// Pipeline: Vision face landmarks → 5-point similarity alignment to the ArcFace template → 112×112 crop → 512-d vector.
/// Two photos of the same person typically have cosine similarity > ~0.4; different people < ~0.25.
public final class FaceEmbedder: @unchecked Sendable {

    public let modelName: String
    /// Stored with each vector; bump the suffix when the pipeline changes so old vectors are recomputed.
    public var tag: String { modelName + "/2" }
    private let model: MLModel
    private let constraint: MLImageConstraint
    private let lock = NSLock()

    /// ArcFace template: left eye, right eye, nose tip, left mouth corner, right mouth corner (112×112, y down).
    static let template: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
    ]

    /// Writable folder holding models (and compiled `.mlmodelc` caches): Application Support/Keepwise/models.
    public static var modelsDirectory: URL { Keepwise.supportDirectory.appendingPathComponent("models", isDirectory: true) }

    /// Optional read-only models bundled inside `Keepwise.app/Contents/Resources/models`.
    public static var bundledModelsDirectory: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("models", isDirectory: true)
    }

    public static func modelSearchDirectories(supportDir: URL = modelsDirectory,
                                              bundleDir: URL? = bundledModelsDirectory) -> [URL] {
        var dirs = [supportDir]
        if let bundleDir, bundleDir.standardizedFileURL.path != supportDir.standardizedFileURL.path {
            dirs.append(bundleDir)
        }
        return dirs
    }

    public static func locateModel(_ id: String, in directories: [URL] = modelSearchDirectories()) -> (compiled: URL?, package: URL?) {
        let fm = FileManager.default
        var compiled: URL?
        var package: URL?
        for dir in directories {
            if compiled == nil {
                let c = dir.appendingPathComponent("\(id).mlmodelc")
                if fm.fileExists(atPath: c.path) { compiled = c }
            }
            if package == nil {
                let p = dir.appendingPathComponent("\(id).mlpackage")
                if fm.fileExists(atPath: p.path) { package = p }
            }
        }
        return (compiled, package)
    }

    /// The face models Keepwise knows, best first.
    public struct ModelInfo: Sendable, Identifiable {
        public var id: String
        public var title: String
        public var summary: String
        public var detail: String
        public var sizeMB: Int
    }

    public static let catalog: [ModelInfo] = [
        ModelInfo(id: "w600k_r50", title: "Best — High Accuracy", summary: "Most accurate, especially for family members who look alike",
                  detail: "Recommended for most Macs. Best at telling apart siblings, parents and children across different ages and lighting. Runs privately on this Mac; uses about 83 MB of disk space.",
                  sizeMB: 83),
        ModelInfo(id: "w600k_mbf", title: "Fast — Lightweight", summary: "About 2× faster, uses less disk space",
                  detail: "A smaller on-device model that runs about twice as fast and uses only 7 MB of disk space. Great for very large libraries, though slightly less strict with look-alike relatives.",
                  sizeMB: 7),
    ]

    public static var anyInstalled: Bool { catalog.contains { isInstalled($0.id) } }

    public static func isInstalled(_ id: String) -> Bool {
        let found = locateModel(id)
        return found.compiled != nil || found.package != nil
    }

    nonisolated(unsafe) private static var cache: [String: FaceEmbedder] = [:]
    private static let cacheLock = NSLock()

    /// The model chosen in Settings (or the best installed), loaded once per process. Nil when none is installed.
    public static func shared(config: AppConfig = AppConfig.load()) -> FaceEmbedder? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        let order = ([config.faceModelSetting].compactMap { $0 } + catalog.map(\.id)).filter(isInstalled)
        for id in order {
            if let e = cache[id] { return e }
            if let e = try? FaceEmbedder(name: id) { cache[id] = e; return e }
        }
        return nil
    }

    public init(name: String) throws {
        let fm = FileManager.default
        let found = Self.locateModel(name)
        let loadURL: URL
        if let existingCompiled = found.compiled {
            loadURL = existingCompiled
        } else if let package = found.package {
            let tmp = try MLModel.compileModel(at: package)
            let target = Self.modelsDirectory.appendingPathComponent("\(name).mlmodelc")
            do {
                try fm.createDirectory(at: Self.modelsDirectory, withIntermediateDirectories: true)
                try? fm.removeItem(at: target)
                try fm.moveItem(at: tmp, to: target)
                loadURL = target
            } catch {
                // If Application Support isn't writable (e.g., restricted sandbox), load from the temp compiled URL.
                loadURL = tmp
            }
        } else {
            throw CocoaError(.fileNoSuchFile)
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        model = try MLModel(contentsOf: loadURL, configuration: cfg)
        guard let c = model.modelDescription.inputDescriptionsByName["face"]?.imageConstraint else { throw CocoaError(.featureUnsupported) }
        constraint = c
        modelName = name
    }

    /// Embeddings for faces in `image`. `boxes` are Vision bounding boxes (normalised, origin bottom-left).
    /// Returns nil for a face whose landmarks can't be found.
    public func embed(_ image: CGImage, boxes: [CGRect]) -> [[Float]?] {
        guard !boxes.isEmpty else { return [] }
        let observations = boxes.map { VNFaceObservation(boundingBox: $0) }
        let req = VNDetectFaceLandmarksRequest()
        req.inputFaceObservations = observations
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
        // Vision doesn't promise to return faces in the order given: match each result back to its box.
        var remaining = req.results ?? []
        let size = CGSize(width: image.width, height: image.height)
        return boxes.map { box in
            func gap(_ o: VNFaceObservation) -> CGFloat {
                abs(o.boundingBox.midX - box.midX) + abs(o.boundingBox.midY - box.midY) + abs(o.boundingBox.width - box.width)
            }
            guard let k = remaining.indices.min(by: { gap(remaining[$0]) < gap(remaining[$1]) }),
                  gap(remaining[k]) < max(0.02, box.width * 0.25) else { return nil }
            let obs = remaining.remove(at: k)
            guard let lm = obs.landmarks,
                  let points = Self.fivePoints(lm, imageSize: size),
                  let aligned = Self.align(image, points) else { return nil }
            if let dir = ProcessInfo.processInfo.environment["KEEPWISE_ALIGN_DUMP"] { Self.dump(aligned, dir: dir) }
            return vector(aligned)
        }
    }

    /// Debug: write aligned crops as PNGs.
    static func dump(_ img: CGImage, dir: String) {
        let url = URL(fileURLWithPath: dir).appendingPathComponent(UUID().uuidString.prefix(8) + ".png")
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    }

    func vector(_ face: CGImage) -> [Float]? {
        guard let input = try? MLFeatureValue(cgImage: face, constraint: constraint, options: nil),
              let provider = try? MLDictionaryFeatureProvider(dictionary: ["face": input]) else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let out = try? model.prediction(from: provider),
              let arr = out.featureValue(for: "embedding")?.multiArrayValue else { return nil }
        var v = [Float](repeating: 0, count: arr.count)
        for i in 0..<arr.count { v[i] = arr[i].floatValue }
        let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return n > 0 ? v.map { $0 / n } : nil
    }

    /// Eyes, nose tip and mouth corners in image pixels (origin top-left), ordered like `template`.
    static func fivePoints(_ lm: VNFaceLandmarks2D, imageSize: CGSize) -> [CGPoint]? {
        func pts(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint]? {
            guard let r, r.pointCount > 0 else { return nil }
            return r.pointsInImage(imageSize: imageSize).map { CGPoint(x: $0.x, y: imageSize.height - $0.y) }
        }
        func centre(_ p: [CGPoint]) -> CGPoint {
            CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
        }
        guard let e1 = pts(lm.leftPupil).map(centre) ?? pts(lm.leftEye).map(centre),
              let e2 = pts(lm.rightPupil).map(centre) ?? pts(lm.rightEye).map(centre),
              let nose = pts(lm.noseCrest) ?? pts(lm.nose),
              let lips = pts(lm.outerLips) else { return nil }
        // Build an orientation-independent face frame so rotated/sideways/upside-down faces align properly.
        let mouthMid = centre(lips)
        let eyeMid = CGPoint(x: (e1.x + e2.x) / 2, y: (e1.y + e2.y) / 2)
        let rawDown = CGPoint(x: mouthMid.x - eyeMid.x, y: mouthMid.y - eyeMid.y)
        let downLen = hypot(rawDown.x, rawDown.y)
        guard downLen > 1 else { return nil }
        let down = CGPoint(x: rawDown.x / downLen, y: rawDown.y / downLen)
        // Image "right" perpendicular to face "down" in top-left y-down coords: (-down.y, down.x) points to image-left,
        // (down.y, -down.x) points to image-right when upright (down = (0, 1) -> right = (1, 0)).
        let right = CGPoint(x: down.y, y: -down.x)
        func proj(_ p: CGPoint, _ axis: CGPoint) -> CGFloat { (p.x - eyeMid.x) * axis.x + (p.y - eyeMid.y) * axis.y }
        let leftEye = proj(e1, right) <= proj(e2, right) ? e1 : e2
        let rightEye = proj(e1, right) <= proj(e2, right) ? e2 : e1
        let tip = nose.max { proj($0, down) < proj($1, down) }!
        let mouthL = lips.min { proj($0, right) < proj($1, right) }!
        let mouthR = lips.max { proj($0, right) < proj($1, right) }!
        return [leftEye, rightEye, tip, mouthL, mouthR]
    }

    /// Least-squares similarity transform (rotation, uniform scale, translation) mapping src → dst.
    static func similarity(_ src: [CGPoint], _ dst: [CGPoint]) -> CGAffineTransform {
        let n = CGFloat(src.count)
        let sx = src.map(\.x).reduce(0, +) / n, sy = src.map(\.y).reduce(0, +) / n
        let dx = dst.map(\.x).reduce(0, +) / n, dy = dst.map(\.y).reduce(0, +) / n
        var a: CGFloat = 0, b: CGFloat = 0, den: CGFloat = 0
        for (p, q) in zip(src, dst) {
            let px = p.x - sx, py = p.y - sy, qx = q.x - dx, qy = q.y - dy
            a += px * qx + py * qy
            b += px * qy - py * qx
            den += px * px + py * py
        }
        guard den > 0 else { return .identity }
        a /= den; b /= den
        // [x'; y'] = [a -b; b a] [x - sx; y - sy] + [dx; dy]
        return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: dx - a * sx + b * sy, ty: dy - b * sx - a * sy)
    }

    /// 112×112 RGB crop of the face, aligned to the template.
    static func align(_ image: CGImage, _ points: [CGPoint]) -> CGImage? {
        let m = similarity(points, template)   // image (top-left) → face (top-left)
        let H = CGFloat(image.height), S: CGFloat = 112
        // Core Graphics is y-up on both sides: flip, apply, flip back.
        let toTopLeft = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: H)
        let toBottomLeft = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: S)
        let t = toTopLeft.concatenating(m).concatenating(toBottomLeft)
        guard let ctx = CGContext(data: nil, width: 112, height: 112, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
        ctx.concatenate(t)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: H))
        return ctx.makeImage()
    }

    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return -1 }
        var s: Float = 0
        for i in a.indices { s += a[i] * b[i] }
        return s
    }

    public static func encode(_ v: [Float]) -> Data { v.withUnsafeBufferPointer { Data(buffer: $0) } }
    public static func decode(_ d: Data) -> [Float] {
        guard d.count >= MemoryLayout<Float>.size, d.count % MemoryLayout<Float>.size == 0 else { return [] }
        var out = [Float](repeating: 0, count: d.count / MemoryLayout<Float>.size)
        out.withUnsafeMutableBytes { dst in _ = d.copyBytes(to: dst) }
        return out
    }
}
