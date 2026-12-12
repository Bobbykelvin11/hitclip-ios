import Foundation

/// A rectangle in pixels, top-left origin (Double only, so it builds on Linux too).
public struct PixelRect: Codable, Equatable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
}

public enum ReframeMode: String, Codable, CaseIterable, Sendable {
    case track, splitScreen, blurFill, original
    public var label: String {
        switch self {
        case .track: return "Auto Face-Track 9:16"
        case .splitScreen: return "1-on-1 Split Screen 9:16"
        case .blurFill: return "Fill 9:16"
        case .original: return "Original"
        }
    }
    public var isVertical: Bool { self != .original }
}

public enum CropMath {
    public static let vertical = (width: 1080.0, height: 1920.0)

    /// The 9:16 window of a source frame (upright pixels) centered on (cx, cy) in 0...1, zoomed in by \`zoom\` (>= 1).
    /// Always stays inside the frame.
    public static func crop916(sourceWidth w: Double, sourceHeight h: Double, centerX cx: Double, centerY cy: Double = 0.5,
                               zoom: Double = 1) -> PixelRect {
        let z = max(1, zoom)
        let target = 9.0 / 16.0
        var cw: Double, ch: Double
        if w / h > target {
            ch = h / z
            cw = ch * target
        } else {
            cw = w / z
            ch = cw / target
            if ch > h { ch = h; cw = ch * target }
        }
        let x = min(max(cx * w - cw / 2, 0), w - cw)
        let y = min(max(cy * h - ch / 2, 0), h - ch)
        return PixelRect(x: x, y: y, width: cw, height: ch)
    }

    /// Fits a w x h picture inside the box, keeping its shape (letterbox). Returns the drawn rect, top-left origin.
    public static func aspectFit(width w: Double, height h: Double, into bw: Double, _ bh: Double) -> PixelRect {
        guard w > 0, h > 0 else { return PixelRect(x: 0, y: 0, width: bw, height: bh) }
        let s = min(bw / w, bh / h)
        let dw = w * s, dh = h * s
        return PixelRect(x: (bw - dw) / 2, y: (bh - dh) / 2, width: dw, height: dh)
    }

    /// Fills the box, keeping its shape (overflow is cropped). Returns the drawn rect, top-left origin.
    public static func aspectFill(width w: Double, height h: Double, into bw: Double, _ bh: Double) -> PixelRect {
        guard w > 0, h > 0 else { return PixelRect(x: 0, y: 0, width: bw, height: bh) }
        let s = max(bw / w, bh / h)
        let dw = w * s, dh = h * s
        return PixelRect(x: (bw - dw) / 2, y: (bh - dh) / 2, width: dw, height: dh)
    }

    /// Output size for a mode. Original keeps the source shape with the long side at most 1920 (even numbers).
    public static func renderSize(mode: ReframeMode, sourceWidth w: Double, sourceHeight h: Double) -> (width: Double, height: Double) {
        switch mode {
        case .track, .splitScreen, .blurFill: return vertical
        case .original:
            guard w > 0, h > 0 else { return vertical }
            let s = min(1, 1920 / max(w, h))
            func even(_ v: Double) -> Double { max(2, (v * s / 2).rounded() * 2) }
            return (even(w), even(h))
        }
    }
}

/// Where the speaker is over time (normalized 0...1 in the upright source frame).
public struct FaceTrack: Codable, Equatable, Sendable {
    public struct Sample: Codable, Equatable, Sendable {
        public var time: Double
        public var x: Double
        public var y: Double
        public var found: Bool
        public init(time: Double, x: Double, y: Double, found: Bool) {
            self.time = time; self.x = x; self.y = y; self.found = found
        }
    }

    public var samples: [Sample]
    public init(samples: [Sample]) { self.samples = samples.sorted { $0.time < $1.time } }

    /// Fills gaps (no face) with the last seen position, removes jitter, and only moves when the subject
    /// really moves (dead zone), so the camera glides instead of shaking.
    public func smoothed(deadZone: Double = 0.06, alpha: Double = 0.35) -> FaceTrack {
        guard !samples.isEmpty else { return self }
        let firstFound = samples.first(where: { $0.found })
        var lastX = firstFound?.x ?? 0.5
        var lastY = firstFound?.y ?? 0.42
        var filled: [Sample] = []
        for s in samples {
            if s.found { lastX = s.x; lastY = s.y }
            filled.append(Sample(time: s.time, x: lastX, y: lastY, found: s.found))
        }
        // Median of 3 to drop single-frame jumps.
        var med = filled
        if filled.count >= 3 {
            for i in 1..<(filled.count - 1) {
                med[i].x = [filled[i - 1].x, filled[i].x, filled[i + 1].x].sorted()[1]
                med[i].y = [filled[i - 1].y, filled[i].y, filled[i + 1].y].sorted()[1]
            }
        }
        var out: [Sample] = []
        var anchorX = med[0].x, anchorY = med[0].y
        var curX = anchorX, curY = anchorY
        for s in med {
            if abs(s.x - anchorX) > deadZone { anchorX = s.x }
            if abs(s.y - anchorY) > deadZone { anchorY = s.y }
            curX += (anchorX - curX) * alpha
            curY += (anchorY - curY) * alpha
            out.append(Sample(time: s.time, x: curX, y: curY, found: s.found))
        }
        return FaceTrack(samples: out)
    }

    /// Linear in-between position at time t (holds the ends).
    public func center(at t: Double) -> (x: Double, y: Double) {
        guard let first = samples.first, let last = samples.last else { return (0.5, 0.42) }
        if t <= first.time { return (first.x, first.y) }
        if t >= last.time { return (last.x, last.y) }
        var lo = 0, hi = samples.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if samples[mid].time <= t { lo = mid } else { hi = mid }
        }
        let a = samples[lo], b = samples[hi]
        let k = (t - a.time) / max(1e-6, b.time - a.time)
        return (a.x + (b.x - a.x) * k, a.y + (b.y - a.y) * k)
    }
}

/// Smooth, subtle punch-in zooms on high-energy moments.
public struct ZoomPlan: Codable, Equatable, Sendable {
    public var times: [Double]
    public var maxZoom: Double
    public static let rampIn = 0.35
    public static let hold = 1.2
    public static let rampOut = 0.6

    public init(times: [Double], maxZoom: Double = 1.12) {
        self.times = times.sorted()
        self.maxZoom = maxZoom
    }

    /// Picks peak times (loudest first) at least minGap apart, at most one per 6 s, away from the very ends.
    public static func pick(peaks: [Double], duration: Double, minGap: Double = 4) -> [Double] {
        let limit = max(0, Int(duration / 6))
        var out: [Double] = []
        for p in peaks where p > 0.5 && p < duration - 1.5 {
            if out.count >= limit { break }
            if out.contains(where: { abs($0 - p) < minGap }) { continue }
            out.append(p)
        }
        return out.sorted()
    }

    static func smoothstep(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    public func zoom(at t: Double) -> Double {
        var best = 1.0
        for c in times {
            let start = c - Self.rampIn
            let endHold = c + Self.hold
            let end = endHold + Self.rampOut
            if t < start || t > end { continue }
            let k: Double
            if t < c { k = Self.smoothstep((t - start) / Self.rampIn) }
            else if t <= endHold { k = 1 }
            else { k = 1 - Self.smoothstep((t - endHold) / Self.rampOut) }
            best = max(best, 1 + (maxZoom - 1) * k)
        }
        return best
    }
}
