import Foundation
import CoreGraphics

/// Cheap on-device image-quality measures (no model, ~2 ms per photo).
public enum QualityAnalyzer {
    public struct Measures {
        /// Standard deviation of the Laplacian in the sharpest tile of a 4×4 grid (0…~100).
        /// Using the sharpest tile means a portrait with a soft background still counts as sharp.
        public var sharpness: Float
        /// Mean luminance 0…1.
        public var brightness: Float
        /// Share of pixels that are nearly black / nearly white.
        public var darkShare: Float
        public var brightShare: Float
    }

    public static func measure(_ image: CGImage, side: Int = 512) -> Measures? {
        let scale = Double(side) / Double(max(image.width, image.height))
        let w = max(16, Int(Double(image.width) * min(1, scale))), h = max(16, Int(Double(image.height) * min(1, scale)))
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }

        var sum = 0.0, dark = 0, bright = 0
        for p in pixels { sum += Double(p); if p < 20 { dark += 1 } else if p > 240 { bright += 1 } }
        let n = Float(w * h)

        // Laplacian per pixel, accumulated per tile.
        let tiles = 4
        var tSum = [Double](repeating: 0, count: tiles * tiles), tSq = tSum, tN = tSum
        for y in 1..<(h - 1) {
            let ty = min(tiles - 1, y * tiles / h)
            for x in 1..<(w - 1) {
                let i = y * w + x
                let l = 4 * Double(pixels[i]) - Double(pixels[i - 1]) - Double(pixels[i + 1]) - Double(pixels[i - w]) - Double(pixels[i + w])
                let t = ty * tiles + min(tiles - 1, x * tiles / w)
                tSum[t] += l; tSq[t] += l * l; tN[t] += 1
            }
        }
        var best = 0.0
        for t in 0..<(tiles * tiles) where tN[t] > 0 {
            let mean = tSum[t] / tN[t]
            best = max(best, (tSq[t] / tN[t] - mean * mean).squareRoot())
        }
        return Measures(sharpness: Float(best), brightness: Float(sum / Double(w * h) / 255),
                        darkShare: Float(dark) / n, brightShare: Float(bright) / n)
    }
}
