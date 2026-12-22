import Foundation

public enum GeminiError: Error, CustomStringConvertible {
    case rateLimited(retryAfter: TimeInterval?, perDay: Bool, message: String)
    case overloaded(String)
    case badRequest(String)
    case blocked(String)
    case auth(String)
    case transport(String)
    case http(Int, String)
    case parse(String)

    public var description: String {
        switch self {
        case .rateLimited(let r, let d, let m): "rate limited\(d ? " (daily)" : "")\(r.map { " retry in \(Int($0))s" } ?? ""): \(m)"
        case .overloaded(let m): "overloaded: \(m)"
        case .badRequest(let m): "bad request: \(m)"
        case .blocked(let m): "blocked by safety filter: \(m)"
        case .auth(let m): "auth: \(m)"
        case .transport(let m): "network: \(m)"
        case .http(let c, let m): "HTTP \(c): \(m)"
        case .parse(let m): "parse: \(m)"
        }
    }
}

/// Minimal REST client for the Gemini Developer API (v1beta).
public struct GeminiClient: Sendable {
    public static let base = URL(string: "https://generativelanguage.googleapis.com/v1beta/")!
    let session: URLSession

    public init() {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 180
        c.timeoutIntervalForResource = 300
        c.httpMaximumConnectionsPerHost = 16
        session = URLSession(configuration: c)
    }

    func post(_ path: String, key: String, body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: GeminiClient.base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, resp: URLResponse
        try AppConfig.requireNetwork()
        do { (data, resp) = try await session.data(for: req) } catch { throw GeminiError.transport(error.localizedDescription) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if code == 200 { return json }
        throw Self.classify(code: code, json: json, raw: data)
    }

    /// Asks Google whether this key works. Free: it only lists the models.
    public func verify(key: String) async throws {
        var req = URLRequest(url: GeminiClient.base.appendingPathComponent("models"))
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.timeoutInterval = 20
        try AppConfig.requireNetwork()
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { throw GeminiError.transport(error.localizedDescription) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200 { return }
        throw Self.classify(code: code, json: (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:], raw: data)
    }

    /// Finish / block reasons that mean Google refused the content (not worth retrying on another model).
    static let blockReasons: Set<String> = ["SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII",
                                            "IMAGE_SAFETY", "IMAGE_PROHIBITED_CONTENT", "IMAGE_RECITATION"]

    static func classify(code: Int, json: [String: Any], raw: Data) -> GeminiError {
        let err = json["error"] as? [String: Any] ?? [:]
        let msg = (err["message"] as? String) ?? String(data: raw.prefix(300), encoding: .utf8) ?? ""
        let details = err["details"] as? [[String: Any]] ?? []
        // error.code is the HTTP status as a JSON number; error.status the gRPC name ("INVALID_ARGUMENT").
        let jsonCode = (err["code"] as? NSNumber)?.intValue ?? (err["code"] as? String).flatMap { Int($0) }
        let code = code == 0 ? (jsonCode ?? 0) : code
        let status = (err["status"] as? String ?? "").uppercased()
        let reasons = Set(details.compactMap { ($0["reason"] as? String)?.uppercased() })
        let lower = msg.lowercased()
        if reasons.contains("API_KEY_INVALID") || reasons.contains("API_KEY_EXPIRED") || lower.contains("api key not valid")
            || lower.contains("api key expired") || (status == "INVALID_ARGUMENT" && lower.contains("api key")) {
            return .auth(msg)
        }
        switch code {
        case 429:
            var retry: TimeInterval?, perDay = false
            for d in details {
                if let r = d["retryDelay"] as? String { retry = TimeInterval(r.trimmingCharacters(in: CharacterSet(charactersIn: "s"))) }
                for v in d["violations"] as? [[String: Any]] ?? [] {
                    let id = ((v["quotaId"] as? String) ?? "") + ((v["quotaMetric"] as? String) ?? "")
                    if id.contains("PerDay") { perDay = true }
                }
            }
            if msg.lowercased().contains("per day") { perDay = true }
            return .rateLimited(retryAfter: retry, perDay: perDay, message: msg)
        case 500, 502, 503, 504: return .overloaded(msg)
        case 401, 403: return .auth(msg)
        case 400:
            let blocked = ["SAFETY", "PROHIBITED_CONTENT", "BLOCKLIST", "IMAGE_SAFETY", "CONTENT_BLOCKED"]
            if blocked.contains(where: { reasons.contains($0) || status == $0 }) || lower.contains("safety") && lower.contains("block") {
                return .blocked(msg)
            }
            return .badRequest(msg)
        default: return .http(code, msg)
        }
    }

    // MARK: Decisions API

    public struct DecisionResponse {
        public var answers: [String: [String: Any]]
        public var tokens: Int
        public init(_ j: [String: Any]) {
            answers = j["answers"] as? [String: [String: Any]] ?? [:]
            tokens = ((j["usage"] as? [String: Any])?["total_tokens"] as? Int) ?? 0
        }
    }

    public func decide(model: String, key: String, jpeg: Data?, context: String?, questions: [String: Any]) async throws -> DecisionResponse {
        var input: [[String: Any]] = []
        if let context { input.append(["type": "text", "text": context + "\n"]) }
        if let jpeg { input.append(["type": "image", "data": jpeg.base64EncodedString(), "mime_type": "image/jpeg", "resolution": "low"]) }
        let j = try await post("decisions", key: key, body: ["model": model, "input": input, "questions": questions])
        return DecisionResponse(j)
    }

    // MARK: generateContent

    public struct GenerateResponse: Sendable {
        public var text: String
        public var tokens: Int
        public var inputTokens: Int
    }

    public func generate(model: String, key: String, jpeg: Data?, prompt: String,
                         generationConfig: [String: Any]) async throws -> GenerateResponse {
        var input: [[String: Any]] = []
        if let jpeg { input.append(["inline_data": ["mime_type": "image/jpeg", "data": jpeg.base64EncodedString()]]) }
        input.append(["text": prompt])
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": input]],
            "generationConfig": generationConfig,
        ]
        let j = try await post("models/\(model):generateContent", key: key, body: body)
        try Self.checkBlocked(j)
        let cand = (j["candidates"] as! [[String: Any]])[0]
        let parts = (cand["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
        let usage = j["usageMetadata"] as? [String: Any] ?? [:]
        return GenerateResponse(text: text, tokens: usage["totalTokenCount"] as? Int ?? 0,
                                inputTokens: usage["promptTokenCount"] as? Int ?? 0)
    }

    /// HTTP 200 can still be a refusal: no candidates (promptFeedback.blockReason) or a candidate that stopped for
    /// SAFETY / RECITATION / BLOCKLIST / PROHIBITED_CONTENT with no text. Those become `.blocked`.
    static func checkBlocked(_ j: [String: Any]) throws {
        guard let cand = (j["candidates"] as? [[String: Any]])?.first else {
            let reason = ((j["promptFeedback"] as? [String: Any])?["blockReason"] as? String) ?? "no candidates"
            throw GeminiError.blocked(reason)
        }
        let parts = (cand["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let hasText = parts.contains { ($0["thought"] as? Bool) != true && !(($0["text"] as? String) ?? "").isEmpty }
        let finish = ((cand["finishReason"] as? String) ?? "").uppercased()
        if !hasText, blockReasons.contains(finish) { throw GeminiError.blocked("finishReason \(finish)") }
    }

    // MARK: embeddings

    public func embed(model: String, key: String, jpeg: Data?, text: String?) async throws -> [Float] {
        var parts: [[String: Any]] = []
        if let jpeg { parts.append(["inline_data": ["mime_type": "image/jpeg", "data": jpeg.base64EncodedString()]]) }
        if let text { parts.append(["text": text]) }
        let j = try await post("models/\(model):embedContent", key: key,
                               body: ["content": ["parts": parts], "output_dimensionality": 768])
        guard let v = (j["embedding"] as? [String: Any])?["values"] as? [Double] else { throw GeminiError.parse("no embedding") }
        return v.map(Float.init)
    }
}

/// Pull the first JSON object out of model text (handles ```json fences and chatter around it).
public func extractJSONObject(_ text: String) -> Data? {
    guard let start = text.firstIndex(of: "{") else { return nil }
    var depth = 0, inString = false, escaped = false
    for i in text[start...].indices {
        let c = text[i]
        if inString {
            if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
            continue
        }
        if c == "\"" { inString = true }
        else if c == "{" { depth += 1 }
        else if c == "}" { depth -= 1; if depth == 0 { return Data(text[start...i].utf8) } }
    }
    return nil
}
