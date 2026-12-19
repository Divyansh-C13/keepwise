import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Claude models Keepwise can use, with Anthropic's first-party prices (US$ per million tokens).
public enum ClaudeModels {
    public struct Info: Sendable, Identifiable, Hashable {
        public var id: String
        public var name: String
        public var input: Double
        public var output: Double
        public var cacheRead: Double
        /// Server-side fallback on a safety decline is available for this model.
        public var fallbacks: Bool
        public var blurb: String
    }

    public static let defaultModel = "claude-haiku-5-5"   // cheapest; good enough for keep/junk sorting (see design 2026-12-16)

    public static let catalog: [Info] = [
        .init(id: "claude-opus-5-5", name: "Claude Opus 5.5", input: 4, output: 20, cacheRead: 0.20, fallbacks: true,
              blurb: "Most careful judgement on what is worth keeping; best on handwriting, multilingual text and documents. About $0.01–0.02 a photo."),
        .init(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", input: 2, output: 10, cacheRead: 0.10, fallbacks: true,
              blurb: "Nearly as good as Opus at half the price. About $0.005–0.01 a photo."),
        .init(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", input: 0.10, output: 0.50, cacheRead: 0.01, fallbacks: false,
              blurb: "Very cheap and fast for big libraries; weaker on subtle keep/junk calls. Well under $0.001 a photo."),
        .init(id: "claude-fable-5-2", name: "Claude Fable 5.2", input: 8, output: 40, cacheRead: 0.20, fallbacks: true,
              blurb: "Anthropic's most capable model; overkill for sorting and twice Opus's price."),
    ]

    public static func info(_ id: String) -> Info? { catalog.first { $0.id == id } }

    /// Cost of one request. Cache writes bill at 1.25x input, cache reads at the cache-read rate.
    public static func cost(model: String, input: Int, output: Int, cacheRead: Int, cacheWrite: Int) -> Double {
        let p = info(model) ?? catalog[0]
        let m = 1_000_000.0
        return Double(input) * p.input / m + Double(output) * p.output / m
            + Double(cacheRead) * p.cacheRead / m + Double(cacheWrite) * p.input * 1.25 / m
    }
}

/// Anthropic Messages API over URLSession (Swift has no official Anthropic SDK). One request per file returns the
/// keep/junk decision and, when asked, the description together, so the image is sent once.
public struct ClaudeClient: Sendable {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"
    let session: URLSession

    public init() {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 180
        c.timeoutIntervalForResource = 300
        session = URLSession(configuration: c)
    }

    public struct Usage: Sendable {
        public var input = 0, output = 0, cacheRead = 0, cacheWrite = 0
        public var total: Int { input + output + cacheRead + cacheWrite }
    }

    public struct Result {
        /// Same shape as Gemini Decision answers, so one parser serves both.
        public var answers: [String: [String: Any]]
        public var description: Data?
        public var usage: Usage
        public var model: String
    }

    public func analyze(model: String, key: String, effort: String, jpeg: Data?, isFile: Bool,
                        context: String, describe: Bool, describeHints: String?) async throws -> Result {
        var content: [[String: Any]] = []
        if let jpeg {
            content.append(["type": "image",
                            "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]])
        }
        var text = "About this \(isFile ? "file" : "photo"):\n" + context
        if let describeHints, !describeHints.isEmpty { text += "\n" + describeHints }
        text += describe ? "\n\nReturn the decision and the description." : "\n\nReturn the decision only (description: null)."
        content.append(["type": "text", "text": text])

        var body: [String: Any] = [
            "model": model,
            "max_tokens": 8000,
            // Stable across every request, so it is cached and billed at the cache-read rate after the first call
            // (when it is long enough for the model's minimum cacheable prefix).
            "system": [["type": "text", "text": ClaudePrompts.system(isFile: isFile), "cache_control": ["type": "ephemeral"]]],
            "messages": [["role": "user", "content": content]],
            "output_config": ["effort": effort,
                              "format": ["type": "json_schema", "schema": ClaudePrompts.schema(isFile: isFile, describe: describe)]],
        ]
        var beta: String?
        if ClaudeModels.info(model)?.fallbacks == true {
            // A safety decline is retried server-side on the model Anthropic recommends for that category.
            body["fallbacks"] = "default"; beta = "server-side-fallback-2026-07-01"
        }
        let j = try await post(body: body, key: key, beta: beta)

        var usage = Usage()
        if let u = j["usage"] as? [String: Any] {
            usage.input = u["input_tokens"] as? Int ?? 0
            usage.output = u["output_tokens"] as? Int ?? 0
            usage.cacheRead = u["cache_read_input_tokens"] as? Int ?? 0
            usage.cacheWrite = u["cache_creation_input_tokens"] as? Int ?? 0
        }
        let stop = j["stop_reason"] as? String
        if stop == "refusal" {
            let cat = ((j["stop_details"] as? [String: Any])?["category"] as? String) ?? "unspecified"
            throw GeminiError.blocked("Claude declined (\(cat))")
        }
        let blocks = j["content"] as? [[String: Any]] ?? []
        let out = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        func parse(_ d: Data?) -> [String: Any]? { d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
        guard let obj = parse(out.data(using: .utf8)) ?? parse(extractJSONObject(out)) else {
            if stop == "max_tokens" { throw GeminiError.parse("Claude ran out of output tokens before finishing JSON") }
            throw GeminiError.parse("Claude returned no JSON: \(out.prefix(300))")
        }

        let d = obj["decision"] as? [String: Any] ?? [:]
        var answers: [String: [String: Any]] = [:]
        for k in ["keep", "forwarded", "screenshot", "important_document", "accidental", "people_present", "personal", "outdated"] {
            if let v = (d[k] as? NSNumber)?.doubleValue { answers[k] = ["noul": min(1, max(0, v))] }
        }
        if let c = d["category"] as? String {
            let conf = min(1, max(0, (d["category_confidence"] as? NSNumber)?.doubleValue ?? 1))
            answers["category"] = ["choice": c, "probabilities": [c: conf]]
        }
        if let q = d["quality"] as? String, let i = ClaudePrompts.qualityLevels.firstIndex(of: q) {
            answers["quality"] = ["score": Double(i)]
        }
        if let e = d["event"] as? String { answers["event"] = ["choice": e] }
        if let s = d["setting"] as? String { answers["setting"] = ["choice": s] }
        var desc: Data?
        if let dd = obj["description"] as? [String: Any] { desc = try? JSONSerialization.data(withJSONObject: dd) }
        return Result(answers: answers, description: desc, usage: usage, model: j["model"] as? String ?? model)
    }

    /// A one-token request: checks the key works and the model is reachable. Costs a fraction of a cent.
    public func ping(model: String, key: String) async throws -> String {
        let j = try await post(body: ["model": model, "max_tokens": 16,
                                      "messages": [["role": "user", "content": "Reply with the word OK."]]],
                               key: key, beta: nil)
        return j["model"] as? String ?? model
    }

    /// End-to-end check of key, model, schema and parsing on a tiny generated picture (a blank grey square, so the
    /// expected answer is "accidental, junk"). Costs about a cent on Opus, far less on Haiku.
    public func selfTest(model: String, key: String, effort: String) async throws -> Result {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw GeminiError.parse("no context") }
        ctx.setFillColor(CGColor(red: 0.45, green: 0.45, blue: 0.45, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
        let out = NSMutableData()
        guard let img = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { throw GeminiError.parse("no jpeg") }
        CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
        return try await analyze(model: model, key: key, effort: effort, jpeg: out as Data, isFile: false,
                                 context: "File: IMG_0001.jpg\nDate: 2024-05-01", describe: true, describeHints: nil)
    }

    func post(body: [String: Any], key: String, beta: String?) async throws -> [String: Any] {
        var req = URLRequest(url: Self.endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if let beta { req.setValue(beta, forHTTPHeaderField: "anthropic-beta") }
        // Keep the structured output schema identical across requests and worker processes.
        req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let data: Data, resp: URLResponse
        try AppConfig.requireNetwork()
        do { (data, resp) = try await session.data(for: req) }
        catch { throw GeminiError.transport(error.localizedDescription) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard code == 200 else {
            let header = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after")
            let retry = Self.parseRetryAfter(header)
            throw Self.classify(code: code, json: j, raw: data, retryAfter: retry)
        }
        return j
    }

    static func parseRetryAfter(_ header: String?) -> Double? {
        guard let h = header?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty else { return nil }
        if let secs = Double(h) { return secs }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return df.date(from: h).map { max(1, $0.timeIntervalSinceNow) }
    }

    static func classify(code: Int, json: [String: Any], raw: Data, retryAfter: Double?) -> GeminiError {
        let err = json["error"] as? [String: Any]
        let type = err?["type"] as? String ?? ""
        let msg = (err?["message"] as? String) ?? String(data: raw.prefix(300), encoding: .utf8) ?? "HTTP \(code)"
        switch code {
        case 429: return .rateLimited(retryAfter: retryAfter, perDay: false, message: msg)
        case 408: return .transport(msg)
        case 500, 502, 503, 504, 529: return .overloaded(msg)
        case 401, 403: return .auth(msg)
        case 400 where msg.lowercased().contains("credit balance"): return .auth("Anthropic account has no credit: \(msg)")
        case 400, 404, 413, 422: return .badRequest(type.isEmpty ? msg : "\(type): \(msg)")
        default: return .http(code, msg)
        }
    }
}

/// Instructions and the JSON schema for Claude. Built from the same questions and categories Gemini gets.
public enum ClaudePrompts {
    public static let qualityLevels = ["unusable", "poor", "acceptable", "good", "excellent"]
    static let events = ["wedding", "festival_religious", "birthday_party", "travel_trip", "school_work", "daily_life", "none"]
    static let settings = ["indoor", "outdoor", "unclear"]

    static func instructions(_ q: [String: Any]) -> String {
        q.keys.sorted().compactMap { k -> String? in
            guard let v = q[k] as? [String: Any], let ins = v["instructions"] as? String else { return nil }
            var line = "- \(k): \(ins)"
            if v["type"] as? String == "noul" { line += " (probability 0-1)" }
            if let c = v["criteria"] as? [String: String], v["type"] as? String == "choice" {
                line += " One of: " + c.keys.sorted().map { c[$0]!.isEmpty ? $0 : "\($0) (\(c[$0]!))" }.joined(separator: "; ")
            }
            return line
        }.joined(separator: "\n")
    }

    public static func system(isFile: Bool) -> String {
        let q = isFile ? Prompts.fileQuestions : Prompts.decisionQuestions
        let what = isFile ? "files (documents, spreadsheets, presentations, text)" : "photos and video frames"
        return """
        You help a family sort their \(what) into keep, review and junk. Nothing is ever deleted: your answer only \
        decides which pile a file goes to, and the family reviews it. Judge from the \(isFile ? "file's text, preview and details" : "image and its details"). \
        Probabilities are your honest confidence from 0 to 1; use values near 0.5 when unsure rather than guessing.

        Decision fields:
        \(instructions(q))
        \(isFile ? "" : "- quality: one of \(qualityLevels.joined(separator: ", ")).\n- category_confidence: your confidence 0-1 in the category.")
        \(isFile ? "- category_confidence: your confidence 0-1 in the category." : "")

        Description (when asked): factual and specific, in English. Title at most 8 words. 2-4 sentences: who or what, where, \
        doing what. Tags: 6-12 lowercase search words. Use names only if the details give them and you are confident who is who. \
        why_keep_or_not: one sentence for the family. Mask account, card and ID numbers as XXXX1234.
        """
    }

    static func obj(_ props: [String: Any]) -> [String: Any] {
        ["type": "object", "properties": props, "required": props.keys.sorted(), "additionalProperties": false]
    }
    static let num: [String: Any] = ["type": "number"]
    static let str: [String: Any] = ["type": "string"]
    static let strs: [String: Any] = ["type": "array", "items": ["type": "string"]]
    static func oneOf(_ v: [String]) -> [String: Any] { ["type": "string", "enum": v] }

    /// With `describe`, the description is required: a nullable one let Haiku skip it on about 4% of files.
    public static func schema(isFile: Bool, describe: Bool = false) -> [String: Any] {
        let decision: [String: Any]
        let description: [String: Any]
        if isFile {
            decision = obj(["keep": num, "category": oneOf(Prompts.fileCategories.keys.sorted()), "category_confidence": num,
                            "important_document": num, "forwarded": num, "personal": num, "outdated": num])
            description = obj(["title": str, "description": str, "scene": str, "people": strs, "visible_text": str,
                               "event": str, "tags": strs, "why_keep_or_not": str])
        } else {
            decision = obj(["keep": num, "category": oneOf(Prompts.categories.keys.sorted()), "category_confidence": num,
                            "forwarded": num, "screenshot": num, "important_document": num, "accidental": num,
                            "people_present": num, "quality": oneOf(qualityLevels), "event": oneOf(events),
                            "setting": oneOf(settings)])
            description = obj(["title": str, "description": str, "scene": str, "setting": str, "event": str,
                               "people_count": ["type": "integer"], "people": strs, "objects": strs, "visible_text": str,
                               "location_guess": str, "time_of_day": str, "mood": str, "tags": strs, "why_keep_or_not": str])
        }
        let nullable: [String: Any] = ["anyOf": [description, ["type": "null"]]]
        return obj(["decision": decision, "description": describe ? description : nullable])
    }
}

/// Today's Claude spend for one run: starts from what every Keepwise process already spent today (the `spend`
/// table), reserves an estimated per-request slice before sending so parallel requests cannot overshoot the cap,
/// and settles to the actual billed cost when each request finishes.
public actor ClaudeBudget {
    let limit: Double
    public private(set) var spent: Double
    private var reserved: Double = 0
    public init(limit: Double, spentToday: Double) { self.limit = limit; self.spent = spentToday }
    public func allows() -> Bool {
        if limit < 0 { return false }
        return limit == 0 || (spent + reserved) < limit
    }
    public func reserve(_ estimated: Double) -> Bool {
        guard allows() else { return false }
        if limit > 0 { reserved += max(0, estimated) }
        return true
    }
    public func settle(reserved est: Double, actual: Double) {
        if limit > 0 { reserved = max(0, reserved - max(0, est)) }
        spent += max(0, actual)
    }
    public func add(_ usd: Double) { spent += max(0, usd) }
}
