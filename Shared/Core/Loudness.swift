import Foundation

/// Loudness (dBFS) per short window of the whole audio track.
public struct LoudnessTrack: Codable, Equatable, Sendable {
    public var window: Double
    public var db: [Double]
    public static let floor = -90.0

    public init(window: Double, db: [Double]) {
        self.window = window
        self.db = db
    }

    public var duration: Double { Double(db.count) * window }

    func index(_ t: Double) -> Int { Int((t / window).rounded(.down)) }

    public func level(at t: Double) -> Double {
        let i = index(t)
        guard i >= 0, i < db.count else { return Self.floor }
        return db[i]
    }

    public func values(in span: TimeSpan) -> ArraySlice<Double> {
        let a = max(0, index(span.start))
        let b = min(db.count, max(a, index(span.end)))
        return db[a..<b]
    }

    public func mean(in span: TimeSpan) -> Double {
        let v = values(in: span)
        if v.isEmpty { return Self.floor }
        return v.reduce(0, +) / Double(v.count)
    }

    /// Median of the windows that are not silent; a steady reference level for this video.
    public var speechLevel: Double {
        let loud = db.filter { $0 > -60 }.sorted()
        if loud.isEmpty { return -40 }
        return loud[loud.count / 2]
    }

    /// Fraction of windows in the span that are 6 dB or more above the video's normal speaking level.
    public func excitement(in span: TimeSpan) -> Double {
        let v = values(in: span)
        if v.isEmpty { return 0 }
        let ref = speechLevel + 6
        return Double(v.filter { $0 >= ref }.count) / Double(v.count)
    }

    /// Quiet stretches inside the span: below threshold for at least minDuration seconds.
    public func silences(in span: TimeSpan, threshold: Double = -38, minDuration: Double = 0.65) -> [TimeSpan] {
        var out: [TimeSpan] = []
        let a = max(0, index(span.start))
        let b = min(db.count, index(span.end) + 1)
        guard a < b else { return [] }
        var runStart: Int? = nil
        for i in a..<b {
            if db[i] < threshold {
                if runStart == nil { runStart = i }
            } else if let s = runStart {
                appendRun(s, i, span: span, minDuration: minDuration, into: &out)
                runStart = nil
            }
        }
        if let s = runStart { appendRun(s, b, span: span, minDuration: minDuration, into: &out) }
        return out
    }

    private func appendRun(_ s: Int, _ e: Int, span: TimeSpan, minDuration: Double, into out: inout [TimeSpan]) {
        let ts = max(span.start, Double(s) * window)
        let te = min(span.end, Double(e) * window)
        if te - ts >= minDuration - 1e-9 { out.append(TimeSpan(ts, te)) }
    }

    /// Times of loud peaks (local maxima of a 0.5 s average, at least \`aboveSpeech\` dB over the speaking level), loudest first.
    public func peaks(in span: TimeSpan, aboveSpeech: Double = 4, minGap: Double = 3) -> [Double] {
        let a = max(0, index(span.start))
        let b = min(db.count, index(span.end))
        guard b - a > 4 else { return [] }
        let half = max(1, Int((0.25 / window).rounded()))
        var smooth: [Double] = []
        smooth.reserveCapacity(b - a)
        for i in a..<b {
            let lo = max(a, i - half), hi = min(b, i + half + 1)
            var sum = 0.0
            for j in lo..<hi { sum += db[j] }
            smooth.append(sum / Double(hi - lo))
        }
        let ref = speechLevel + aboveSpeech
        var cands: [(t: Double, v: Double)] = []
        for k in 1..<(smooth.count - 1) where smooth[k] >= ref && smooth[k] >= smooth[k - 1] && smooth[k] > smooth[k + 1] {
            cands.append((Double(a + k) * window + window / 2, smooth[k]))
        }
        cands.sort { $0.v > $1.v }
        var picked: [Double] = []
        for c in cands where !picked.contains(where: { abs($0 - c.t) < minGap }) { picked.append(c.t) }
        return picked
    }
}

/// Streams audio samples and measures loudness per window, without keeping the samples (long videos stay light).
public final class LoudnessMeter {
    public let sampleRate: Double
    public let window: Double
    private let perWindow: Int
    private var sumSquares: Double = 0
    private var count = 0
    private(set) public var db: [Double] = []

    public init(sampleRate: Double = 16_000, window: Double = 0.05) {
        self.sampleRate = sampleRate
        self.window = window
        self.perWindow = max(1, Int((sampleRate * window).rounded()))
    }

    public func append(_ samples: UnsafeBufferPointer<Float>) {
        for s in samples {
            let v = Double(s)
            sumSquares += v * v
            count += 1
            if count == perWindow { flush() }
        }
    }

    public func append(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { append($0) }
    }

    private func flush() {
        let rms = (sumSquares / Double(max(1, count))).squareRoot()
        db.append(rms > 0 ? max(LoudnessTrack.floor, 20 * log10(rms)) : LoudnessTrack.floor)
        sumSquares = 0
        count = 0
    }

    public func finish() -> LoudnessTrack {
        if count > perWindow / 2 { flush() }
        sumSquares = 0
        count = 0
        return LoudnessTrack(window: window, db: db)
    }
}
