import Foundation

/// The clip as a list of source-time pieces played back to back (after dead-air cuts).
public struct TimeMap: Codable, Equatable, Sendable {
    public var pieces: [TimeSpan]

    public init(pieces: [TimeSpan]) { self.pieces = pieces.filter { $0.duration > 0.001 } }

    public var outputDuration: Double { pieces.reduce(0) { $0 + $1.duration } }

    /// Source second -> finished-clip second (nil if that moment was cut).
    public func toOutput(_ source: Double) -> Double? {
        var acc = 0.0
        for p in pieces {
            if source >= p.start && source < p.end { return acc + (source - p.start) }
            acc += p.duration
        }
        if let last = pieces.last, abs(source - last.end) < 1e-6 { return acc }
        return nil
    }

    /// Finished-clip second -> source second.
    public func toSource(_ output: Double) -> Double {
        guard let first = pieces.first else { return output }
        if output <= 0 { return first.start }
        var acc = 0.0
        for p in pieces {
            if output < acc + p.duration { return p.start + (output - acc) }
            acc += p.duration
        }
        return pieces.last!.end
    }

    /// Output times where one piece ends and the next begins (the cut points).
    public var cutPoints: [Double] {
        var out: [Double] = []
        var acc = 0.0
        for p in pieces.dropLast() {
            acc += p.duration
            out.append(acc)
        }
        return out
    }

    /// Words moved onto the finished-clip timeline; words whose middle falls in a cut are dropped.
    public func mapWords(_ words: [Word]) -> [Word] {
        var out: [Word] = []
        for w in words {
            guard let s = toOutput(w.mid) else { continue }
            let half = w.duration / 2
            // Clamp the word inside its own piece so it never spans a cut.
            var start = s - half
            var end = s + half
            if let piece = pieces.first(where: { w.mid >= $0.start && w.mid < $0.end }), let pStart = toOutput(piece.start) {
                start = max(start, pStart)
                end = min(end, pStart + piece.duration)
            }
            out.append(Word(text: w.text, start: max(0, start), duration: max(0.05, end - start)))
        }
        return out
    }
}

public struct DeadAirSettings: Codable, Equatable, Sendable {
    public var threshold: Double = -38
    public var minSilence: Double = 0.65
    /// Natural breathing room left on each side of a cut.
    public var pad: Double = 0.12
    public init() {}
}

public enum DeadAirCutter {
    /// The parts of \`span\` to keep: every pause longer than minSilence is shortened to 2 x pad.
    /// If the result would remove more than 60% of the clip (a quiet clip), nothing is cut.
    public static func keep(_ span: TimeSpan, track: LoudnessTrack, settings: DeadAirSettings = DeadAirSettings()) -> TimeMap {
        let silences = track.silences(in: span, threshold: settings.threshold, minDuration: settings.minSilence)
        var pieces: [TimeSpan] = []
        var cursor = span.start
        for s in silences {
            // A pause at the very start or end is trimmed fully except for the pad.
            let cutStart = s.start <= span.start + 1e-6 ? s.start : s.start + settings.pad
            let cutEnd = s.end >= span.end - 1e-6 ? s.end : s.end - settings.pad
            if cutEnd - cutStart < 0.05 { continue }
            if cutStart > cursor { pieces.append(TimeSpan(cursor, cutStart)) }
            cursor = max(cursor, cutEnd)
        }
        if cursor < span.end { pieces.append(TimeSpan(cursor, span.end)) }
        let map = TimeMap(pieces: pieces)
        if map.outputDuration < span.duration * 0.4 || map.pieces.isEmpty { return TimeMap(pieces: [span]) }
        return map
    }
}
