import Foundation

/// Everything time-based for rendering one clip, computed once from the plan (shared by preview and export).
public struct ClipTimeline: Equatable, Sendable {
    public var map: TimeMap
    public var duration: Double
    public var pages: [CaptionPage]
    public var zoom: ZoomPlan

    public static func build(plan: ClipPlan, words: [Word], loudness: LoudnessTrack?, deadAir: DeadAirSettings = DeadAirSettings()) -> ClipTimeline {
        let map: TimeMap
        if plan.engagement.trimDeadAir, let loudness, !loudness.db.isEmpty {
            map = DeadAirCutter.keep(plan.span, track: loudness, settings: deadAir)
        } else {
            map = TimeMap(pieces: [plan.span])
        }
        let inside = words.filter { $0.mid >= plan.span.start && $0.mid < plan.span.end }
        let cleaned = CaptionCleaner.clean(inside)
        let mapped = map.mapWords(cleaned)
        var pages = CaptionPager.pages(mapped)
        for (i, text) in plan.captionEdits where i >= 0 && i < pages.count {
            pages[i] = pages[i].replacingText(text)
        }
        pages = pages.filter { !$0.words.isEmpty }
        var zoomTimes: [Double] = []
        if plan.engagement.emphasisZoom, let loudness {
            let peaks = loudness.peaks(in: plan.span).compactMap { map.toOutput($0) }
            zoomTimes = ZoomPlan.pick(peaks: peaks, duration: map.outputDuration)
        }
        return ClipTimeline(map: map, duration: map.outputDuration, pages: pages, zoom: ZoomPlan(times: zoomTimes))
    }

    /// Pages before user edits (for the caption editor list).
    public static func basePages(plan: ClipPlan, words: [Word], loudness: LoudnessTrack?, deadAir: DeadAirSettings = DeadAirSettings()) -> [CaptionPage] {
        var p = plan
        p.captionEdits = [:]
        p.engagement.emphasisZoom = false
        return build(plan: p, words: words, loudness: loudness, deadAir: deadAir).pages
    }
}
