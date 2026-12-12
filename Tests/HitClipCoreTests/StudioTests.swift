import XCTest
@testable import HitClipCore

final class StudioTests: XCTestCase {
    func plan(_ rank: Int = 1, _ s: Double = 0, _ e: Double = 30) -> ClipPlan {
        ClipPlan(rank: rank, span: TimeSpan(s, e), viralScore: 70,
                 writing: ClipWriting(hook: "Hook", reason: "r", writeUp: "w", cta: "c", hashtags: ["#a"]), transcript: "t")
    }

    // MARK: Split sizes

    func testEstimatedSizeUsesDurationRatio() {
        // 600 MB over 10 minutes -> 30 s clip is 30 MB
        let mb = SplitSize.estimatedMB(sourceBytes: 600_000_000, sourceDuration: 600, clipDuration: 30)
        XCTAssertEqual(mb, 30, accuracy: 0.001)
        XCTAssertEqual(SplitSize.bitrate(sourceBytes: 600_000_000, sourceDuration: 600), 8_000_000, accuracy: 0.1)
    }

    func testEstimatedSizeEdgeCases() {
        XCTAssertEqual(SplitSize.estimatedBytes(sourceBytes: 0, sourceDuration: 100, clipDuration: 10), 0)
        XCTAssertEqual(SplitSize.estimatedBytes(sourceBytes: 1000, sourceDuration: 0, clipDuration: 10), 0)
        XCTAssertEqual(SplitSize.estimatedBytes(sourceBytes: 1000, sourceDuration: 10, clipDuration: 50), 1000, "never more than the source")
        XCTAssertEqual(SplitSize.label(bytes: 0), "—")
        XCTAssertEqual(SplitSize.label(bytes: 850_000), "≈ 850 KB")
        XCTAssertEqual(SplitSize.label(bytes: 12_440_000), "≈ 12.4 MB")
        XCTAssertEqual(SplitSize.label(bytes: 250_000_000), "≈ 250 MB")
    }

    func testFinishedDurationFollowsSpeedAndSizeShrinks() {
        var p = plan()
        XCTAssertEqual(p.finishedDuration(timeline: 30), 30, accuracy: 1e-9)
        p.studio.speed = 2
        XCTAssertEqual(p.finishedDuration(timeline: 30), 15, accuracy: 1e-9)
        p.studio.speed = 0.5
        XCTAssertEqual(p.finishedDuration(timeline: 30), 60, accuracy: 1e-9)
        p.studio.speed = 9
        XCTAssertEqual(p.finishedDuration(timeline: 30), 15, accuracy: 1e-9, "speed is clamped to 2x")
        let fast = SplitSize.estimatedBytes(sourceBytes: 100_000_000, sourceDuration: 100, clipDuration: p.finishedDuration(timeline: 30))
        XCTAssertEqual(fast, 15_000_000)
    }

    func testTimecodes() {
        XCTAssertEqual(Timecode.string(0), "00:00.000")
        XCTAssertEqual(Timecode.string(62.45), "01:02.450")
        XCTAssertEqual(Timecode.string(3723.5), "01:02:03.500")
    }

    // MARK: Group clipping

    func testSplitByParts() {
        let s = SplitPlanner.byParts(duration: 100, parts: 4)
        XCTAssertEqual(s.count, 4)
        XCTAssertEqual(s[1], TimeSpan(25, 50))
        XCTAssertEqual(s.last!.end, 100)
        XCTAssertEqual(SplitPlanner.byParts(duration: 10, parts: 0).count, 1)
    }

    func testSplitByIntervalMergesTinyTail() {
        let s = SplitPlanner.byInterval(duration: 61.5, interval: 15)
        XCTAssertEqual(s.count, 4, "the 1.5 s tail is not a part of its own")
        XCTAssertEqual(s.last!, TimeSpan(45, 61.5))
        let t = SplitPlanner.byInterval(duration: 70, interval: 30)
        XCTAssertEqual(t, [TimeSpan(0, 30), TimeSpan(30, 60), TimeSpan(60, 70)])
        XCTAssertEqual(SplitPlanner.spans(mode: .parts, value: 3, duration: 90).count, 3)
    }

    func testSplitPlansAreRankedWithText() {
        let words = [Word(text: "Money", start: 1, duration: 0.4), Word(text: "talks", start: 1.5, duration: 0.3), Word(text: "later", start: 12, duration: 0.3)]
        let plans = SplitPlanner.plans(spans: SplitPlanner.byParts(duration: 20, parts: 2), words: words)
        XCTAssertEqual(plans.map(\.rank), [1, 2])
        XCTAssertTrue(plans[0].transcript.contains("Money talks"))
        XCTAssertEqual(plans[1].transcript, "later")
        XCTAssertEqual(plans[0].origin, .split)
        XCTAssertTrue(plans[0].writing.hook.hasPrefix("Part 1"))
        XCTAssertGreaterThanOrEqual(plans[0].writing.hashtags.count, 8)
        XCTAssertEqual(plans[0].writing.cta, "Follow for part 2!")
    }

    // MARK: 1-on-1 split screen

    func testDualSplitPanelsStackToFullFrame() {
        let l = DualSplitLayout.make(sourceWidth: 1920, sourceHeight: 1080, dividerHeight: 6)
        XCTAssertEqual(l.topPanel.height + l.divider.height + l.bottomPanel.height, 1920, accuracy: 1e-9)
        XCTAssertEqual(l.topPanel.y, 0)
        XCTAssertEqual(l.bottomPanel.maxY, 1920, accuracy: 1e-9)
        XCTAssertEqual(l.divider.y, l.topPanel.maxY, accuracy: 1e-9)
        XCTAssertEqual(l.topPanel.width, 1080)
    }

    func testDualSplitCropsMatchPanelShapeAndStayInHalves() {
        let l = DualSplitLayout.make(sourceWidth: 1920, sourceHeight: 1080)
        let aspect = l.topPanel.width / l.topPanel.height
        XCTAssertEqual(l.topCrop.width / l.topCrop.height, aspect, accuracy: 1e-6)
        XCTAssertEqual(l.bottomCrop.width / l.bottomCrop.height, l.bottomPanel.width / l.bottomPanel.height, accuracy: 1e-6)
        // Speaker A comes from the left half, speaker B from the right half
        XCTAssertGreaterThanOrEqual(l.topCrop.x, 0)
        XCTAssertLessThanOrEqual(l.topCrop.maxX, 960 + 1e-9)
        XCTAssertGreaterThanOrEqual(l.bottomCrop.x, 960 - 1e-9)
        XCTAssertLessThanOrEqual(l.bottomCrop.maxX, 1920 + 1e-9)
        XCTAssertGreaterThanOrEqual(l.topCrop.y, 0)
        XCTAssertLessThanOrEqual(l.topCrop.maxY, 1080 + 1e-9)
        XCTAssertEqual(l.topCrop.width, 960, accuracy: 1e-6, "a 960x1080 half is narrower than the panel, so the full width is used")
    }

    func testDualSplitFocusAndClamp() {
        let left = DualSplitLayout.make(sourceWidth: 3840, sourceHeight: 1080, focusA: 0, focusB: 1)
        XCTAssertEqual(left.topCrop.x, 0, accuracy: 1e-9)
        XCTAssertEqual(left.bottomCrop.maxX, 3840, accuracy: 1e-6)
        let mid = DualSplitLayout.make(sourceWidth: 3840, sourceHeight: 1080, focusA: 0.5, focusB: 0.5)
        XCTAssertEqual(mid.topCrop.midX, 960, accuracy: 1e-6)
        XCTAssertEqual(mid.bottomCrop.midX, 2880, accuracy: 1e-6)
        XCTAssertEqual(mid.topCrop.height, 1080, accuracy: 1e-6, "wide halves use the full height")
    }

    func testDualSplitSwapAndZoom() {
        let a = DualSplitLayout.make(sourceWidth: 1920, sourceHeight: 1080)
        let s = DualSplitLayout.make(sourceWidth: 1920, sourceHeight: 1080, swap: true)
        XCTAssertEqual(a.topCrop, s.bottomCrop)
        XCTAssertEqual(a.bottomCrop, s.topCrop)
        let z = DualSplitLayout.make(sourceWidth: 1920, sourceHeight: 1080, zoom: 1.12)
        XCTAssertLessThan(z.topCrop.width, a.topCrop.width)
        XCTAssertEqual(z.topCrop.width * 1.12, a.topCrop.width, accuracy: 1e-6)
    }

    func testSplitScreenRendersVertical() {
        XCTAssertTrue(CropMath.renderSize(mode: .splitScreen, sourceWidth: 1920, sourceHeight: 1080) == (1080, 1920))
        XCTAssertTrue(ReframeMode.allCases.contains(.splitScreen))
        XCTAssertFalse(ReframeMode.original.isVertical)
    }

    // MARK: Batch apply

    func testBatchApplyOnlyTouchesSelected() {
        var a = plan(1), b = plan(2), c = plan(3)
        b.selected = false
        a.captions.enabled = false
        let e: BatchEdit = {
            var e = BatchEdit()
            e.reframe = .splitScreen
            e.captionsEnabled = true
            e.colorPunch = true
            e.trimDeadAir = false
            e.voiceEffect = .studioClarity
            e.speed = 1.25
            e.music = .some((file: "beat.m4a", name: "Beat"))
            e.musicMode = .replace
            return e
        }()
        let out = e.apply(to: [a, b, c], ids: Selection.selectedIDs([a, b, c]))
        XCTAssertEqual(out.map(\.rank), [1, 2, 3])
        XCTAssertEqual(out[0].reframe, .splitScreen)
        XCTAssertTrue(out[0].captions.enabled)
        XCTAssertTrue(out[0].studio.colorPunch)
        XCTAssertFalse(out[0].engagement.trimDeadAir)
        XCTAssertEqual(out[0].studio.audio.voiceEffect, .studioClarity)
        XCTAssertEqual(out[0].studio.speed, 1.25)
        XCTAssertEqual(out[0].studio.audio.musicFile, "beat.m4a")
        XCTAssertEqual(out[0].studio.audio.musicMode, .replace)
        XCTAssertEqual(out[2].reframe, .splitScreen)
        XCTAssertEqual(out[1], b, "unselected clip unchanged")
    }

    func testBatchLeavesUnsetFieldsAndCanRemoveMusic() {
        var a = plan()
        a.studio.audio.musicFile = "x.mp3"
        a.engagement.hookBanner = false
        var e = BatchEdit()
        XCTAssertTrue(e.isEmpty)
        e.music = .some(nil)
        XCTAssertFalse(e.isEmpty)
        let out = e.apply(to: a)
        XCTAssertNil(out.studio.audio.musicFile)
        XCTAssertFalse(out.engagement.hookBanner, "not part of the batch")
        XCTAssertEqual(out.reframe, a.reframe)
    }

    func testSelectAllToggles() {
        var a = plan(1), b = plan(2)
        b.selected = false
        let on = Selection.toggleAll([a, b])
        XCTAssertTrue(on.allSatisfy(\.selected))
        let off = Selection.toggleAll(on)
        XCTAssertTrue(off.allSatisfy { !$0.selected })
        a.selected = true
        XCTAssertEqual(Selection.selectedIDs([a, b]), [a.id])
    }

    // MARK: Mixer and auto-duck

    func testMixerDefaultsAndMute() {
        var s = AudioSettings()
        var g = AudioMixMath.gains(s)
        XCTAssertEqual(g.original, 1)
        XCTAssertEqual(g.voiceover, 0, "no take, no voiceover")
        XCTAssertEqual(g.music, 0, "no music file")
        XCTAssertEqual(g.duckOriginal, 1)
        s.originalMuted = true
        g = AudioMixMath.gains(s)
        XCTAssertEqual(g.original, 0)
    }

    func testMixerReplaceAndClamp() {
        var s = AudioSettings()
        s.musicFile = "m.mp3"
        s.musicVolume = 3
        s.originalVolume = -1
        var g = AudioMixMath.gains(s)
        XCTAssertEqual(g.music, 1)
        XCTAssertEqual(g.original, 0)
        s.originalVolume = 0.8
        s.musicMode = .replace
        g = AudioMixMath.gains(s)
        XCTAssertEqual(g.original, 0, "replace mode silences the original")
        s.musicMode = .mix
        g = AudioMixMath.gains(s)
        XCTAssertEqual(g.original, 0.8)
    }

    func testVoiceoverBoostAndAutoDuck() {
        var s = AudioSettings()
        s.musicFile = "m.mp3"
        s.voiceover = VoiceoverTake(fileName: "v.m4a", duration: 5, startAt: 2, recorded: Date())
        s.voiceoverVolume = 1.5
        var g = AudioMixMath.gains(s)
        XCTAssertEqual(g.voiceover, 1)
        XCTAssertEqual(g.voiceoverBoostDB, 20 * log10(1.5), accuracy: 1e-9)
        XCTAssertEqual(g.duckOriginal, AudioMixMath.duckOriginalFactor)
        XCTAssertEqual(g.duckMusic, AudioMixMath.duckMusicFactor)
        s.voiceoverVolume = 2
        XCTAssertEqual(AudioMixMath.gains(s).voiceoverBoostDB, 20 * log10(1.5), accuracy: 1e-9, "capped at 150%")
        s.autoDuck = false
        g = AudioMixMath.gains(s)
        XCTAssertEqual(g.duckOriginal, 1)
        XCTAssertEqual(AudioMixMath.boostDB(0.7), 0)
    }

    func testDuckEnvelope() {
        let span = TimeSpan(5, 10)
        XCTAssertEqual(VolumeEnvelope.duck(at: 2, span: span, factor: 0.3), 1)
        XCTAssertEqual(VolumeEnvelope.duck(at: 7, span: span, factor: 0.3), 0.3)
        XCTAssertEqual(VolumeEnvelope.duck(at: 4.85, span: span, factor: 0.3), 0.65, accuracy: 1e-9)
        XCTAssertEqual(VolumeEnvelope.duck(at: 10.15, span: span, factor: 0.3), 0.65, accuracy: 1e-9)
        XCTAssertEqual(VolumeEnvelope.duck(at: 7, span: nil, factor: 0.3), 1)
    }

    func testRampsAreContinuousAndCoverClip() {
        let r = VolumeEnvelope.ramps(duration: 20, base: 0.8, duckSpan: TimeSpan(5, 10), duckFactor: 0.3, cuts: [15], fadeOutEnd: 1)
        XCTAssertEqual(r.first!.start, 0)
        XCTAssertEqual(r.last!.end, 20, accuracy: 1e-9)
        for i in 1..<r.count {
            XCTAssertEqual(r[i].start, r[i - 1].end, accuracy: 1e-9)
            XCTAssertEqual(r[i].from, r[i - 1].to, accuracy: 1e-9)
        }
        XCTAssertEqual(r.first!.from, 0.8, accuracy: 1e-9)
        XCTAssertTrue(r.contains { abs($0.start - 5) < 1e-9 && abs($0.from - 0.24) < 1e-9 }, "ducked to 0.8 x 0.3")
        XCTAssertTrue(r.contains { abs($0.end - 15) < 1e-9 && $0.to == 0 }, "silent at the cut")
        XCTAssertEqual(r.last!.to, 0, accuracy: 1e-9, "fades out at the end")
        XCTAssertTrue(r.allSatisfy { $0.from >= 0 && $0.from <= 1 && $0.to >= 0 && $0.to <= 1 })
    }

    // MARK: Voice presets

    func testVoicePresetParameters() {
        XCTAssertTrue(VoicePreset.original.params.isNeutral)
        XCTAssertLessThan(VoicePreset.deepVoice.params.pitchCents, 0)
        XCTAssertGreaterThan(VoicePreset.highPitch.params.pitchCents, 0)
        let radio = VoicePreset.radioLoFi.params
        XCTAssertTrue(radio.bands.contains { $0.kind == .highPass && $0.frequency >= 300 })
        XCTAssertTrue(radio.bands.contains { $0.kind == .lowPass && $0.frequency <= 4000 })
        XCTAssertTrue(VoicePreset.studioClarity.params.bands.contains { $0.kind == .parametric && $0.gain > 0 && $0.frequency > 2000 })
        XCTAssertTrue(VoicePreset.podcastWarm.params.bands.contains { $0.kind == .lowShelf && $0.gain > 0 })
        for p in VoicePreset.allCases {
            XCTAssertLessThanOrEqual(abs(p.params.pitchCents), 2400)
            XCTAssertLessThanOrEqual(p.params.bands.count, 8)
            XCTAssertFalse(p.label.isEmpty)
        }
        XCTAssertEqual(VoicePreset.allCases.count, 6)
    }

    // MARK: Optional voiceover

    func testVoiceoverRecorderFlow() {
        let t0 = Date(timeIntervalSince1970: 1000)
        var s = VoiceoverRecorderState.initial(nil)
        XCTAssertEqual(s, .idle)
        s = s.start(at: 3, now: t0)
        XCTAssertTrue(s.isRecording)
        XCTAssertEqual(s.elapsed(now: t0.addingTimeInterval(2)), 2, accuracy: 1e-9)
        s = s.stop(fileName: "a.m4a", now: t0.addingTimeInterval(4), clipDuration: 30)
        XCTAssertEqual(s.take?.duration ?? 0, 4, accuracy: 1e-9)
        XCTAssertEqual(s.take?.startAt, 3)
        XCTAssertEqual(s.delete(), .idle)
    }

    func testVoiceoverTooShortAndClippedToClip() {
        let t0 = Date(timeIntervalSince1970: 0)
        let short = VoiceoverRecorderState.idle.start(at: 0, now: t0).stop(fileName: "x", now: t0.addingTimeInterval(0.1), clipDuration: 10)
        XCTAssertEqual(short, .idle)
        let long = VoiceoverRecorderState.idle.start(at: 8, now: t0).stop(fileName: "x", now: t0.addingTimeInterval(9), clipDuration: 10)
        XCTAssertEqual(long.take?.duration ?? 0, 2, accuracy: 1e-9, "never longer than what's left of the clip")
        let take = VoiceoverTake(fileName: "x", duration: 5, startAt: 8, recorded: t0)
        XCTAssertEqual(take.span(clipDuration: 10), TimeSpan(8, 10))
        XCTAssertNil(take.span(clipDuration: 7))
    }

    func testVoiceoverIsOptionalAndReplaceable() {
        var a = AudioSettings()
        XCTAssertFalse(a.hasVoiceover)
        XCTAssertNil(a.removeVoiceover(), "nothing to delete when skipped")
        let t1 = VoiceoverTake(fileName: "one.m4a", duration: 3, startAt: 0, recorded: Date())
        XCTAssertNil(a.setVoiceover(t1))
        let t2 = VoiceoverTake(fileName: "two.m4a", duration: 4, startAt: 1, recorded: Date())
        XCTAssertEqual(a.setVoiceover(t2), "one.m4a", "re-record returns the old file to delete")
        XCTAssertEqual(a.voiceover?.fileName, "two.m4a")
        XCTAssertEqual(a.removeVoiceover(), "two.m4a")
        XCTAssertFalse(a.hasVoiceover)
        // Cancelling a re-record keeps the old take
        let rec = VoiceoverRecorderState.recorded(t1).start(at: 0, now: Date())
        XCTAssertEqual(rec.cancel(previous: t1), .recorded(t1))
    }

    func testLevelMeter() {
        XCTAssertEqual(LevelMeter.normalized(-160), 0)
        XCTAssertEqual(LevelMeter.normalized(0), 1)
        XCTAssertEqual(LevelMeter.normalized(-25), 0.5, accuracy: 1e-9)
        XCTAssertEqual(LevelMeter.normalized(.nan), 0)
    }

    // MARK: Speed, colour, persistence

    func testSpeed() {
        XCTAssertEqual(SpeedControl.clamp(0.1), 0.5)
        XCTAssertEqual(SpeedControl.clamp(.infinity), 1)
        XCTAssertEqual(SpeedControl.timelineTime(4, speed: 1.5), 6)
        XCTAssertEqual(SpeedControl.label(1.25), "1.25x")
        XCTAssertEqual(SpeedControl.label(2), "2x")
        XCTAssertEqual(SpeedControl.label(0.5), "0.5x")
    }

    func testColorPunchIsSubtle() {
        let p = ColorPunch.pro
        XCTAssertGreaterThan(p.contrast, 1); XCTAssertLessThan(p.contrast, 1.2)
        XCTAssertGreaterThan(p.vibrance, 0); XCTAssertLessThan(p.vibrance, 0.5)
        XCTAssertLessThan(abs(p.brightness), 0.05)
    }

    func testOldProjectsStillDecode() throws {
        // A 1.0 clip has no "studio"/"origin" keys.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plan())) as! [String: Any]
        json.removeValue(forKey: "studio")
        json.removeValue(forKey: "origin")
        let data = try JSONSerialization.data(withJSONObject: json)
        let p = try JSONDecoder().decode(ClipPlan.self, from: data)
        XCTAssertEqual(p.studio, StudioOptions())
        XCTAssertEqual(p.origin, .ai)
    }

    func testStudioRoundTripsWithVoiceoverAndMusic() throws {
        var p = plan()
        p.reframe = .splitScreen
        p.studio.speed = 1.5
        p.studio.focusA = 0.3
        p.studio.audio.voiceover = VoiceoverTake(fileName: "v.m4a", duration: 4, startAt: 1, recorded: Date(timeIntervalSince1970: 5))
        p.studio.audio.musicFile = "m.mp3"
        p.studio.audio.voiceEffect = .podcastWarm
        let back = try JSONDecoder().decode(ClipPlan.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
        // Partial audio JSON falls back to defaults
        let partial = try JSONDecoder().decode(AudioSettings.self, from: Data(#"{"musicVolume":0.5}"#.utf8))
        XCTAssertEqual(partial.musicVolume, 0.5)
        XCTAssertEqual(partial.originalVolume, 1)
        XCTAssertNil(partial.voiceover)
    }
}
