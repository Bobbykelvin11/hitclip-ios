import XCTest
@testable import HitClipCore

final class EditMathTests: XCTestCase {
    // MARK: Dead air

    func testDeadAirCutsLongPausesAndKeepsPads() {
        let track = Fx.track(duration: 30, silences: [TimeSpan(5, 7), TimeSpan(12, 12.5), TimeSpan(20, 21)])
        let map = DeadAirCutter.keep(TimeSpan(0, 30), track: track)
        XCTAssertEqual(map.pieces.count, 3, "two pauses cut, the 0.5 s one is kept")
        XCTAssertEqual(map.pieces[0].end, 5.12, accuracy: 0.06)
        XCTAssertEqual(map.pieces[1].start, 6.88, accuracy: 0.06)
        // Removed: (2 - 0.24) + (1 - 0.24) = 2.52 s
        XCTAssertEqual(map.outputDuration, 30 - 2.52, accuracy: 0.12)
    }

    func testDeadAirLeavesQuietClipAlone() {
        let track = Fx.track(duration: 20, silences: [TimeSpan(1, 15)])
        let map = DeadAirCutter.keep(TimeSpan(0, 20), track: track)
        XCTAssertEqual(map.pieces, [TimeSpan(0, 20)])
    }

    func testDeadAirTrimsLeadingSilenceFully() {
        let track = Fx.track(duration: 20, silences: [TimeSpan(0, 2)])
        let map = DeadAirCutter.keep(TimeSpan(0, 20), track: track)
        XCTAssertEqual(map.pieces.first!.start, 1.88, accuracy: 0.06)
    }

    func testTimeMapRoundTrip() {
        let map = TimeMap(pieces: [TimeSpan(10, 15), TimeSpan(20, 30)])
        XCTAssertEqual(map.outputDuration, 15)
        XCTAssertEqual(map.toOutput(12)!, 2, accuracy: 1e-9)
        XCTAssertNil(map.toOutput(17))
        XCTAssertEqual(map.toOutput(25)!, 10, accuracy: 1e-9)
        XCTAssertEqual(map.toSource(2), 12, accuracy: 1e-9)
        XCTAssertEqual(map.toSource(7), 22, accuracy: 1e-9)
        XCTAssertEqual(map.toSource(99), 30)
        XCTAssertEqual(map.cutPoints, [5])
    }

    func testWordsMappedThroughCuts() {
        let map = TimeMap(pieces: [TimeSpan(0, 2), TimeSpan(4, 6)])
        let words = [Word(text: "a", start: 0.5, duration: 0.4), Word(text: "gone", start: 2.8, duration: 0.4),
                     Word(text: "b", start: 4.2, duration: 0.4)]
        let m = map.mapWords(words)
        XCTAssertEqual(m.map(\.text), ["a", "b"])
        XCTAssertEqual(m[1].start, 2.2, accuracy: 1e-9)
    }

    // MARK: 9:16 crop

    func testLandscapeCropIsFullHeight916() {
        let r = CropMath.crop916(sourceWidth: 1920, sourceHeight: 1080, centerX: 0.5)
        XCTAssertEqual(r.height, 1080)
        XCTAssertEqual(r.width, 607.5, accuracy: 1e-9)
        XCTAssertEqual(r.midX, 960, accuracy: 1e-9)
        XCTAssertEqual(r.width / r.height, 9.0 / 16.0, accuracy: 1e-9)
    }

    func testCropClampsAtEdges() {
        let left = CropMath.crop916(sourceWidth: 1920, sourceHeight: 1080, centerX: 0.0)
        XCTAssertEqual(left.x, 0)
        let right = CropMath.crop916(sourceWidth: 1920, sourceHeight: 1080, centerX: 1.0)
        XCTAssertEqual(right.maxX, 1920, accuracy: 1e-9)
    }

    func testZoomedCropStaysInsideAndCentered() {
        let r = CropMath.crop916(sourceWidth: 1920, sourceHeight: 1080, centerX: 0.3, centerY: 0.4, zoom: 1.12)
        XCTAssertEqual(r.height, 1080 / 1.12, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(r.y, 0)
        XCTAssertLessThanOrEqual(r.maxY, 1080 + 1e-9)
        XCTAssertEqual(r.midX, 576, accuracy: 1e-6)
    }

    func testPortraitSourceAlreadyVertical() {
        let r = CropMath.crop916(sourceWidth: 1080, sourceHeight: 1920, centerX: 0.5)
        XCTAssertEqual(r, PixelRect(x: 0, y: 0, width: 1080, height: 1920))
        let sq = CropMath.crop916(sourceWidth: 1080, sourceHeight: 1080, centerX: 0.5)
        XCTAssertEqual(sq.height, 1080)
        XCTAssertEqual(sq.width, 607.5, accuracy: 1e-9)
    }

    func testFitAndFill() {
        let fit = CropMath.aspectFit(width: 1920, height: 1080, into: 1080, 1920)
        XCTAssertEqual(fit.width, 1080, accuracy: 1e-9)
        XCTAssertEqual(fit.height, 607.5, accuracy: 1e-9)
        XCTAssertEqual(fit.midY, 960, accuracy: 1e-9)
        let fill = CropMath.aspectFill(width: 1920, height: 1080, into: 1080, 1920)
        XCTAssertEqual(fill.height, 1920, accuracy: 1e-9)
        XCTAssertEqual(fill.midX, 540, accuracy: 1e-9)
    }

    func testRenderSizes() {
        XCTAssertTrue(CropMath.renderSize(mode: .track, sourceWidth: 1920, sourceHeight: 1080) == (1080, 1920))
        let o = CropMath.renderSize(mode: .original, sourceWidth: 3840, sourceHeight: 2160)
        XCTAssertEqual(o.width, 1920)
        XCTAssertEqual(o.height, 1080)
    }

    func testFaceTrackSmoothsJitterAndFillsGaps() {
        var s: [FaceTrack.Sample] = []
        for i in 0..<20 {
            let jitter = i % 2 == 0 ? 0.02 : -0.02
            s.append(.init(time: Double(i) * 0.5, x: 0.6 + jitter, y: 0.4, found: i != 7))
        }
        s[12].x = 0.95   // one bad detection
        let sm = FaceTrack(samples: s).smoothed()
        for p in sm.samples.dropFirst(2) {
            XCTAssertEqual(p.x, 0.6, accuracy: 0.05, "jitter and the one-off jump are ignored")
        }
        XCTAssertEqual(sm.center(at: 1.25).x, sm.samples[2].x + (sm.samples[3].x - sm.samples[2].x) * 0.5, accuracy: 1e-9)
    }

    func testFaceTrackFollowsRealMove() {
        var s: [FaceTrack.Sample] = []
        for i in 0..<30 { s.append(.init(time: Double(i) * 0.5, x: i < 10 ? 0.3 : 0.7, y: 0.4, found: true)) }
        let sm = FaceTrack(samples: s).smoothed()
        XCTAssertEqual(sm.samples.last!.x, 0.7, accuracy: 0.01)
        XCTAssertGreaterThan(sm.samples[11].x, 0.3)
        XCTAssertLessThan(sm.samples[11].x, 0.7, "glides rather than jumps")
    }

    func testZoomPlanSmoothPunchIn() {
        let z = ZoomPlan(times: [5])
        XCTAssertEqual(z.zoom(at: 0), 1)
        XCTAssertEqual(z.zoom(at: 5), 1.12, accuracy: 1e-9)
        XCTAssertEqual(z.zoom(at: 6), 1.12, accuracy: 1e-9)
        let mid = z.zoom(at: 5 - ZoomPlan.rampIn / 2)
        XCTAssertGreaterThan(mid, 1.0)
        XCTAssertLessThan(mid, 1.12)
        XCTAssertEqual(z.zoom(at: 5 + ZoomPlan.hold + ZoomPlan.rampOut + 0.01), 1)
        var prev = 1.0
        for k in 0..<20 {   // never jumps more than a little per frame at 30 fps
            let v = z.zoom(at: 5 - ZoomPlan.rampIn + Double(k) / 30)
            XCTAssertLessThan(abs(v - prev), 0.02)
            prev = v
        }
    }

    func testZoomPickRespectsGapAndBudget() {
        let t = ZoomPlan.pick(peaks: [10, 11, 20, 3, 25, 29.5], duration: 30)
        XCTAssertEqual(t, [3, 10, 20, 25])
        XCTAssertEqual(ZoomPlan.pick(peaks: [2, 8], duration: 10), [2])
    }

    // MARK: Captions

    func testCaptionPagesAndActiveWord() {
        let words = Fx.words(["one two three four five.", "six seven"], wordDur: 0.3, gap: 0.05, pause: 1.0)
        let pages = CaptionPager.pages(words)
        XCTAssertEqual(pages.map(\.text), ["one two three", "four five.", "six seven"])
        XCTAssertEqual(pages[0].end, pages[1].start, accuracy: 1e-9, "a page stays until the next one")
        XCTAssertEqual(pages[0].activeIndex(at: words[1].start + 0.01), 1)
        XCTAssertNil(pages[0].activeIndex(at: -1))
        XCTAssertEqual(CaptionPager.page(at: words[3].start + 0.1, in: pages), 1)
        XCTAssertNil(CaptionPager.page(at: pages[1].end + 0.05, in: pages), "nothing during the pause")
    }

    func testCaptionEditSpreadsWords() {
        let p = CaptionPage(words: [Word(text: "helo", start: 1, duration: 0.5), Word(text: "wrld", start: 1.5, duration: 0.5)], end: 2)
        let e = p.replacingText("Hello big world")
        XCTAssertEqual(e.words.map(\.text), ["Hello", "big", "world"])
        XCTAssertEqual(e.start, 1)
        XCTAssertEqual(e.end, 2)
        XCTAssertEqual(e.words[1].start, 1 + 1.0 / 3, accuracy: 1e-9)
    }

    func testOverlayTiming() {
        XCTAssertEqual(OverlayTiming.hookAlpha(1.5), 1)
        XCTAssertEqual(OverlayTiming.hookAlpha(3.5), 0)
        XCTAssertEqual(OverlayTiming.promptAlpha(26, clipDuration: 30), 0)
        XCTAssertEqual(OverlayTiming.promptAlpha(28, clipDuration: 30), 1)
        XCTAssertEqual(OverlayTiming.progress(15, duration: 30), 0.5)
    }

    func testClipTimelineAppliesCutsCaptionsAndEdits() {
        let words = Fx.words(["Hello there friend.", "This is a test of the clip."], start: 0.2, pause: 2.0)
        let duration = words.last!.end + 1
        let quietStart = words[2].end + 0.1
        let track = Fx.track(duration: duration, silences: [TimeSpan(quietStart, quietStart + 1.8)])
        var plan = ClipPlan(rank: 1, span: TimeSpan(0, duration), viralScore: 50,
                            writing: ClipWriting(hook: "h", reason: "r", writeUp: "w", cta: "c", hashtags: []), transcript: "")
        let tl = ClipTimeline.build(plan: plan, words: words, loudness: track)
        XCTAssertEqual(tl.map.pieces.count, 2)
        XCTAssertLessThan(tl.duration, duration - 1.4)
        XCTAssertEqual(tl.pages.first?.text, "Hello there friend.")
        plan.captionEdits = [0: "Hi there, friend!"]
        plan.engagement.trimDeadAir = false
        let tl2 = ClipTimeline.build(plan: plan, words: words, loudness: track)
        XCTAssertEqual(tl2.duration, duration, accuracy: 1e-9)
        XCTAssertEqual(tl2.pages.first?.text, "Hi there, friend!")
    }
}
