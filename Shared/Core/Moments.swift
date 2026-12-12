import Foundation

/// A possible clip found by the offline analyzer, with the signals behind its score.
public struct MomentCandidate: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var span: TimeSpan
    public var text: String
    public var score: Double          // 0...1
    public var energy: Double         // 0...1
    public var excitement: Double     // 0...1
    public var pace: Double           // 0...1
    public var hookStrength: Double   // 0...1
    public var emotion: Double        // 0...1
    public var complete: Bool

    public var viralScore: Int { ViralScore.from(score) }
}

public enum ViralScore {
    /// 0...1 -> 1...100 (a middling clip lands around 50-60).
    public static func from(_ s: Double) -> Int {
        let v = Int((1 + 99 * min(1, max(0, s))).rounded())
        return min(100, max(1, v))
    }
}

public struct MomentSettings: Codable, Equatable, Sendable {
    public var minLength: Double = 15
    public var maxLength: Double = 60
    public var targetLength: Double = 32
    public var maxClips: Int = 8
    public var minClips: Int = 3
    public init() {}
}

public enum MomentFinder {
    static let hookWords: Set<String> = [
        "why", "how", "what", "secret", "never", "nobody", "everyone", "truth", "mistake", "wrong", "stop", "wait",
        "listen", "imagine", "crazy", "insane", "best", "worst", "first", "only", "real", "honestly", "seriously",
        "shocking", "biggest", "money", "million", "thousand", "free", "learn", "tip", "trick", "hack", "rule",
        "you", "your", "must", "need", "problem", "reason", "nobody's", "don't", "can't", "won't",
    ]
    static let emotionWords: Set<String> = [
        "love", "hate", "amazing", "crazy", "insane", "wow", "omg", "unbelievable", "incredible", "scared", "afraid",
        "angry", "happy", "sad", "cry", "cried", "laugh", "funny", "hilarious", "shocked", "beautiful", "terrible",
        "awesome", "perfect", "disaster", "dream", "fight", "win", "won", "lost", "lose", "died", "dead", "broke",
        "rich", "blessed", "pain", "proud", "fear", "heart", "God", "god", "wahala", "omo", "chai",
    ]

    static func tokens(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" && !$0.isNumber }).map(String.init)
    }

    public static func hookStrength(_ firstSentence: String) -> Double {
        let toks = tokens(firstSentence)
        if toks.isEmpty { return 0 }
        var s = 0.0
        let hits = toks.prefix(14).filter { hookWords.contains($0) }.count
        s += min(0.6, Double(hits) * 0.15)
        if firstSentence.contains("?") { s += 0.25 }
        if firstSentence.contains("!") { s += 0.15 }
        if toks.prefix(14).contains(where: { $0.first?.isNumber ?? false }) { s += 0.15 }
        if toks.count <= 14 { s += 0.1 }   // short, punchy opener
        return min(1, s)
    }

    public static func emotion(_ text: String) -> Double {
        let toks = tokens(text)
        if toks.isEmpty { return 0 }
        let hits = toks.filter { emotionWords.contains($0) }.count
        let marks = text.filter { $0 == "!" }.count
        return min(1, Double(hits) / Double(toks.count) * 12 + Double(marks) * 0.1)
    }

    /// Words per second: about 2.2-3.6 feels lively; very slow or very sparse scores low.
    public static func pace(words: Int, duration: Double) -> Double {
        guard duration > 0 else { return 0 }
        let wps = Double(words) / duration
        if wps <= 0.3 { return 0 }
        if wps < 2.2 { return min(1, (wps - 0.3) / 1.9) }
        if wps <= 3.6 { return 1 }
        return max(0.4, 1 - (wps - 3.6) * 0.3)
    }

    /// Mean loudness against the video's own speaking level, 0...1.
    public static func energy(_ span: TimeSpan, track: LoudnessTrack?) -> Double {
        guard let track, !track.db.isEmpty else { return 0.5 }
        let rel = track.mean(in: span) - track.speechLevel
        return min(1, max(0, (rel + 12) / 18))
    }

    public static func combine(energy: Double, excitement: Double, pace: Double, hook: Double, emotion: Double,
                               complete: Bool, length: Double, settings: MomentSettings, hasSpeech: Bool) -> Double {
        let lengthFit = max(0, 1 - abs(length - settings.targetLength) / max(1, settings.maxLength))
        var s: Double
        if hasSpeech {
            s = 0.22 * hook + 0.18 * energy + 0.16 * min(1, excitement * 3) + 0.16 * pace + 0.14 * emotion + 0.08 * lengthFit
            s += complete ? 0.06 : 0
        } else {
            s = 0.45 * energy + 0.45 * min(1, excitement * 3) + 0.10 * lengthFit
        }
        return min(1, max(0, s))
    }

    /// Finds and ranks clips. With speech, clips start and end on sentence edges; without, on quiet points.
    public static func find(words: [Word], track: LoudnessTrack?, duration: Double,
                            settings: MomentSettings = MomentSettings()) -> [MomentCandidate] {
        let sentences = SentenceSplitter.split(words)
        let all = sentences.count >= 2 ? fromSentences(sentences, words: words, track: track, duration: duration, settings: settings)
                                       : fromAudio(track: track, duration: duration, settings: settings)
        return select(all, settings: settings, duration: duration)
    }

    static func fromSentences(_ sentences: [Sentence], words: [Word], track: LoudnessTrack?, duration: Double,
                              settings: MomentSettings) -> [MomentCandidate] {
        var out: [MomentCandidate] = []
        var id = 0
        for i in sentences.indices {
            var j = i
            while j < sentences.count {
                let rawStart = sentences[i].start
                let rawEnd = sentences[j].end
                let len = rawEnd - rawStart
                if len > settings.maxLength { break }
                if len >= settings.minLength {
                    let prevEnd = i > 0 ? sentences[i - 1].end : 0
                    let nextStart = j + 1 < sentences.count ? sentences[j + 1].start : duration
                    let span = cleanEdges(TimeSpan(rawStart, rawEnd), prevEnd: prevEnd, nextStart: nextStart, duration: duration)
                    let slice = Array(sentences[i...j])
                    let text = slice.map(\.text).joined(separator: " ")
                    let wordCount = slice.reduce(0) { $0 + $1.words.count }
                    let e = energy(span, track: track)
                    let x = track?.excitement(in: span) ?? 0
                    let p = pace(words: wordCount, duration: span.duration)
                    let h = hookStrength(sentences[i].text)
                    let em = emotion(text)
                    let complete = sentences[j].endsCleanly
                    let score = combine(energy: e, excitement: x, pace: p, hook: h, emotion: em, complete: complete,
                                        length: span.duration, settings: settings, hasSpeech: true)
                    out.append(MomentCandidate(id: id, span: span, text: text, score: score, energy: e, excitement: x,
                                               pace: p, hookStrength: h, emotion: em, complete: complete))
                    id += 1
                }
                j += 1
            }
        }
        return out
    }

    /// A little lead-in and tail so words are never clipped, without bleeding into the neighbour sentences.
    public static func cleanEdges(_ span: TimeSpan, prevEnd: Double, nextStart: Double, duration: Double) -> TimeSpan {
        let start = max(0, max(span.start - 0.2, min(span.start, prevEnd + 0.05)))
        let end = min(duration, min(span.end + 0.4, max(span.end, nextStart - 0.05)))
        return TimeSpan(start, max(start + 0.1, end))
    }

    static func fromAudio(track: LoudnessTrack?, duration: Double, settings: MomentSettings) -> [MomentCandidate] {
        guard duration >= 1 else { return [] }
        if duration <= settings.maxLength {
            let span = TimeSpan(0, duration)
            let e = energy(span, track: track)
            let x = track?.excitement(in: span) ?? 0
            return [MomentCandidate(id: 0, span: span, text: "", score: combine(energy: e, excitement: x, pace: 0, hook: 0, emotion: 0, complete: true, length: duration, settings: settings, hasSpeech: false), energy: e, excitement: x, pace: 0, hookStrength: 0, emotion: 0, complete: true)]
        }
        var out: [MomentCandidate] = []
        let len = settings.targetLength
        var s = 0.0
        var id = 0
        let quiet = track?.silences(in: TimeSpan(0, duration), threshold: -38, minDuration: 0.3) ?? []
        func snap(_ t: Double) -> Double {
            // Move to the middle of the nearest quiet spot within 2 s.
            var best = t, dist = 2.0
            for q in quiet {
                let m = (q.start + q.end) / 2
                if abs(m - t) < dist { dist = abs(m - t); best = m }
            }
            return best
        }
        while s + settings.minLength <= duration {
            let a = snap(s)
            let b = min(duration, snap(a + len))
            if b - a >= settings.minLength && b - a <= settings.maxLength {
                let span = TimeSpan(a, b)
                let e = energy(span, track: track)
                let x = track?.excitement(in: span) ?? 0
                let score = combine(energy: e, excitement: x, pace: 0, hook: 0, emotion: 0, complete: true,
                                    length: span.duration, settings: settings, hasSpeech: false)
                out.append(MomentCandidate(id: id, span: span, text: "", score: score, energy: e, excitement: x,
                                           pace: 0, hookStrength: 0, emotion: 0, complete: true))
                id += 1
            }
            s += 5
        }
        return out
    }

    /// Best first, no two clips overlapping by more than 20% of the shorter one.
    public static func select(_ all: [MomentCandidate], settings: MomentSettings, duration: Double) -> [MomentCandidate] {
        let ranked = all.sorted { $0.score != $1.score ? $0.score > $1.score : $0.span.start < $1.span.start }
        var picked: [MomentCandidate] = []
        let limit = max(1, min(settings.maxClips, maxClipsFor(duration: duration, settings: settings)))
        for c in ranked {
            if picked.count >= limit { break }
            let clash = picked.contains { p in
                p.span.overlap(c.span) > 0.2 * min(p.span.duration, c.span.duration)
            }
            if !clash { picked.append(c) }
        }
        return picked.enumerated().map { i, c in
            var c = c
            c.id = i
            return c
        }
    }

    /// Roughly one clip per 2 minutes of video, between minClips and maxClips.
    public static func maxClipsFor(duration: Double, settings: MomentSettings) -> Int {
        let n = Int((duration / 120).rounded(.up))
        return min(settings.maxClips, max(settings.minClips, n))
    }
}
