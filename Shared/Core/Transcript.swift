import Foundation

/// One recognized word with its time in the source video (seconds).
public struct Word: Codable, Equatable, Hashable, Sendable {
    public var text: String
    public var start: Double
    public var duration: Double
    public var end: Double { start + duration }
    public var mid: Double { start + duration / 2 }

    public init(text: String, start: Double, duration: Double) {
        self.text = text
        self.start = start
        self.duration = max(0, duration)
    }
}

/// A simple time span in seconds.
public struct TimeSpan: Codable, Equatable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public var duration: Double { max(0, end - start) }
    public init(_ start: Double, _ end: Double) {
        self.start = start
        self.end = end
    }
    public func contains(_ t: Double) -> Bool { t >= start && t < end }
    public func overlap(_ o: TimeSpan) -> Double { max(0, min(end, o.end) - max(start, o.start)) }
}

/// Splits a long audio track into overlapping chunks, so each one stays under Apple's 1-minute speech limit.
public enum ChunkPlanner {
    public struct Chunk: Equatable, Sendable {
        public var index: Int
        public var span: TimeSpan
        /// The part of this chunk whose words are kept when stitching (the overlap is split in half).
        public var owned: TimeSpan
    }

    public static func chunks(duration: Double, length: Double = 45, overlap: Double = 5) -> [Chunk] {
        guard duration > 0.05 else { return [] }
        let len = max(5, length)
        let ov = min(max(0, overlap), len / 2)
        if duration <= len { return [Chunk(index: 0, span: TimeSpan(0, duration), owned: TimeSpan(0, duration))] }
        let step = len - ov
        var spans: [TimeSpan] = []
        var s = 0.0
        while s < duration - 0.001 {
            let e = min(duration, s + len)
            spans.append(TimeSpan(s, e))
            if e >= duration { break }
            s += step
        }
        // Avoid a tiny last chunk: merge it into the previous one if it adds less than the overlap.
        if spans.count >= 2, let last = spans.last, last.duration <= ov + 0.5 {
            spans.removeLast()
            spans[spans.count - 1].end = duration
        }
        var out: [Chunk] = []
        for (i, sp) in spans.enumerated() {
            let ownStart = i == 0 ? 0 : (sp.start + spans[i - 1].end) / 2
            let ownEnd = i == spans.count - 1 ? duration : (spans[i + 1].start + sp.end) / 2
            out.append(Chunk(index: i, span: sp, owned: TimeSpan(ownStart, ownEnd)))
        }
        return out
    }
}

/// Joins the words of overlapping chunks into one transcript with absolute times.
public enum TranscriptStitcher {
    /// words: per chunk, times relative to the chunk start.
    public static func stitch(_ parts: [(chunk: ChunkPlanner.Chunk, words: [Word])]) -> [Word] {
        var all: [Word] = []
        let sorted = parts.sorted { $0.chunk.index < $1.chunk.index }
        for (i, part) in sorted.enumerated() {
            let isLast = i == sorted.count - 1
            for w in part.words {
                let abs = Word(text: w.text, start: w.start + part.chunk.span.start, duration: w.duration)
                let m = abs.mid
                let inside = m >= part.chunk.owned.start && (m < part.chunk.owned.end || (isLast && m <= part.chunk.owned.end + 0.5))
                if inside { all.append(abs) }
            }
        }
        all.sort { $0.start < $1.start }
        // Drop a repeated word right at a seam (same text, starts within 0.3 s).
        var out: [Word] = []
        for w in all {
            if let prev = out.last, normalize(prev.text) == normalize(w.text), abs(prev.start - w.start) < 0.3 { continue }
            out.append(w)
        }
        return out
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

/// A sentence (or a natural phrase) made of words.
public struct Sentence: Equatable, Sendable {
    public var words: [Word]
    public var start: Double { words.first?.start ?? 0 }
    public var end: Double { words.last?.end ?? 0 }
    public var text: String { words.map(\.text).joined(separator: " ") }
    public var endsCleanly: Bool {
        guard let last = words.last?.text.last else { return false }
        return ".!?".contains(last)
    }
    public init(words: [Word]) { self.words = words }
}

public enum SentenceSplitter {
    /// Breaks on end punctuation, on a pause longer than maxGap, or when a phrase gets longer than maxDuration.
    public static func split(_ words: [Word], maxGap: Double = 0.8, maxDuration: Double = 14) -> [Sentence] {
        var out: [Sentence] = []
        var cur: [Word] = []
        for w in words {
            if let last = cur.last {
                let gap = w.start - last.end
                let tooLong = w.end - (cur.first?.start ?? w.start) > maxDuration
                if gap > maxGap || tooLong {
                    out.append(Sentence(words: cur))
                    cur = []
                }
            }
            cur.append(w)
            if let c = w.text.last, ".!?".contains(c) {
                out.append(Sentence(words: cur))
                cur = []
            }
        }
        if !cur.isEmpty { out.append(Sentence(words: cur)) }
        return out
    }
}

/// Light, safe cleanup of recognized words for on-screen captions (standard English casing, no filler sounds).
public enum CaptionCleaner {
    public static let fillers: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "erm", "er", "hmm", "hm", "mm", "mmm", "ah", "eh"]

    public static func clean(_ words: [Word]) -> [Word] {
        var out: [Word] = []
        var capitalizeNext = true
        for w in words {
            var text = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            let bare = text.lowercased().filter { $0.isLetter }
            if fillers.contains(bare) {
                // Keep sentence punctuation the filler carried.
                if let p = text.last, ".!?".contains(p), var prev = out.popLast() {
                    if let l = prev.text.last, !".!?,".contains(l) { prev.text += String(p) }
                    out.append(prev)
                    capitalizeNext = true
                }
                continue
            }
            if let prev = out.last, TranscriptStitcher.normalize(prev.text) == TranscriptStitcher.normalize(text),
               !(prev.text.last.map { ".!?".contains($0) } ?? false), bare.count > 0 {
                // "I I think" -> "I think": stretch the kept word over the repeat.
                out[out.count - 1].duration = max(prev.duration, w.end - prev.start)
                continue
            }
            text = fixPronounI(text)
            if capitalizeNext, let f = text.first, f.isLowercase {
                text = f.uppercased() + text.dropFirst()
            }
            capitalizeNext = text.last.map { ".!?".contains($0) } ?? false
            out.append(Word(text: text, start: w.start, duration: w.duration))
        }
        return out
    }

    static func fixPronounI(_ t: String) -> String {
        let lower = t.lowercased()
        let core = lower.trimmingCharacters(in: .punctuationCharacters)
        let forms = ["i", "i'm", "i've", "i'll", "i'd", "i’m", "i’ve", "i’ll", "i’d"]
        if forms.contains(core), t.first == "i" {
            return "I" + t.dropFirst()
        }
        return t
    }
}

public enum TimeText {
    /// 75.4 -> "1:15"
    public static func short(_ s: Double) -> String {
        let t = max(0, Int(s.rounded(.down)))
        if t >= 3600 { return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60) }
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
