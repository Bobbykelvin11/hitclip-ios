import Foundation

/// One finished-clip recipe: where it is in the source, what it says, and how it's edited.
public struct ClipPlan: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID = UUID()
    public var rank: Int
    public var span: TimeSpan
    public var viralScore: Int
    public var writing: ClipWriting
    public var transcript: String
    public var engagement = EngagementOptions()
    public var captions = CaptionSettings()
    public var reframe: ReframeMode = .track
    /// User caption edits: page index (on the finished timeline) -> new text.
    public var captionEdits: [Int: String] = [:]
    public var selected = true
    /// Where the speaker is, found once during analysis (used by Auto-Reframe).
    public var faceTrack: FaceTrack? = nil
    /// 1.1: speed, colour, 1-on-1 focus, audio studio (voiceover, effects, music, mixer).
    public var studio = StudioOptions()
    /// Found by the AI (best moments) or made by Split into Parts.
    public var origin: ClipOrigin = .ai

    public init(rank: Int, span: TimeSpan, viralScore: Int, writing: ClipWriting, transcript: String) {
        self.rank = rank; self.span = span; self.viralScore = viralScore; self.writing = writing; self.transcript = transcript
    }

    public var postText: String { PostText.compose(writeUp: writing.writeUp, hashtags: writing.hashtags) }

    enum CodingKeys: String, CodingKey {
        case id, rank, span, viralScore, writing, transcript, engagement, captions, reframe, captionEdits, selected, faceTrack, studio, origin
    }

    /// Reads 1.0 projects too (fields added later fall back to their defaults).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        rank = try c.decode(Int.self, forKey: .rank)
        span = try c.decode(TimeSpan.self, forKey: .span)
        viralScore = try c.decodeIfPresent(Int.self, forKey: .viralScore) ?? 50
        writing = try c.decode(ClipWriting.self, forKey: .writing)
        transcript = try c.decodeIfPresent(String.self, forKey: .transcript) ?? ""
        engagement = (try? c.decodeIfPresent(EngagementOptions.self, forKey: .engagement)) ?? EngagementOptions()
        captions = (try? c.decodeIfPresent(CaptionSettings.self, forKey: .captions)) ?? CaptionSettings()
        reframe = (try? c.decodeIfPresent(ReframeMode.self, forKey: .reframe)) ?? .track
        captionEdits = (try? c.decodeIfPresent([Int: String].self, forKey: .captionEdits)) ?? [:]
        selected = try c.decodeIfPresent(Bool.self, forKey: .selected) ?? true
        faceTrack = try? c.decodeIfPresent(FaceTrack.self, forKey: .faceTrack)
        studio = (try? c.decodeIfPresent(StudioOptions.self, forKey: .studio)) ?? StudioOptions()
        origin = (try? c.decodeIfPresent(ClipOrigin.self, forKey: .origin)) ?? .ai
    }

    /// Finished length in seconds for a timeline duration (after the speed change).
    public func finishedDuration(timeline: Double) -> Double { SplitSize.finishedDuration(timelineDuration: timeline, speed: studio.speed) }
}

public enum ClipOrigin: String, Codable, Sendable {
    case ai, split
}

public enum ClipAssembler {
    /// AI picks (in their order) filled in with offline text where a field is missing;
    /// with no AI picks, the offline ranking is used. Returns 1...wanted plans, ranked.
    public static func assemble(candidates: [MomentCandidate], ai: [AIClip], wanted: Int) -> [ClipPlan] {
        let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        var order: [(MomentCandidate, AIClip?)] = []
        for a in ai { if let c = byID[a.id] { order.append((c, a)) } }
        if order.isEmpty { order = candidates.map { ($0, nil) } }
        // AI picked fewer than 3: top up with the next best offline picks.
        if order.count < min(3, candidates.count) {
            for c in candidates where !order.contains(where: { $0.0.id == c.id }) {
                order.append((c, nil))
                if order.count >= min(3, candidates.count) { break }
            }
        }
        var plans: [ClipPlan] = []
        for (i, pair) in order.prefix(max(1, wanted)).enumerated() {
            let (c, a) = pair
            let off = OfflineWriter.writing(for: c)
            let hook = nonEmpty(a?.hook.map { TextTools.cleanLine($0, maxChars: 60) }) ?? off.hook
            let reason = nonEmpty(a?.reason.map { TextTools.cleanLine($0, maxChars: 160) }) ?? off.reason
            let writeUp = nonEmpty(a?.writeup?.trimmingCharacters(in: .whitespacesAndNewlines)) ?? off.writeUp
            let cta = nonEmpty(a?.cta.map { TextTools.cleanLine($0, maxChars: 70) }) ?? off.cta
            let keys = Keywords.top(c.text, max: 4).map { "#" + $0 }
            let tags = Hashtags.normalize(a?.hashtags ?? off.hashtags, keywords: keys, min: 8, max: 15)
            let score = a?.score ?? c.viralScore
            let w = ClipWriting(hook: hook, reason: reason, writeUp: writeUp, cta: cta, hashtags: tags)
            plans.append(ClipPlan(rank: i + 1, span: c.span, viralScore: min(100, max(1, score)), writing: w, transcript: c.text))
        }
        return plans
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }
}

/// A long video and the clips found in it, saved between launches.
public struct HitProject: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID = UUID()
    public var title: String
    /// File name inside the app's Imports folder (the folder moves between installs, so no absolute path).
    public var fileName: String
    public var duration: Double
    public var created: Date
    public var words: [Word]
    public var loudness: LoudnessTrack?
    public var clips: [ClipPlan]
    public var engine: String
    public var notes: [String]

    public init(title: String, fileName: String, duration: Double, created: Date, words: [Word], loudness: LoudnessTrack?,
                clips: [ClipPlan], engine: String, notes: [String]) {
        self.title = title; self.fileName = fileName; self.duration = duration; self.created = created
        self.words = words; self.loudness = loudness; self.clips = clips; self.engine = engine; self.notes = notes
    }
}

public enum ExportNaming {
    /// "HitClip_1_Wait_till_you_hear_20261211-2130.mp4"
    public static func fileName(rank: Int, hook: String, date: Date) -> String {
        let allowed = CharacterSet.alphanumerics
        var base = hook.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
        while base.contains("__") { base = base.replacingOccurrences(of: "__", with: "_") }
        base = String(base.prefix(32)).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "HitClip_\(rank)_\(base.isEmpty ? "Clip" : base)_\(f.string(from: date)).mp4"
    }
}
