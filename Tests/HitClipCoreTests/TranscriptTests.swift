import XCTest
@testable import HitClipCore

final class TranscriptTests: XCTestCase {
    func testShortVideoIsOneChunk() {
        let c = ChunkPlanner.chunks(duration: 30)
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c[0].span, TimeSpan(0, 30))
    }

    func testChunksOverlapAndCoverEverything() {
        let c = ChunkPlanner.chunks(duration: 200, length: 45, overlap: 5)
        XCTAssertGreaterThan(c.count, 4)
        XCTAssertEqual(c.first!.span.start, 0)
        XCTAssertEqual(c.last!.span.end, 200, accuracy: 1e-9)
        for i in 1..<c.count {
            XCTAssertEqual(c[i - 1].span.end - c[i].span.start, 5, accuracy: 1e-9, "chunks overlap by 5 s")
            XCTAssertEqual(c[i - 1].owned.end, c[i].owned.start, accuracy: 1e-9, "ownership has no gaps")
            XCTAssertLessThanOrEqual(c[i].span.duration, 45 + 5 + 1e-9)
        }
        for ch in c { XCTAssertLessThanOrEqual(ch.span.duration, 59, "every chunk stays under Apple's 1-minute limit") }
    }

    func testTinyTailIsMerged() {
        let c = ChunkPlanner.chunks(duration: 85.4, length: 45, overlap: 5)
        // 0-45, 40-85.4: the 0.4 s of new audio is folded into the last chunk instead of a stub chunk.
        XCTAssertEqual(c.count, 2)
        XCTAssertEqual(c[1].span.end, 85.4, accuracy: 1e-9)
    }

    func testStitchKeepsEachWordOnceAcrossOverlap() {
        let chunks = ChunkPlanner.chunks(duration: 85, length: 45, overlap: 5)
        XCTAssertEqual(chunks.count, 2)
        // A word every second; both chunks hear the words in 40-45.
        var parts: [(chunk: ChunkPlanner.Chunk, words: [Word])] = []
        for ch in chunks {
            var ws: [Word] = []
            var t = ch.span.start
            while t < ch.span.end - 0.4 {
                ws.append(Word(text: "w\(Int(t))", start: t - ch.span.start, duration: 0.4))
                t += 1
            }
            parts.append((ch, ws))
        }
        let all = TranscriptStitcher.stitch(parts)
        let texts = all.map(\.text)
        XCTAssertEqual(Set(texts).count, texts.count, "no duplicates")
        XCTAssertEqual(texts.first, "w0")
        XCTAssertEqual(texts.last, "w84")
        XCTAssertEqual(all.count, 85)
        XCTAssertEqual(all.map(\.start), all.map(\.start).sorted())
        XCTAssertEqual(all.first(where: { $0.text == "w60" })!.start, 60, accuracy: 1e-9, "times are absolute")
    }

    func testStitchDropsSeamRepeat() {
        let ch0 = ChunkPlanner.Chunk(index: 0, span: TimeSpan(0, 45), owned: TimeSpan(0, 42.5))
        let ch1 = ChunkPlanner.Chunk(index: 1, span: TimeSpan(40, 85), owned: TimeSpan(42.5, 85))
        let a = [Word(text: "hello", start: 42.2, duration: 0.25)]          // mid 42.325 -> chunk 0
        let b = [Word(text: "Hello", start: 2.45, duration: 0.25)]          // abs 42.45, mid 42.575 -> chunk 1
        let out = TranscriptStitcher.stitch([(ch0, a), (ch1, b)])
        XCTAssertEqual(out.count, 1)
    }

    func testSentenceSplitOnPunctuationAndPauses() {
        let w = Fx.words(["This is one.", "and this is two"], pause: 1.2)
        let s = SentenceSplitter.split(w)
        XCTAssertEqual(s.count, 2)
        XCTAssertTrue(s[0].endsCleanly)
        XCTAssertFalse(s[1].endsCleanly)
        XCTAssertEqual(s[1].text, "and this is two")
    }

    func testCaptionCleanerFixesCasingAndFillers() {
        let raw = [Word(text: "um", start: 0, duration: 0.2), Word(text: "i", start: 0.3, duration: 0.2),
                   Word(text: "i", start: 0.5, duration: 0.2), Word(text: "think", start: 0.7, duration: 0.3),
                   Word(text: "so.", start: 1.0, duration: 0.2), Word(text: "uh", start: 1.3, duration: 0.2),
                   Word(text: "i'm", start: 1.6, duration: 0.2), Word(text: "here", start: 1.8, duration: 0.2)]
        let c = CaptionCleaner.clean(raw)
        XCTAssertEqual(c.map(\.text), ["I", "think", "so.", "I'm", "here"])
        XCTAssertEqual(c[0].start, 0.3, accuracy: 1e-9)
        XCTAssertEqual(c[0].end, 0.7, accuracy: 1e-9, "the repeat is merged into the kept word")
    }

    func testTimeText() {
        XCTAssertEqual(TimeText.short(75.4), "1:15")
        XCTAssertEqual(TimeText.short(3725), "1:02:05")
    }
}
