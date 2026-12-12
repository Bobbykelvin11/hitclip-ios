import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum LinkKind: Equatable, Sendable {
    case directVideo
    case hls
    case platform(String)
    case unknown
}

public enum LinkClassifier {
    public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp", "webm", "mkv"]
    static let platforms: [(String, [String])] = [
        ("YouTube", ["youtube.com", "youtu.be", "youtube-nocookie.com"]),
        ("TikTok", ["tiktok.com"]),
        ("Instagram", ["instagram.com"]),
        ("X", ["x.com", "twitter.com"]),
        ("Facebook", ["facebook.com", "fb.watch", "fb.com"]),
        ("Snapchat", ["snapchat.com"]),
        ("Reddit", ["reddit.com", "redd.it"]),
        ("Vimeo", ["vimeo.com"]),
        ("Twitch", ["twitch.tv"]),
        ("Pinterest", ["pinterest.com", "pin.it"]),
    ]

    /// Finds the first http(s) link in pasted text ("Check this out https://... #fyp").
    public static func extractURL(from text: String) -> URL? {
        for token in text.split(whereSeparator: { $0.isWhitespace || $0 == "\"" || $0 == "<" || $0 == ">" }) {
            var t = String(token)
            while let first = t.first, "([{'".contains(first) { t.removeFirst() }
            while let last = t.last, ")]},.!'".contains(last) { t.removeLast() }
            let lower = t.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://"), let u = URL(string: t), u.host != nil { return u }
        }
        return nil
    }

    public static func classify(_ url: URL) -> LinkKind {
        let host = (url.host ?? "").lowercased()
        for (name, domains) in platforms where domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return .platform(name)
        }
        let ext = url.pathExtension.lowercased()
        if ext == "m3u8" { return .hls }
        if videoExtensions.contains(ext) { return .directVideo }
        return .unknown
    }

    public static func needsHelpMessage(_ platform: String) -> String {
        "\(platform) links can't be downloaded directly on the iPhone. Either add a Cobalt instance in Settings > Link Downloads, " +
        "or save the video to Photos or Files first (only videos you own or have permission to use), then import it."
    }
}

/// A Cobalt-compatible API (https://github.com/imputnet/cobalt) that the user runs or has permission to use.
public enum CobaltAPI {
    public enum Result: Equatable, Sendable {
        case file(URL, String?)
        case picker([URL])
        case failed(String)
    }

    public static func normalizedBase(_ s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if !t.lowercased().hasPrefix("http") { t = "https://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        guard let u = URL(string: t), u.host != nil else { return nil }
        return u
    }

    public static func makeRequest(base: URL, link: URL, apiKey: String?) throws -> URLRequest {
        var r = URLRequest(url: base.appendingPathComponent(""))
        r.httpMethod = "POST"
        r.timeoutInterval = 60
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty {
            r.setValue(k.contains(" ") ? k : "Api-Key \(k)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = [
            "url": link.absoluteString,
            "videoQuality": "1080",
            "youtubeVideoCodec": "h264",
            "downloadMode": "auto",
            "filenameStyle": "basic",
            "disableMetadata": true,
        ]
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    public static func parse(_ data: Data) -> Result {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = obj["status"] as? String else { return .failed("The Cobalt server sent a reply HitClip can't read.") }
        switch status {
        case "tunnel", "redirect", "stream":
            if let s = obj["url"] as? String, let u = URL(string: s) { return .file(u, obj["filename"] as? String) }
            return .failed("The Cobalt server did not return a file.")
        case "picker":
            let items = (obj["picker"] as? [[String: Any]]) ?? []
            let urls = items.filter { ($0["type"] as? String ?? "video") == "video" }.compactMap { ($0["url"] as? String).flatMap(URL.init(string:)) }
            return urls.isEmpty ? .failed("That post has no video to download.") : .picker(urls)
        case "local-processing":
            return .failed("This Cobalt server needs local processing, which HitClip doesn't support. Try another instance or save the video first.")
        case "error":
            let code = ((obj["error"] as? [String: Any])?["code"] as? String) ?? "unknown"
            return .failed(friendly(code))
        default:
            return .failed("The Cobalt server answered \"\(status)\".")
        }
    }

    public static func friendly(_ code: String) -> String {
        if code.contains("auth") { return "The Cobalt server needs an API key (error: \(code)). Add it in Settings > Link Downloads." }
        if code.contains("rate") { return "The Cobalt server is busy (rate limited). Try again in a minute." }
        if code.contains("unsupported") || code.contains("invalid") { return "That link isn't supported by this Cobalt server (\(code))." }
        if code.contains("private") || code.contains("unavailable") || code.contains("age") {
            return "That video is private, removed or restricted (\(code)). Save it to Photos first if it's yours."
        }
        return "The Cobalt server couldn't get that video (\(code))."
    }
}
