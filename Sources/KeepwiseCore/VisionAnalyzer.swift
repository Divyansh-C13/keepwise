import Foundation
import Vision
import CoreGraphics

/// All on-device Apple Vision work for one image, in a single request handler pass.
public enum VisionAnalyzer {
    public struct Output {
        public var info = VisionInfo()
        /// Archived VNFeaturePrintObservation, used for near-duplicate grouping.
        public var featurePrint: Data?
        /// Faces with an archived feature print of the face crop (nil for faces too small to compare).
        public var faces: [(FaceInfo, Data?)] = []
        public var errors: [String] = []
    }

    public enum Mode: Sendable {
        case photo
        case video
        case document
    }

    private static let textHintLabels: Set<String> = [
        "document", "receipt", "text", "screenshot", "paper", "sign", "poster", "book",
        "envelope", "menu", "chart", "diagram", "whiteboard", "screen", "newspaper",
        "magazine", "letter", "handwriting", "label", "card", "ticket", "invoice"
    ]

    public static func analyze(_ image: CGImage, ocr: Bool = true, mode: Mode = .photo) -> Output {
        var out = Output()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])

        if mode == .document {
            let faces = VNDetectFaceRectanglesRequest()
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = true
            text.automaticallyDetectsLanguage = true
            var requests: [VNRequest] = [faces]
            if ocr { requests.append(text) }
            do { try handler.perform(requests) } catch { out.errors.append("vision: \(error.localizedDescription)") }
            out.info.faceCount = faces.results?.count ?? 0
            if let lines = text.results {
                let strings = lines.compactMap { $0.topCandidates(1).first }.filter { $0.confidence > 0.3 }.map(\.string)
                out.info.textLineCount = strings.count
                out.info.text = String(strings.joined(separator: "\n").prefix(4000))
            }
            return out
        }

        let aesthetics = VNCalculateImageAestheticsScoresRequest()
        let faces = VNDetectFaceRectanglesRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        let classify = VNClassifyImageRequest()
        let printReq = VNGenerateImageFeaturePrintRequest()
        let fastText = VNRecognizeTextRequest()
        fastText.recognitionLevel = .fast
        fastText.usesLanguageCorrection = false

        var requests: [VNRequest] = [aesthetics, faces, humans, classify]
        if mode == .photo { requests.append(printReq) }
        if ocr { requests.append(fastText) }
        do { try handler.perform(requests) } catch { out.errors.append("vision: \(error.localizedDescription)") }

        if let a = aesthetics.results?.first {
            out.info.aesthetic = a.overallScore
            out.info.isUtility = a.isUtility
        }
        let faceObs = faces.results ?? []
        out.info.faceCount = faceObs.count
        if !faceObs.isEmpty {
            let fq = VNDetectFaceCaptureQualityRequest()
            fq.inputFaceObservations = faceObs
            try? handler.perform([fq])
            var qualityPool = fq.results ?? []
            out.info.faceQuality = qualityPool.compactMap { $0.faceCaptureQuality }.max()
            if mode == .photo {
                for f in faceObs.prefix(30) {
                    let b = f.boundingBox
                    let px = Int(b.width * Double(image.width))
                    var matchedQuality: Float?
                    if let idx = qualityPool.indices.min(by: {
                        let a = qualityPool[$0].boundingBox, c = qualityPool[$1].boundingBox
                        let da = abs(a.midX - b.midX) + abs(a.midY - b.midY) + abs(a.width - b.width)
                        let dc = abs(c.midX - b.midX) + abs(c.midY - b.midY) + abs(c.width - b.width)
                        return da < dc
                    }) {
                        let m = qualityPool[idx].boundingBox
                        if abs(m.midX - b.midX) + abs(m.midY - b.midY) + abs(m.width - b.width) < max(0.02, b.width * 0.25) {
                            matchedQuality = qualityPool.remove(at: idx).faceCaptureQuality
                        }
                    }
                    let info = FaceInfo(x: b.minX, y: 1 - b.maxY, w: b.width, h: b.height,
                                        quality: matchedQuality, pixels: px)
                    out.faces.append((info, nil))
                }
            }
        }
        if let m = QualityAnalyzer.measure(image) {
            out.info.sharpness = m.sharpness; out.info.brightness = m.brightness
            out.info.darkShare = m.darkShare; out.info.brightShare = m.brightShare
        }
        out.info.humanCount = humans.results?.count ?? 0
        out.info.labels = (classify.results ?? [])
            .filter { $0.confidence >= 0.15 }
            .prefix(12)
            .map { VisionLabel(label: $0.identifier, confidence: ($0.confidence * 1000).rounded() / 1000) }
        if ocr {
            let hasFastText = !(fastText.results?.isEmpty ?? true)
            let looksLikeTextImage = out.info.isUtility == true
                || out.info.labels.contains { lbl in textHintLabels.contains { lbl.label.lowercased().contains($0) } }
            if hasFastText || looksLikeTextImage {
                let accurateText = VNRecognizeTextRequest()
                accurateText.recognitionLevel = .accurate
                accurateText.usesLanguageCorrection = true
                accurateText.automaticallyDetectsLanguage = true
                try? handler.perform([accurateText])
                let lines = accurateText.results ?? fastText.results ?? []
                let strings = lines.compactMap { $0.topCandidates(1).first }.filter { $0.confidence > 0.3 }.map(\.string)
                out.info.textLineCount = strings.count
                out.info.text = String(strings.joined(separator: "\n").prefix(4000))
            }
        }
        if mode == .photo, let fp = printReq.results?.first {
            out.featurePrint = try? NSKeyedArchiver.archivedData(withRootObject: fp, requiringSecureCoding: true)
        }
        return out
    }

    public static func unarchiveFeaturePrint(_ data: Data) -> VNFeaturePrintObservation? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
    }

    public static func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) -> Float? {
        var d: Float = 0
        do { try a.computeDistance(&d, to: b) } catch { return nil }
        return d
    }
}
