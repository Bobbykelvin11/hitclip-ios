import XCTest
@testable import HitClipCore

final class AudioMomentTests: XCTestCase {
    func testMeterMeasuresSineLoudness() {
        let meter = LoudnessMeter(sampleRate: 16_000, window: 0.05)
        var samples = [Float](repeating: 0, count: 16_000)
        for i in 0..<samples.count { samples[i] = 0.5 * Float(sin(Double(i) * 2 * .pi * 440 / 16_000)) }
        meter.append(Array(samples[0..<7000]))
        meter.append(Array(samples[7000...]))
        meter.append([Float](repeating: 0, count: 8000))
        let t = meter.finish()
        XCTAssertEqual(t.db.count, 30)
        // RMS of a 0.5 sine = 0.3536 -> -9.03 dBFS
        XCTAssertEqual(t.db[5], -9.03, accuracy: 0.1)
        XCTAssertEqual(t.db[25], LoudnessTrack.floor)
    }

    func testSilenceDetection() {
        let t = Fx.track(duration: 10, silences: [TimeSpan(2, 2.4), TimeSpan(5, 6.5)])
        let s = t.silences(in: TimeSpan(0, 10), threshold: -38, minDuration: 0.65)
        XCTAssertEqual(s.count, 1, "the 0.4 s pause is too short to count")
        XCTAssertEqual(s[0].start, 5, accuracy: 0.051)
        XCTAssertEqual(s[0].end, 6.5, accuracy: 0.051)
    }

    func testExcitementAndPeaks() {
        let t = Fx.track(duration: 30, loud: [TimeSpan(10, 11), TimeSpan(20, 21)])
        XCTAssertEqual(t.speechLevel, -20)
        XCTAssertGreaterThan(t.excitement(in: TimeSpan(9, 12)), 0.25)
        XCTAssertEqual(t.excitement(in: TimeSpan(0, 5)), 0)
        let p = t.peaks(in: TimeSpan(0, 30))
        XCTAssertEqual(p.count, 2)
        XCTAssertTrue(p.contains { abs($0 - 10.5) < 0.5 })
        XCTAssertTrue(p.contains { abs($0 - 20.5) < 0.5 })
    }

    func testHookAndPaceSignals() {
        XCTAssertGreaterThan(MomentFinder.hookStrength("Why does nobody talk about this?"),
                             MomentFinder.hookStrength("So we went to the store and then we came back home and"))
        XCTAssertEqual(MomentFinder.pace(words: 90, duration: 30), 1)
        XCTAssertLessThan(MomentFinder.pace(words: 15, duration: 30), 0.5)
        XCTAssertEqual(ViralScore.from(0), 1)
        XCTAssertEqual(ViralScore.from(1), 100)
        XCTAssertEqual(ViralScore.from(0.5), 51)
    }

    func testFindsCleanNonOverlappingClipsOnSentenceEdges() {
        var sentences: [String] = []
        for i in 0..<60 {
            if i == 20 { sentences.append("Why does nobody tell you the secret about money?") }
            else { sentences.append("This is a normal sentence number \(i) about the topic here.") }
        }
        let words = Fx.words(sentences)
        let duration = words.last!.end + 1
        // Loud, exciting stretch around the hook sentence.
        let hookStart = words.first(where: { $0.text == "Why" })!.start
        let track = Fx.track(duration: duration, loud: [TimeSpan(hookStart, hookStart + 8)])
        let clips = MomentFinder.find(words: words, track: track, duration: duration)
        XCTAssertGreaterThanOrEqual(clips.count, 3)
        XCTAssertLessThanOrEqual(clips.count, 8)
        for c in clips {
            XCTAssertGreaterThanOrEqual(c.span.duration, 14.5)
            XCTAssertLessThanOrEqual(c.span.duration, 61)
            XCTAssertTrue(c.complete)
        }
        for i in 0..<clips.count { for j in (i + 1)..<clips.count {
            XCTAssertLessThanOrEqual(clips[i].span.overlap(clips[j].span), 0.2 * min(clips[i].span.duration, clips[j].span.duration))
        } }
        XCTAssertEqual(clips.map(\.score), clips.map(\.score).sorted(by: >), "ranked best first")
        XCTAssertTrue(clips[0].text.hasPrefix("Why does nobody"), "the hook + loud moment wins")
        // Starts just before the first word and never cuts into the previous sentence.
        XCTAssertLessThanOrEqual(clips[0].span.start, hookStart)
        XCTAssertGreaterThan(clips[0].span.start, hookStart - 0.25)
    }

    func testMusicOnlyVideoUsesLoudness() {
        let track = Fx.track(duration: 180, silences: [TimeSpan(29.8, 30.4)], loud: [TimeSpan(100, 125)])
        let clips = MomentFinder.find(words: [], track: track, duration: 180)
        XCTAssertGreaterThanOrEqual(clips.count, 1)
        XCTAssertGreaterThan(clips[0].span.overlap(TimeSpan(100, 125)), 15)
    }

    func testClipCountScalesWithLength() {
        let s = MomentSettings()
        XCTAssertEqual(MomentFinder.maxClipsFor(duration: 120, settings: s), 3)
        XCTAssertEqual(MomentFinder.maxClipsFor(duration: 600, settings: s), 5)
        XCTAssertEqual(MomentFinder.maxClipsFor(duration: 3600, settings: s), 8)
    }
}
