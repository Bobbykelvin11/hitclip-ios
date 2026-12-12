import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum SocialPlatform: String, CaseIterable, Codable, Sendable {
    case tiktok, instagram, youtube, facebook

    public var label: String {
        switch self {
        case .tiktok: return "TikTok"
        case .instagram: return "Instagram"
        case .youtube: return "YouTube"
        case .facebook: return "Facebook"
        }
    }

    /// App URL that opens the app (used after the caption is copied and the video saved).
    public var appURL: URL {
        switch self {
        case .tiktok: return URL(string: "snssdk1233://")!
        case .instagram: return URL(string: "instagram://app")!
        case .youtube: return URL(string: "youtube://")!
        case .facebook: return URL(string: "fb://")!
        }
    }

    public var webURL: URL {
        switch self {
        case .tiktok: return URL(string: "https://www.tiktok.com/upload")!
        case .instagram: return URL(string: "https://www.instagram.com/")!
        case .youtube: return URL(string: "https://www.youtube.com/upload")!
        case .facebook: return URL(string: "https://www.facebook.com/")!
        }
    }

    /// Caption length limit used when copying (YouTube: description).
    public var captionLimit: Int {
        switch self {
        case .tiktok: return 2200
        case .instagram: return 2200
        case .youtube: return 5000
        case .facebook: return 5000
        }
    }

    /// Postiz provider identifiers that count as this platform.
    public var postizIdentifiers: [String] {
        switch self {
        case .tiktok: return ["tiktok"]
        case .instagram: return ["instagram", "instagram-standalone"]
        case .youtube: return ["youtube"]
        case .facebook: return ["facebook"]
        }
    }

    public static func from(postizIdentifier id: String) -> SocialPlatform? {
        allCases.first { $0.postizIdentifiers.contains(id.lowercased()) }
    }
}

/// Builds multipart/form-data bodies.
public struct Multipart {
    public let boundary: String
    public private(set) var body = Data()

    public init(boundary: String = "HitClip-\(UUID().uuidString)") { self.boundary = boundary }

    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    public mutating func field(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    public mutating func file(_ name: String, filename: String, mime: String, data: Data) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    public func finished() -> Data {
        var d = body
        d.append(Data("--\(boundary)--\r\n".utf8))
        return d
    }
}

/// Postiz public API (https://docs.postiz.com/public-api): free and open source, self-hostable.
public enum PostizAPI {
    public struct Channel: Equatable, Sendable, Identifiable, Codable {
        public var id: String
        public var name: String
        public var identifier: String
        public var disabled: Bool
        public var platform: SocialPlatform? { SocialPlatform.from(postizIdentifier: identifier) }
    }

    public struct Media: Equatable, Sendable {
        public var id: String
        public var path: String
    }

    public enum When: Equatable, Sendable {
        case now
        case schedule(Date)
        case draft
    }

    /// "https://api.postiz.com" -> ".../public/v1"; a self-hosted backend URL works the same.
    public static func apiBase(_ s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { t = "https://api.postiz.com" }
        if !t.lowercased().hasPrefix("http") { t = "https://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        if !t.hasSuffix("/public/v1") { t += "/public/v1" }
        guard let u = URL(string: t), u.host != nil else { return nil }
        return u
    }

    static func base(_ url: URL, _ path: String, key: String) -> URLRequest {
        var r = URLRequest(url: url.appendingPathComponent(path))
        r.setValue(key.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 60
        return r
    }

    public static func channelsRequest(base url: URL, key: String) -> URLRequest {
        var r = base(url, "integrations", key: key)
        r.httpMethod = "GET"
        return r
    }

    public static func parseChannels(_ data: Data) -> [Channel]? {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return arr.compactMap { o in
            guard let id = o["id"] as? String else { return nil }
            let ident = (o["identifier"] as? String) ?? (o["providerIdentifier"] as? String) ?? ""
            return Channel(id: id, name: (o["name"] as? String) ?? ident, identifier: ident, disabled: (o["disabled"] as? Bool) ?? false)
        }
    }

    public static func uploadRequest(base url: URL, key: String, video: Data, filename: String) -> URLRequest {
        var r = base(url, "upload", key: key)
        r.httpMethod = "POST"
        r.timeoutInterval = 300
        var m = Multipart()
        m.file("file", filename: filename, mime: "video/mp4", data: video)
        r.setValue(m.contentType, forHTTPHeaderField: "Content-Type")
        r.httpBody = m.finished()
        return r
    }

    public static func parseUpload(_ data: Data) -> Media? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = o["id"] as? String, let path = o["path"] as? String else { return nil }
        return Media(id: id, path: path)
    }

    /// Per-provider settings Postiz requires.
    public static func settings(for identifier: String, title: String, tags: [String]) -> [String: Any] {
        let id = identifier.lowercased()
        switch id {
        case "tiktok":
            return ["__type": "tiktok", "title": String(title.prefix(90)), "privacy_level": "PUBLIC_TO_EVERYONE", "duet": false,
                    "stitch": false, "comment": true, "autoAddMusic": "no", "brand_content_toggle": false,
                    "brand_organic_toggle": false, "video_made_with_ai": false, "content_posting_method": "DIRECT_POST"]
        case "youtube":
            var t = String(title.prefix(100))
            if t.count < 2 { t = "New clip" }
            let tagObjs = tags.prefix(15).map { tag -> [String: String] in
                let v = String(tag.drop(while: { $0 == "#" }))
                return ["value": v, "label": v]
            }
            return ["__type": "youtube", "title": t, "type": "public", "selfDeclaredMadeForKids": "no", "tags": tagObjs]
        case "instagram", "instagram-standalone":
            return ["__type": id, "post_type": "post", "collaborators": [String]()]
        case "facebook":
            return ["__type": "facebook"]
        default:
            return ["__type": id]
        }
    }

    public static func createPostRequest(base url: URL, key: String, channels: [Channel], content: String, media: Media,
                                         title: String, tags: [String], when: When) throws -> URLRequest {
        var r = base(url, "posts", key: key)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var type = "now"
        var date = Date()
        switch when {
        case .now: break
        case .schedule(let d): type = "schedule"; date = d
        case .draft: type = "draft"
        }
        let posts: [[String: Any]] = channels.map { ch in
            [
                "integration": ["id": ch.id],
                "value": [["content": content, "image": [["id": media.id, "path": media.path]]]],
                "settings": settings(for: ch.identifier, title: title, tags: tags),
            ]
        }
        let body: [String: Any] = ["type": type, "date": iso.string(from: date), "shortLink": false, "tags": [String](), "posts": posts]
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    public static func friendly(status: Int) -> String {
        switch status {
        case 401: return "Postiz rejected the API key (401). Check it in Settings > Connected Accounts."
        case 403: return "This Postiz key can't post to that channel (403)."
        case 413: return "The video is too large for this Postiz server (413)."
        case 429: return "Postiz rate limit reached (429). Try again later."
        default: return "Postiz error (HTTP \(status))."
        }
    }
}

/// A custom webhook (n8n, Make, Zapier, your own server): HitClip sends the video and post text; your flow does the posting.
public enum WebhookAPI {
    public static func payload(platforms: [SocialPlatform], clip: ClipPlan, caption: String) -> [String: Any] {
        [
            "app": "HitClip",
            "platforms": platforms.map(\.rawValue),
            "title": clip.writing.hook,
            "caption": caption,
            "writeup": clip.writing.writeUp,
            "hashtags": clip.writing.hashtags,
            "viral_score": clip.viralScore,
            "duration": (clip.span.duration * 10).rounded() / 10,
        ]
    }

    public static func request(url: URL, secret: String?, payload: [String: Any], video: Data?, filename: String) throws -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.timeoutInterval = 300
        if let s = secret?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            r.setValue("Bearer \(s)", forHTTPHeaderField: "Authorization")
        }
        let json = String(data: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), encoding: .utf8) ?? "{}"
        if let video {
            var m = Multipart()
            m.field("payload", json)
            m.file("video", filename: filename, mime: "video/mp4", data: video)
            r.setValue(m.contentType, forHTTPHeaderField: "Content-Type")
            r.httpBody = m.finished()
        } else {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data(json.utf8)
        }
        return r
    }
}
