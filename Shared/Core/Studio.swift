import Foundation

// MARK: - Split sizes

/// Estimated file size of a clip from the source video's bitrate (file size x duration ratio).
public enum SplitSize {
    /// Source bits per second (0 if unknown).
    public static func bitrate(sourceBytes: Int64, sourceDuration: Double) -> Double {
        guard sourceBytes > 0, sourceDuration > 0, sourceDuration.isFinite else { return 0 }
        return Double(sourceBytes) * 8 / sourceDuration
    }

    /// Bytes of a clip lasting clipDuration seconds at the source bitrate.
    public static func estimatedBytes(sourceBytes: Int64, sourceDuration: Double, clipDuration: Double) -> Int64 {
        guard sourceBytes > 0, sourceDuration > 0, clipDuration > 0 else { return 0 }
        let ratio = min(1, clipDuration / sourceDuration)
        return Int64((Double(sourceBytes) * ratio).rounded())
    }

    public static func estimatedMB(sourceBytes: Int64, sourceDuration: Double, clipDuration: Double) -> Double {
        Double(estimatedBytes(sourceBytes: sourceBytes, sourceDuration: sourceDuration, clipDuration: clipDuration)) / 1_000_000
    }

    /// "≈ 12.4 MB", "≈ 850 KB", or "—" when unknown.
    public static func label(bytes: Int64) -> String {
        if bytes <= 0 { return "—" }
        if bytes < 1_000_000 { return "≈ \(max(1, Int((Double(bytes) / 1000).rounded()))) KB" }
        let mb = Double(bytes) / 1_000_000
        return mb < 100 ? String(format: "≈ %.1f MB", mb) : String(format: "≈ %.0f MB", mb)
    }

    /// Finished length of a clip after dead-air cuts and the speed change.
    public static func finishedDuration(timelineDuration: Double, speed: Double) -> Double {
        timelineDuration / SpeedControl.clamp(speed)
    }
}

/// Exact timecodes, e.g. "01:02:03.450" or "02:03.450".
public enum Timecode {
    public static func string(_ seconds: Double) -> String {
        let s = max(0, seconds.isFinite ? seconds : 0)
        let totalMs = Int((s * 1000).rounded())
        let ms = totalMs % 1000
        let sec = (totalMs / 1000) % 60
        let min = (totalMs / 60000) % 60
        let hr = totalMs / 3_600_000
        if hr > 0 { return String(format: "%02d:%02d:%02d.%03d", hr, min, sec, ms) }
        return String(format: "%02d:%02d.%03d", min, sec, ms)
    }
}

// MARK: - Group clipping (split into parts / interval)

public enum SplitMode: String, Codable, CaseIterable, Sendable {
    case parts, interval
    public var label: String { self == .parts ? "Number of parts" : "Every N seconds" }
}

public enum SplitPlanner {
    /// Splits 0..<duration into n equal parts.
    public static func byParts(duration: Double, parts: Int) -> [TimeSpan] {
        guard duration > 0 else { return [] }
        let n = max(1, min(parts, 500))
        let step = duration / Double(n)
        var out: [TimeSpan] = []
        for i in 0..<n {
            let start = Double(i) * step
            let end: Double = (i == n - 1) ? duration : Double(i + 1) * step
            out.append(TimeSpan(start, end))
        }
        return out
    }

    /// Splits into back-to-back pieces of interval seconds. A last piece shorter than minLast seconds (default: 20% of the interval, at most 5 s) is merged into the one before.
    public static func byInterval(duration: Double, interval: Double, minLast: Double? = nil) -> [TimeSpan] {
        guard duration > 0 else { return [] }
        let step = max(1, interval)
        let tail = minLast ?? min(5, step * 0.2)
        var out: [TimeSpan] = []
        var t = 0.0
        while t < duration - 1e-9 && out.count < 500 {
            out.append(TimeSpan(t, min(duration, t + step)))
            t += step
        }
        if out.count > 1, let last = out.last, last.duration < tail {
            out.removeLast()
            out[out.count - 1].end = duration
        }
        return out
    }

    public static func spans(mode: SplitMode, value: Double, duration: Double) -> [TimeSpan] {
        switch mode {
        case .parts: return byParts(duration: duration, parts: Int(value.rounded()))
        case .interval: return byInterval(duration: duration, interval: value)
        }
    }

    /// Ready-to-edit plans for each part (text taken from the words spoken inside it).
    public static func plans(spans: [TimeSpan], words: [Word], startRank: Int = 1) -> [ClipPlan] {
        let n = spans.count
        return spans.enumerated().map { i, span in
            let text = words.filter { $0.mid >= span.start && $0.mid < span.end }.map(\.text).joined(separator: " ")
            let keys = Keywords.top(text, max: 4).map { "#" + $0 }
            let first = TextTools.firstSentence(text, maxWords: 9)
            let hook = first.isEmpty ? "Part \(i + 1) of \(n)" : "Part \(i + 1): \(first)"
            let w = ClipWriting(hook: TextTools.cleanLine(hook, maxChars: 60),
                                reason: "Group clip: part \(i + 1) of \(n), \(Timecode.string(span.start)) – \(Timecode.string(span.end)).",
                                writeUp: text.isEmpty ? "Part \(i + 1) of \(n)." : TextTools.cleanLine(text, maxChars: 220),
                                cta: i < n - 1 ? "Follow for part \(i + 2)!" : "Which part was your favourite?",
                                hashtags: Hashtags.normalize(["#fyp", "#viral", "#part\(i + 1)", "#clips", "#foryou"], keywords: keys, min: 8, max: 15))
            var p = ClipPlan(rank: startRank + i, span: span, viralScore: 50, writing: w, transcript: text)
            p.origin = .split
            return p
        }
    }
}

// MARK: - Speed, colour

public enum SpeedControl {
    public static let range = 0.5...2.0
    public static let presets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    public static func clamp(_ s: Double) -> Double {
        guard s.isFinite, s > 0 else { return 1 }
        return min(range.upperBound, max(range.lowerBound, s))
    }
    /// Finished-clip time (after speed) -> timeline time (before speed).
    public static func timelineTime(_ t: Double, speed: Double) -> Double { t * clamp(speed) }
    public static func label(_ s: Double) -> String {
        String(format: "%gx", clamp(s))
    }
}

/// Subtle Core Image polish (contrast / saturation / vibrance) — punchy without changing skin tones.
public struct ColorPunch: Equatable, Sendable {
    public var contrast: Double
    public var saturation: Double
    public var brightness: Double
    public var vibrance: Double
    public static let pro = ColorPunch(contrast: 1.08, saturation: 1.06, brightness: 0.01, vibrance: 0.22)
    public static let off = ColorPunch(contrast: 1, saturation: 1, brightness: 0, vibrance: 0)
    public init(contrast: Double, saturation: Double, brightness: Double, vibrance: Double) {
        self.contrast = contrast; self.saturation = saturation; self.brightness = brightness; self.vibrance = vibrance
    }
}

// MARK: - 1-on-1 split screen

/// Layout for a 1-on-1 (two-person) landscape video stacked into a 9:16 frame:
/// the left half (speaker A) fills the top panel and the right half (speaker B) the bottom panel.
public struct DualSplitLayout: Equatable, Sendable {
    /// Source rects (upright pixels, top-left origin) for the top and bottom panels.
    public var topCrop: PixelRect
    public var bottomCrop: PixelRect
    /// Panel rects in the render frame (top-left origin).
    public var topPanel: PixelRect
    public var bottomPanel: PixelRect
    public var divider: PixelRect

    /// focusA / focusB: horizontal focus (0 = left edge, 1 = right edge) inside each speaker's half.
    /// focusY: vertical focus in the source (faces sit a little above the middle). swap puts speaker B on top.
    public static func make(sourceWidth w: Double, sourceHeight h: Double, renderWidth rw: Double = 1080, renderHeight rh: Double = 1920,
                            focusA: Double = 0.5, focusB: Double = 0.5, focusY: Double = 0.42, dividerHeight: Double = 6,
                            zoom: Double = 1, swap: Bool = false) -> DualSplitLayout {
        let d = max(0, min(dividerHeight, rh / 4))
        let ph = (rh - d) / 2
        let topPanel = PixelRect(x: 0, y: 0, width: rw, height: ph)
        let divider = PixelRect(x: 0, y: ph, width: rw, height: d)
        let bottomPanel = PixelRect(x: 0, y: ph + d, width: rw, height: rh - ph - d)
        let a = crop(halfX: 0, halfWidth: w / 2, height: h, aspect: rw / ph, focusX: focusA, focusY: focusY, zoom: zoom)
        let b = crop(halfX: w / 2, halfWidth: w / 2, height: h, aspect: rw / bottomPanel.height, focusX: focusB, focusY: focusY, zoom: zoom)
        return DualSplitLayout(topCrop: swap ? b : a, bottomCrop: swap ? a : b, topPanel: topPanel, bottomPanel: bottomPanel, divider: divider)
    }

    /// The largest window of the given aspect (w/h) inside one half of the frame, centred on the focus and kept inside the half.
    public static func crop(halfX: Double, halfWidth hw: Double, height h: Double, aspect: Double, focusX: Double, focusY: Double, zoom: Double) -> PixelRect {
        guard hw > 0, h > 0, aspect > 0 else { return PixelRect(x: halfX, y: 0, width: max(0, hw), height: max(0, h)) }
        let z = max(1, zoom)
        var cw: Double, ch: Double
        if hw / h > aspect {
            ch = h / z; cw = ch * aspect
        } else {
            cw = hw / z; ch = cw / aspect
        }
        let fx = min(1, max(0, focusX)), fy = min(1, max(0, focusY))
        let x = min(max(halfX + fx * hw - cw / 2, halfX), halfX + hw - cw)
        let y = min(max(fy * h - ch / 2, 0), h - ch)
        return PixelRect(x: x, y: y, width: cw, height: ch)
    }
}

// MARK: - Voice / sound effects

public enum EQKind: String, Codable, Sendable {
    case parametric, lowShelf, highShelf, highPass, lowPass
}

public struct EQBandSpec: Codable, Equatable, Sendable {
    public var kind: EQKind
    public var frequency: Double
    public var gain: Double
    public var bandwidth: Double
    public init(_ kind: EQKind, _ frequency: Double, gain: Double = 0, bandwidth: Double = 1) {
        self.kind = kind; self.frequency = frequency; self.gain = gain; self.bandwidth = bandwidth
    }
}

public struct VoiceEffectParams: Equatable, Sendable {
    /// AVAudioUnitTimePitch pitch in cents (-2400...2400). Rate always stays 1 so the clip length never changes.
    public var pitchCents: Double
    public var globalGain: Double
    public var bands: [EQBandSpec]
    public var isNeutral: Bool { pitchCents == 0 && globalGain == 0 && bands.isEmpty }
}

public enum VoicePreset: String, Codable, CaseIterable, Sendable {
    case original, studioClarity, podcastWarm, deepVoice, highPitch, radioLoFi

    public var label: String {
        switch self {
        case .original: return "Original"
        case .studioClarity: return "Studio Clarity"
        case .podcastWarm: return "Podcast Warm"
        case .deepVoice: return "Deep Voice"
        case .highPitch: return "High Pitch"
        case .radioLoFi: return "Radio / Lo-Fi"
        }
    }

    public var params: VoiceEffectParams {
        switch self {
        case .original:
            return VoiceEffectParams(pitchCents: 0, globalGain: 0, bands: [])
        case .studioClarity:
            return VoiceEffectParams(pitchCents: 0, globalGain: 1, bands: [
                EQBandSpec(.highPass, 85), EQBandSpec(.parametric, 300, gain: -3, bandwidth: 1.2),
                EQBandSpec(.parametric, 3200, gain: 4, bandwidth: 1.0), EQBandSpec(.highShelf, 10000, gain: 3)])
        case .podcastWarm:
            return VoiceEffectParams(pitchCents: 0, globalGain: 1, bands: [
                EQBandSpec(.highPass, 70), EQBandSpec(.lowShelf, 180, gain: 4),
                EQBandSpec(.parametric, 2500, gain: 2, bandwidth: 1.4), EQBandSpec(.highShelf, 9000, gain: -2)])
        case .deepVoice:
            return VoiceEffectParams(pitchCents: -400, globalGain: 1, bands: [EQBandSpec(.lowShelf, 150, gain: 3)])
        case .highPitch:
            return VoiceEffectParams(pitchCents: 500, globalGain: 0, bands: [EQBandSpec(.highPass, 120)])
        case .radioLoFi:
            return VoiceEffectParams(pitchCents: 0, globalGain: 3, bands: [
                EQBandSpec(.highPass, 450), EQBandSpec(.lowPass, 3400),
                EQBandSpec(.parametric, 1500, gain: 6, bandwidth: 0.8)])
        }
    }
}

// MARK: - Audio settings, voiceover and the 3-channel mixer

public enum MusicMode: String, Codable, CaseIterable, Sendable {
    case mix, replace
    public var label: String { self == .mix ? "Mix under original" : "Replace original sound" }
}

/// One recorded voiceover take, saved per clip (file lives in Library/Voiceovers).
public struct VoiceoverTake: Codable, Equatable, Sendable {
    public var fileName: String
    public var duration: Double
    /// Finished-clip second where the take starts.
    public var startAt: Double
    public var recorded: Date
    public init(fileName: String, duration: Double, startAt: Double, recorded: Date) {
        self.fileName = fileName; self.duration = duration; self.startAt = startAt; self.recorded = recorded
    }
    /// Where the take plays inside a finished clip of clipDuration seconds (nil if it falls outside).
    public func span(clipDuration: Double) -> TimeSpan? {
        let s = max(0, startAt)
        let e = min(clipDuration, s + duration)
        return e - s > 0.05 ? TimeSpan(s, e) : nil
    }
}

public struct AudioSettings: Codable, Equatable, Sendable {
    public var originalVolume: Double = 1
    public var originalMuted = false
    public var voiceoverVolume: Double = 1
    public var musicVolume: Double = 0.35
    public var autoDuck = true
    public var voiceEffect: VoicePreset = .original
    public var voiceoverEffect: VoicePreset = .original
    public var musicMode: MusicMode = .mix
    public var musicFile: String? = nil
    public var musicName: String? = nil
    public var voiceover: VoiceoverTake? = nil
    public init() {}

    enum CodingKeys: String, CodingKey {
        case originalVolume, originalMuted, voiceoverVolume, musicVolume, autoDuck, voiceEffect, voiceoverEffect, musicMode, musicFile, musicName, voiceover
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AudioSettings()
        originalVolume = try c.decodeIfPresent(Double.self, forKey: .originalVolume) ?? d.originalVolume
        originalMuted = try c.decodeIfPresent(Bool.self, forKey: .originalMuted) ?? d.originalMuted
        voiceoverVolume = try c.decodeIfPresent(Double.self, forKey: .voiceoverVolume) ?? d.voiceoverVolume
        musicVolume = try c.decodeIfPresent(Double.self, forKey: .musicVolume) ?? d.musicVolume
        autoDuck = try c.decodeIfPresent(Bool.self, forKey: .autoDuck) ?? d.autoDuck
        voiceEffect = (try? c.decodeIfPresent(VoicePreset.self, forKey: .voiceEffect)) ?? d.voiceEffect
        voiceoverEffect = (try? c.decodeIfPresent(VoicePreset.self, forKey: .voiceoverEffect)) ?? d.voiceoverEffect
        musicMode = (try? c.decodeIfPresent(MusicMode.self, forKey: .musicMode)) ?? d.musicMode
        musicFile = try c.decodeIfPresent(String.self, forKey: .musicFile)
        musicName = try c.decodeIfPresent(String.self, forKey: .musicName)
        voiceover = try? c.decodeIfPresent(VoiceoverTake.self, forKey: .voiceover)
    }

    public var hasVoiceover: Bool { voiceover != nil }
    public var hasMusic: Bool { musicFile != nil }

    /// Saves a new take (replacing any old one). Returns the old file name so the caller can delete it.
    @discardableResult
    public mutating func setVoiceover(_ take: VoiceoverTake) -> String? {
        let old = voiceover?.fileName
        voiceover = take
        return old == take.fileName ? nil : old
    }

    /// Removes the take. Returns its file name so the caller can delete it.
    @discardableResult
    public mutating func removeVoiceover() -> String? {
        let old = voiceover?.fileName
        voiceover = nil
        return old
    }
}

/// Final per-channel volumes (0...1 for AVAudioMix) plus a dB boost for anything above 100%.
public struct MixGains: Equatable, Sendable {
    public var original: Double
    public var voiceover: Double
    public var voiceoverBoostDB: Double
    public var music: Double
    /// Multipliers applied to original / music while the voiceover is talking (1 = no duck).
    public var duckOriginal: Double
    public var duckMusic: Double
}

public enum AudioMixMath {
    public static let originalRange = 0.0...1.0
    public static let voiceoverRange = 0.0...1.5
    public static let musicRange = 0.0...1.0
    public static let duckOriginalFactor = 0.3
    public static let duckMusicFactor = 0.4
    public static let duckRamp = 0.3

    static func clamp(_ v: Double, _ r: ClosedRange<Double>) -> Double { v.isFinite ? min(r.upperBound, max(r.lowerBound, v)) : r.lowerBound }

    public static func gains(_ s: AudioSettings) -> MixGains {
        let hasMusic = s.hasMusic
        var original = s.originalMuted ? 0 : clamp(s.originalVolume, originalRange)
        if hasMusic && s.musicMode == .replace { original = 0 }
        let vo = s.hasVoiceover ? clamp(s.voiceoverVolume, voiceoverRange) : 0
        let music = hasMusic ? clamp(s.musicVolume, musicRange) : 0
        let duck = s.autoDuck && s.hasVoiceover && vo > 0
        return MixGains(original: original, voiceover: min(1, vo), voiceoverBoostDB: boostDB(vo), music: music,
                        duckOriginal: duck ? duckOriginalFactor : 1, duckMusic: duck ? duckMusicFactor : 1)
    }

    /// Extra gain in dB for volumes above 100% (AVAudioMix only goes to 1.0).
    public static func boostDB(_ volume: Double) -> Double {
        volume > 1 ? 20 * log10(volume) : 0
    }
}

/// A piecewise-linear volume curve turned into AVAudioMix ramps.
public struct VolumeRamp: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var from: Double
    public var to: Double
    public init(start: Double, end: Double, from: Double, to: Double) {
        self.start = start; self.end = end; self.from = from; self.to = to
    }
}

public enum VolumeEnvelope {
    /// Duck multiplier at time t: 1 outside the voiceover, factor inside, with smooth ramps at both edges.
    public static func duck(at t: Double, span: TimeSpan?, factor: Double, ramp: Double = AudioMixMath.duckRamp) -> Double {
        guard let span, factor < 1 else { return 1 }
        let inStart = span.start - ramp, outEnd = span.end + ramp
        if t <= inStart || t >= outEnd { return 1 }
        if t < span.start { return 1 - (1 - factor) * (t - inStart) / ramp }
        if t <= span.end { return factor }
        return factor + (1 - factor) * (t - span.end) / ramp
    }

    /// Short dip at each cut so jump cuts never click.
    public static func cutFade(at t: Double, cuts: [Double], fadeOut: Double = 0.025, fadeIn: Double = 0.03) -> Double {
        for c in cuts {
            if t > c - fadeOut && t < c { return (c - t) / fadeOut }
            if t >= c && t < c + fadeIn { return (t - c) / fadeIn }
        }
        return 1
    }

    /// Volume ramps covering 0...duration for base x duck x cut fades (and an optional fade-out at the end).
    public static func ramps(duration: Double, base: Double, duckSpan: TimeSpan?, duckFactor: Double, cuts: [Double] = [],
                             fadeOutEnd: Double = 0) -> [VolumeRamp] {
        guard duration > 0 else { return [] }
        let r = AudioMixMath.duckRamp
        var points: Set<Double> = [0, duration]
        if let s = duckSpan, duckFactor < 1 { for p in [s.start - r, s.start, s.end, s.end + r] { points.insert(p) } }
        for c in cuts { for p in [c - 0.025, c, c + 0.03] { points.insert(p) } }
        if fadeOutEnd > 0 { points.insert(duration - fadeOutEnd) }
        let ts = points.filter { $0 >= 0 && $0 <= duration }.sorted()
        func v(_ t: Double) -> Double {
            var g = base * duck(at: t, span: duckSpan, factor: duckFactor)
            if cuts.contains(where: { abs($0 - t) < 1e-9 }) { g = 0 } else { g *= cutFade(at: t, cuts: cuts) }
            if fadeOutEnd > 0, t > duration - fadeOutEnd { g *= max(0, (duration - t) / fadeOutEnd) }
            return max(0, min(1, g))
        }
        var out: [VolumeRamp] = []
        for i in 0..<(ts.count - 1) where ts[i + 1] - ts[i] > 1e-6 {
            out.append(VolumeRamp(start: ts[i], end: ts[i + 1], from: v(ts[i]), to: v(ts[i + 1])))
        }
        return out
    }
}

/// Recorder screen states (pure, so the flow is testable).
public enum VoiceoverRecorderState: Equatable, Sendable {
    case idle
    case recording(startAt: Double, began: Date)
    case recorded(VoiceoverTake)

    public static func initial(_ take: VoiceoverTake?) -> VoiceoverRecorderState { take.map { .recorded($0) } ?? .idle }

    public var isRecording: Bool { if case .recording = self { return true }; return false }
    public var take: VoiceoverTake? { if case .recorded(let t) = self { return t }; return nil }

    /// Start (or re-record over an existing take).
    public func start(at clipTime: Double, now: Date) -> VoiceoverRecorderState {
        isRecording ? self : .recording(startAt: max(0, clipTime), began: now)
    }

    /// Stop: takes shorter than 0.3 s are thrown away and the old state returns to idle.
    public func stop(fileName: String, now: Date, clipDuration: Double) -> VoiceoverRecorderState {
        guard case .recording(let startAt, let began) = self else { return self }
        let dur = min(now.timeIntervalSince(began), max(0, clipDuration - startAt))
        if dur < 0.3 { return .idle }
        return .recorded(VoiceoverTake(fileName: fileName, duration: dur, startAt: startAt, recorded: now))
    }

    public func cancel(previous: VoiceoverTake?) -> VoiceoverRecorderState { .initial(previous) }
    public func delete() -> VoiceoverRecorderState { .idle }

    /// Seconds shown on the timer.
    public func elapsed(now: Date) -> Double {
        switch self {
        case .idle: return 0
        case .recording(_, let began): return max(0, now.timeIntervalSince(began))
        case .recorded(let t): return t.duration
        }
    }
}

public enum LevelMeter {
    /// AVAudioRecorder average power (dBFS, -160...0) -> 0...1 for the meter bar.
    public static func normalized(_ db: Double, floor: Double = -50) -> Double {
        guard db.isFinite else { return 0 }
        if db <= floor { return 0 }
        if db >= 0 { return 1 }
        return (db - floor) / -floor
    }
}

// MARK: - Per-clip studio options and batch editing

public struct StudioOptions: Codable, Equatable, Sendable {
    public var speed: Double = 1
    public var colorPunch = false
    public var focusA: Double = 0.5
    public var focusB: Double = 0.5
    public var swapSpeakers = false
    public var audio = AudioSettings()
    public init() {}

    enum CodingKeys: String, CodingKey { case speed, colorPunch, focusA, focusB, swapSpeakers, audio }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        colorPunch = try c.decodeIfPresent(Bool.self, forKey: .colorPunch) ?? false
        focusA = try c.decodeIfPresent(Double.self, forKey: .focusA) ?? 0.5
        focusB = try c.decodeIfPresent(Double.self, forKey: .focusB) ?? 0.5
        swapSpeakers = try c.decodeIfPresent(Bool.self, forKey: .swapSpeakers) ?? false
        audio = (try? c.decodeIfPresent(AudioSettings.self, forKey: .audio)) ?? AudioSettings()
    }
}

/// One edit applied to a whole group of clips. nil fields are left alone.
public struct BatchEdit: Equatable, Sendable {
    public var reframe: ReframeMode? = nil
    public var captionsEnabled: Bool? = nil
    public var captionStyle: CaptionStyle? = nil
    public var hookBanner: Bool? = nil
    public var colorPunch: Bool? = nil
    public var trimDeadAir: Bool? = nil
    public var emphasisZoom: Bool? = nil
    public var progressBar: Bool? = nil
    public var speed: Double? = nil
    public var voiceEffect: VoicePreset? = nil
    /// .some(nil) removes music; .some(file) sets it.
    public var music: (file: String, name: String)?? = nil
    public var musicMode: MusicMode? = nil
    public var musicVolume: Double? = nil
    public init() {}

    public static func == (a: BatchEdit, b: BatchEdit) -> Bool {
        a.reframe == b.reframe && a.captionsEnabled == b.captionsEnabled && a.captionStyle == b.captionStyle && a.hookBanner == b.hookBanner
            && a.colorPunch == b.colorPunch && a.trimDeadAir == b.trimDeadAir && a.emphasisZoom == b.emphasisZoom && a.progressBar == b.progressBar
            && a.speed == b.speed && a.voiceEffect == b.voiceEffect && a.musicMode == b.musicMode && a.musicVolume == b.musicVolume
            && a.musicKey == b.musicKey
    }

    var musicKey: String {
        switch music {
        case .none: return "unset"
        case .some(.none): return "remove"
        case .some(.some(let m)): return "set:" + m.file
        }
    }

    public var isEmpty: Bool { self == BatchEdit() }

    public func apply(to plan: ClipPlan) -> ClipPlan {
        var p = plan
        if let v = reframe { p.reframe = v }
        if let v = captionsEnabled { p.captions.enabled = v }
        if let v = captionStyle { p.captions.style = v }
        if let v = hookBanner { p.engagement.hookBanner = v }
        if let v = colorPunch { p.studio.colorPunch = v }
        if let v = trimDeadAir { p.engagement.trimDeadAir = v }
        if let v = emphasisZoom { p.engagement.emphasisZoom = v }
        if let v = progressBar { p.engagement.progressBar = v }
        if let v = speed { p.studio.speed = SpeedControl.clamp(v) }
        if let v = voiceEffect { p.studio.audio.voiceEffect = v }
        if let m = music {
            p.studio.audio.musicFile = m?.file
            p.studio.audio.musicName = m?.name
        }
        if let v = musicMode { p.studio.audio.musicMode = v }
        if let v = musicVolume { p.studio.audio.musicVolume = AudioMixMath.clamp(v, AudioMixMath.musicRange) }
        return p
    }

    /// Applies to every clip whose id is in ids (all others unchanged, order kept).
    public func apply(to plans: [ClipPlan], ids: Set<UUID>) -> [ClipPlan] {
        plans.map { ids.contains($0.id) ? apply(to: $0) : $0 }
    }
}

public enum Selection {
    public static func toggleAll(_ plans: [ClipPlan]) -> [ClipPlan] {
        let allOn = !plans.isEmpty && plans.allSatisfy(\.selected)
        return plans.map { var p = $0; p.selected = !allOn; return p }
    }
    public static func selectedIDs(_ plans: [ClipPlan]) -> Set<UUID> { Set(plans.filter(\.selected).map(\.id)) }
}
