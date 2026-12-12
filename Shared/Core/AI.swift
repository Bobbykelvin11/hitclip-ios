import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Network seam: the app uses URLSession, tests use a mock (no live calls in tests).
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public enum EngineError: LocalizedError, Equatable {
    case unavailable(String)
    case http(Int)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .unavailable(let why): return why
        case .http(let code):
            if code == 401 || code == 403 { return "the key was rejected (HTTP \(code))" }
            if code == 429 { return "rate limited, try again in a minute (HTTP 429)" }
            return "server error (HTTP \(code))"
        case .badResponse: return "the reply could not be read"
        }
    }
}

/// One clip as described by an AI engine.
public struct AIClip: Codable, Equatable, Sendable {
    public var id: Int
    public var score: Int?
    public var hook: String?
    public var reason: String?
    public var writeup: String?
    public var cta: String?
    public var hashtags: [String]?
}

public struct MomentAIInput: Sendable {
    public var title: String
    public var candidates: [MomentCandidate]
    public var wanted: Int
    public init(title: String, candidates: [MomentCandidate], wanted: Int) {
        self.title = title; self.candidates = candidates; self.wanted = wanted
    }
}

public protocol MomentEngine: Sendable {
    var name: String { get }
    func describe(_ input: MomentAIInput) async throws -> (clips: [AIClip], engine: String)
}

public enum MomentPrompt {
    public static let system = """
    You are a top short-form video editor and social media strategist. You pick the moments from a long video that will \
    perform best as TikTok, Reels and Shorts clips, and you write their posts. Write in clean, standard English (fix slang \
    or Pidgin into clear English while keeping the meaning). Be specific to what is said; never invent facts. \
    Reply with JSON only.
    """

    public static func user(_ input: MomentAIInput, maxWordsPerClip: Int) -> String {
        var lines: [String] = []
        lines.append("Video title: \(input.title.isEmpty ? "(none)" : input.title)")
        lines.append("Candidate clips (id, time, transcript):")
        for c in input.candidates {
            let words = c.text.split(whereSeparator: { $0.isWhitespace })
            var t = words.prefix(maxWordsPerClip).joined(separator: " ")
            if words.count > maxWordsPerClip { t += " …" }
            if t.isEmpty { t = "(no speech: music or action, loudness \(Int(c.energy * 100))%)" }
            lines.append("[\(c.id)] \(TimeText.short(c.span.start))-\(TimeText.short(c.span.end)) (\(Int(c.span.duration.rounded())) s): \(t)")
        }
        lines.append("""

        Choose the best \(input.wanted) clips (fewer if the rest are weak) and rank them best first. For each, return:
        - id: the candidate id
        - score: viral potential 1-100
        - hook: a punchy on-screen headline, max 8 words, no hashtags, no emojis
        - reason: one short sentence on why it hits
        - writeup: a ready-to-post caption: a hook line, 1-2 engaging sentences about the moment, and a question that \
        sparks comments; max 300 characters; 1-2 emojis allowed
        - cta: a short end-screen question that invites comments, max 10 words
        - hashtags: 8-15 relevant hashtags (mix of topic and broad reach), each starting with #
        Return exactly: {"clips":[{"id":0,"score":87,"hook":"...","reason":"...","writeup":"...","cta":"...","hashtags":["#..."]}]}
        """)
        return lines.joined(separator: "\n")
    }
}

public enum MomentResponseParser {
    /// The first {...} object in the text (models sometimes wrap JSON in prose or code fences).
    public static func extractJSON(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 { return String(text[start...i]) }
                }
            }
            i = text.index(after: i)
        }
        return nil
    }

    struct Wrapper: Decodable { var clips: [Loose] }
    struct Loose: Decodable {
        var id: Int?
        var score: Double?
        var hook: String?
        var reason: String?
        var writeup: String?
        var cta: String?
        var hashtags: [String]?

        enum CodingKeys: String, CodingKey { case id, score, hook, reason, writeup, cta, hashtags }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            if let i = try? c.decode(Int.self, forKey: .id) { id = i }
            else if let s = try? c.decode(String.self, forKey: .id) { id = Int(s.filter(\.isNumber)) }
            if let v = try? c.decode(Double.self, forKey: .score) { score = v }
            else if let s = try? c.decode(String.self, forKey: .score) { score = Double(s.filter { $0.isNumber || $0 == "." }) }
            hook = try? c.decode(String.self, forKey: .hook)
            reason = try? c.decode(String.self, forKey: .reason)
            writeup = try? c.decode(String.self, forKey: .writeup)
            cta = try? c.decode(String.self, forKey: .cta)
            if let arr = try? c.decode([String].self, forKey: .hashtags) { hashtags = arr }
            else if let s = try? c.decode(String.self, forKey: .hashtags) { hashtags = PostText.parseTags(s) }
        }
    }

    /// Only known candidate ids are kept, each once, in the model's order.
    public static func parse(_ text: String, validIDs: Set<Int>) -> [AIClip]? {
        guard let json = extractJSON(text), let data = json.data(using: .utf8),
              let w = try? JSONDecoder().decode(Wrapper.self, from: data) else { return nil }
        var seen: Set<Int> = []
        var out: [AIClip] = []
        for l in w.clips {
            guard let id = l.id, validIDs.contains(id), !seen.contains(id) else { continue }
            seen.insert(id)
            let score = l.score.map { Int(min(100, max(1, $0 <= 1 ? $0 * 100 : $0)).rounded()) }
            out.append(AIClip(id: id, score: score, hook: l.hook, reason: l.reason, writeup: l.writeup, cta: l.cta, hashtags: l.hashtags))
        }
        return out.isEmpty ? nil : out
    }
}

// MARK: - Groq (the user's own free key)

public struct GroqMomentEngine: MomentEngine {
    public static let endpoint = URL(string: "https://api.groq.com/openai/v1/chat/completions")!
    public static let models = ["llama-3.3-70b-versatile", "llama-3.1-8b-instant"]

    public let name = "Groq"
    let apiKey: String
    let client: HTTPClient
    let models: [String]

    public init(apiKey: String, client: HTTPClient, models: [String] = GroqMomentEngine.models) {
        self.apiKey = apiKey
        self.client = client
        self.models = models
    }

    public static func isPlausibleKey(_ key: String?) -> Bool {
        guard let k = key?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return k.hasPrefix("gsk_") && k.count >= 20 && !k.contains(" ")
    }

    public static func makeRequest(model: String, system: String, user: String, apiKey: String) throws -> URLRequest {
        var r = URLRequest(url: endpoint)
        r.httpMethod = "POST"
        r.timeoutInterval = 45
        r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "temperature": 0.7,
            "max_tokens": 2500,
            "response_format": ["type": "json_object"],
        ]
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    public static func content(from data: Data) throws -> String {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else { throw EngineError.badResponse }
        return content
    }

    public func describe(_ input: MomentAIInput) async throws -> (clips: [AIClip], engine: String) {
        let user = MomentPrompt.user(input, maxWordsPerClip: 160)
        let ids = Set(input.candidates.map(\.id))
        var last: Error = EngineError.badResponse
        for model in models {
            do {
                let req = try Self.makeRequest(model: model, system: MomentPrompt.system, user: user, apiKey: apiKey)
                let (data, code) = try await client.send(req)
                guard code == 200 else { throw EngineError.http(code) }
                guard let clips = MomentResponseParser.parse(try Self.content(from: data), validIDs: ids) else {
                    throw EngineError.badResponse
                }
                return (clips, "Groq (\(model))")
            } catch EngineError.http(let code) where code == 401 || code == 403 {
                throw EngineError.http(code)   // a bad key fails the same on every model
            } catch {
                last = error
            }
        }
        throw last
    }
}

/// Engine order: Apple on-device -> Groq (user's key) -> offline heuristics (always works).
public enum MomentEngineChain {
    public struct Result: Sendable {
        public var clips: [AIClip]
        public var engine: String
        public var notes: [String]
    }

    public static func run(_ engines: [any MomentEngine], input: MomentAIInput) async -> Result {
        var notes: [String] = []
        for e in engines {
            do {
                let out = try await e.describe(input)
                return Result(clips: out.clips, engine: out.engine, notes: notes)
            } catch {
                notes.append("\(e.name) skipped: \(error.localizedDescription)")
            }
        }
        return Result(clips: [], engine: "Offline smart scoring", notes: notes)
    }
}
