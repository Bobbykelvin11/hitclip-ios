import Foundation

public enum CaptionStyle: String, Codable, CaseIterable, Sendable {
    case boldPop, classicBox, minimalClean, karaoke
    public var label: String {
        switch self {
        case .boldPop: return "Bold Pop"
        case .classicBox: return "Classic Box"
        case .minimalClean: return "Minimal Clean"
        case .karaoke: return "Karaoke"
        }
    }
}

public struct CaptionSettings: Codable, Equatable, Sendable {
    public var enabled = true
    public var style: CaptionStyle = .boldPop
    /// 0.6 ... 1.6 of the default size.
    public var size: Double = 1.0
    /// Center of the caption, 0 = top, 1 = bottom.
    public var positionY: Double = 0.70
    public var uppercase = false
    public init() {}
}

/// A few words shown together on screen; one of them is "active" (being spoken) at a time.
public struct CaptionPage: Codable, Equatable, Sendable {
    public var words: [Word]
    public var start: Double { words.first?.start ?? 0 }
    public var end: Double
    public var text: String { words.map(\.text).joined(separator: " ") }

    public init(words: [Word], end: Double? = nil) {
        self.words = words
        self.end = end ?? (words.last?.end ?? 0)
    }

    /// Index of the word being spoken at t (the last word that has started), or nil before the page.
    public func activeIndex(at t: Double) -> Int? {
        guard t >= start, t < end, !words.isEmpty else { return nil }
        var idx = 0
        for (i, w) in words.enumerated() where w.start <= t { idx = i }
        return idx
    }

    /// Replaces the text (user edit), spreading the new words evenly over the same time.
    public func replacingText(_ newText: String) -> CaptionPage {
        let parts = newText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if parts.isEmpty { return CaptionPage(words: [], end: end) }
        let s = start
        let total = max(0.1, end - s)
        let each = total / Double(parts.count)
        let ws = parts.enumerated().map { i, p in Word(text: p, start: s + Double(i) * each, duration: each) }
        return CaptionPage(words: ws, end: end)
    }
}

public enum CaptionPager {
    /// Groups words into short pages (max words / characters), breaking on sentence ends and pauses.
    /// Each page stays up until the next starts (up to a 0.6 s hold), so captions don't flicker.
    public static func pages(_ words: [Word], maxWords: Int = 3, maxChars: Int = 20, maxGap: Double = 0.6) -> [CaptionPage] {
        var groups: [[Word]] = []
        var cur: [Word] = []
        for w in words {
            if let last = cur.last {
                let chars = cur.map(\.text.count).reduce(0, +) + cur.count + w.text.count
                let endPunct = last.text.last.map { ".!?".contains($0) } ?? false
                if cur.count >= maxWords || chars > maxChars || w.start - last.end > maxGap || endPunct {
                    groups.append(cur)
                    cur = []
                }
            }
            cur.append(w)
        }
        if !cur.isEmpty { groups.append(cur) }
        var out: [CaptionPage] = []
        for (i, g) in groups.enumerated() {
            let natural = g.last!.end
            var end = natural + 0.6
            if i + 1 < groups.count { end = min(end, groups[i + 1].first!.start) }
            out.append(CaptionPage(words: g, end: max(natural, end)))
        }
        return out
    }

    /// The page on screen at t.
    public static func page(at t: Double, in pages: [CaptionPage]) -> Int? {
        var lo = 0, hi = pages.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let p = pages[mid]
            if t < p.start { hi = mid - 1 } else if t >= p.end { lo = mid + 1 } else { return mid }
        }
        return nil
    }
}

/// Which engagement edits are on for a clip.
public struct EngagementOptions: Codable, Equatable, Sendable {
    public var hookBanner = true
    public var trimDeadAir = true
    public var emphasisZoom = true
    public var progressBar = true
    public var progressAtTop = true
    public var endPrompt = true
    public init() {}

    public static let hookDuration = 3.0
    public static let promptDuration = 3.0
}

/// Simple timing for overlays that appear at the start / end.
public enum OverlayTiming {
    /// Hook banner: pops in over 0.25 s, holds, fades out over the last 0.4 s of its 3 s.
    public static func hookAlpha(_ t: Double, duration: Double = EngagementOptions.hookDuration) -> Double {
        if t < 0 || t > duration { return 0 }
        if t < 0.25 { return t / 0.25 }
        if t > duration - 0.4 { return max(0, (duration - t) / 0.4) }
        return 1
    }

    public static func hookScale(_ t: Double) -> Double {
        if t < 0 { return 0.85 }
        if t < 0.25 { return 0.85 + 0.2 * (t / 0.25) }        // overshoot to 1.05
        if t < 0.4 { return 1.05 - 0.05 * ((t - 0.25) / 0.15) }
        return 1
    }

    /// End prompt: visible for the last 3 s (or the last third of very short clips), 0.3 s fade-in.
    public static func promptAlpha(_ t: Double, clipDuration: Double, duration: Double = EngagementOptions.promptDuration) -> Double {
        let d = min(duration, clipDuration / 3)
        let start = clipDuration - d
        if t < start || t > clipDuration { return 0 }
        return min(1, (t - start) / 0.3)
    }

    /// Progress bar fraction 0...1.
    public static func progress(_ t: Double, duration: Double) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, t / duration))
    }
}
