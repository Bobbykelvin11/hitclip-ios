import Foundation

/// The text side of a clip: what goes on screen and in the post.
public struct ClipWriting: Codable, Equatable, Sendable {
    public var hook: String
    public var reason: String
    public var writeUp: String
    public var cta: String
    public var hashtags: [String]
    public init(hook: String, reason: String, writeUp: String, cta: String, hashtags: [String]) {
        self.hook = hook; self.reason = reason; self.writeUp = writeUp; self.cta = cta; self.hashtags = hashtags
    }
}

public enum Hashtags {
    public static let general = ["#fyp", "#foryou", "#viral", "#clips", "#trending", "#foryoupage", "#explore", "#reels",
                                 "#shorts", "#mustwatch", "#viralvideo", "#contentcreator"]

    /// "#Big Win!!" -> "#BigWin"; empty or all-number tags are dropped.
    public static func clean(_ raw: String) -> String? {
        let body = raw.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        if body.isEmpty || body.allSatisfy({ $0.isNumber || $0 == "_" }) { return nil }
        return "#" + String(body.prefix(30))
    }

    /// Clean, unique (case-insensitive), between min and max tags; tops up from keywords then general tags.
    public static func normalize(_ tags: [String], keywords: [String] = [], min: Int = 8, max: Int = 15) -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        func add(_ t: String) {
            guard out.count < max, let c = clean(t) else { return }
            let k = c.lowercased()
            if seen.contains(k) { return }
            seen.insert(k)
            out.append(c)
        }
        for t in tags { add(t) }
        if out.count < min { for k in keywords { add(k) } }
        if out.count < min { for g in general where out.count < min { add(g) } }
        return out
    }
}

public enum PostText {
    /// Write-up, a blank line, then the hashtags on one line.
    public static func compose(writeUp: String, hashtags: [String]) -> String {
        let body = writeUp.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = hashtags.joined(separator: " ")
        if tags.isEmpty { return body }
        if body.isEmpty { return tags }
        return body + "\n\n" + tags
    }

    /// Keeps the post under a platform's limit by dropping hashtags from the end first, then trimming the text.
    public static func fitted(writeUp: String, hashtags: [String], limit: Int) -> String {
        var tags = hashtags
        var text = compose(writeUp: writeUp, hashtags: tags)
        while text.count > limit && !tags.isEmpty {
            tags.removeLast()
            text = compose(writeUp: writeUp, hashtags: tags)
        }
        if text.count > limit { text = String(text.prefix(max(0, limit - 1))) + "…" }
        return text
    }

    /// Tags typed by the user as one line: "#a #b, c" -> ["#a", "#b", "#c"].
    public static func parseTags(_ line: String) -> [String] {
        line.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" }).compactMap { Hashtags.clean(String($0)) }
    }
}

/// Keywords that represent a piece of transcript.
public enum Keywords {
    static let stop: Set<String> = [
        "this", "that", "with", "have", "from", "they", "them", "then", "than", "there", "their", "what", "when", "where",
        "which", "while", "would", "could", "should", "about", "just", "like", "really", "very", "into", "your", "yours",
        "were", "been", "being", "will", "some", "more", "much", "also", "only", "because", "know", "going", "gonna",
        "want", "right", "okay", "yeah", "here", "these", "those", "said", "make", "made", "does", "doing", "done",
        "come", "came", "back", "over", "even", "still", "thing", "things", "something", "actually", "literally", "maybe",
        "think", "thought", "every", "after", "before", "again", "other", "people", "guys", "today", "look", "lets",
        "it's", "that's", "don't", "i'm", "you're", "they're", "we're", "there's", "what's", "didn't", "can't", "won't",
        "kind", "sort", "mean", "said", "tell", "told", "need", "take", "give", "talk", "talking", "always", "never",
        "everything", "anything", "nothing", "someone", "everyone", "good", "great", "well", "time", "year", "years",
    ]

    public static func top(_ text: String, max: Int = 3) -> [String] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for raw in text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }) {
            let w = String(raw)
            if w.count < 4 || stop.contains(w) { continue }
            if counts[w] == nil { order.append(w) }
            counts[w, default: 0] += 1
        }
        let ranked = order.enumerated().sorted { a, b in
            let ca = counts[a.element] ?? 0, cb = counts[b.element] ?? 0
            return ca != cb ? ca > cb : a.offset < b.offset
        }
        return ranked.prefix(max).map(\.element)
    }
}

public enum TextTools {
    /// Trims quotes, stray hashtags and extra spaces; keeps the line within maxChars on a word boundary.
    public static func cleanLine(_ s: String, maxChars: Int = 70) -> String {
        let quotes = CharacterSet(charactersIn: "\"'“”‘’` *")
        let parts = s.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.hasPrefix("#") }
        var t = parts.joined(separator: " ").trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count > maxChars {
            var cut = ""
            for w in t.split(separator: " ").map(String.init) {
                let next = cut.isEmpty ? w : cut + " " + w
                if next.count > maxChars { break }
                cut = next
            }
            t = cut.isEmpty ? String(t.prefix(maxChars)) : cut
        }
        return t
    }

    public static func firstSentence(_ text: String, maxWords: Int = 14) -> String {
        let s = text.split(whereSeparator: { ".!?".contains($0) }).first.map(String.init) ?? text
        let words = s.split(whereSeparator: { $0.isWhitespace })
        return words.prefix(maxWords).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    public static func capitalized(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.uppercased() + s.dropFirst()
    }
}

/// Offline write-ups: always works, no network, no model.
public enum OfflineWriter {
    public static func writing(for c: MomentCandidate) -> ClipWriting {
        let keys = Keywords.top(c.text, max: 4)
        let first = TextTools.firstSentence(c.text, maxWords: 9)
        let hook: String
        if let k = keys.first {
            let options = [
                "Wait till you hear about the \(k)",
                "Nobody talks about the \(k) like this",
                "This \(k) moment hits different",
                "The truth about the \(k)",
            ]
            hook = options[c.id % options.count]
        } else if !first.isEmpty {
            hook = TextTools.cleanLine(TextTools.capitalized(first), maxChars: 48)
        } else {
            hook = ["Wait for it…", "Watch till the end", "This part hits hard", "You need to see this"][c.id % 4]
        }
        var reasons: [String] = []
        if c.hookStrength >= 0.4 { reasons.append("strong opening line") }
        if c.excitement >= 0.15 { reasons.append("high-energy delivery") }
        if c.emotion >= 0.3 { reasons.append("emotional moment") }
        if c.pace >= 0.8 { reasons.append("fast, lively pace") }
        if c.complete { reasons.append("ends on a complete thought") }
        if reasons.isEmpty { reasons.append("clear, self-contained moment") }
        let reason = TextTools.capitalized(reasons.prefix(3).joined(separator: ", ")) + "."
        let topic = keys.first ?? "this"
        let cta = keys.first != nil ? "Do you agree about the \(topic)? Tell me in the comments." : "What do you think? Comment below."
        let body: String
        if !first.isEmpty {
            body = "\(hook) 👀\n\n\"\(TextTools.cleanLine(TextTools.capitalized(first), maxChars: 90))…\"\n\nWatch till the end. \(cta)"
        } else {
            body = "\(hook) 👀\n\nWatch till the end. \(cta)"
        }
        let tags = Hashtags.normalize(keys.map { "#" + $0 }, keywords: [], min: 8, max: 12)
        return ClipWriting(hook: hook, reason: reason, writeUp: body, cta: cta, hashtags: tags)
    }
}
