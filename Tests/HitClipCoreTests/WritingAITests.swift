import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HitClipCore

final class WritingAITests: XCTestCase {
    func cand(_ id: Int, _ text: String, start: Double = 0) -> MomentCandidate {
        MomentCandidate(id: id, span: TimeSpan(start, start + 30), text: text, score: 0.6, energy: 0.6, excitement: 0.2,
                        pace: 0.9, hookStrength: 0.5, emotion: 0.3, complete: true)
    }

    func testHashtagsCleanUniqueAndBounded() {
        let t = Hashtags.normalize(["#Big Win!!", "bigwin", "#2024", "money", "#MONEY", ""], keywords: ["#hustle"], min: 8, max: 15)
        XCTAssertEqual(Array(t.prefix(3)), ["#BigWin", "#money", "#hustle"])
        XCTAssertEqual(t.count, 8)
        XCTAssertEqual(Set(t.map { $0.lowercased() }).count, t.count)
        XCTAssertTrue(t.allSatisfy { $0.hasPrefix("#") && !$0.contains(" ") })
        let many = Hashtags.normalize((0..<30).map { "#tag\($0)x" })
        XCTAssertEqual(many.count, 15)
    }

    func testPostTextComposeAndFit() {
        let s = PostText.compose(writeUp: "  Watch this!  ", hashtags: ["#a", "#b"])
        XCTAssertEqual(s, "Watch this!\n\n#a #b")
        let fit = PostText.fitted(writeUp: "Hello", hashtags: ["#one", "#two", "#three"], limit: 16)
        XCTAssertEqual(fit, "Hello\n\n#one #two")
        XCTAssertLessThanOrEqual(PostText.fitted(writeUp: String(repeating: "x", count: 50), hashtags: [], limit: 20).count, 20)
        XCTAssertEqual(PostText.parseTags("#fyp, viral  #Fun!"), ["#fyp", "#viral", "#Fun"])
    }

    func testOfflineWriterAlwaysFillsEverything() {
        let w = OfflineWriter.writing(for: cand(0, "Money is the biggest lesson. Money changes people and money reveals them."))
        XCTAssertTrue(w.hook.lowercased().contains("money"))
        XCTAssertFalse(w.reason.isEmpty)
        XCTAssertTrue(w.writeUp.contains("?") || w.writeUp.contains("comment"))
        XCTAssertGreaterThanOrEqual(w.hashtags.count, 8)
        XCTAssertLessThanOrEqual(w.hashtags.count, 15)
        let silent = OfflineWriter.writing(for: cand(1, ""))
        XCTAssertFalse(silent.hook.isEmpty)
        XCTAssertEqual(silent.cta, "What do you think? Comment below.")
    }

    func testParserHandlesFencesStringsAndUnknownIDs() {
        let text = #"""
        Sure! Here you go:
        ```json
        {"clips":[{"id":"2","score":"91","hook":"\"He said WHAT?\" #fyp","reason":"Big reveal","writeup":"W","cta":"C","hashtags":"#a #b"},
                  {"id":9,"score":50,"hook":"x"},{"id":2,"hook":"dup"},{"id":0,"score":0.8,"hook":"Second"}]}
        ```
        """#
        let clips = MomentResponseParser.parse(text, validIDs: [0, 1, 2])!
        XCTAssertEqual(clips.map(\.id), [2, 0])
        XCTAssertEqual(clips[0].score, 91)
        XCTAssertEqual(clips[0].hashtags!, ["#a", "#b"])
        XCTAssertEqual(clips[1].score, 80, "0...1 scores are scaled")
        XCTAssertNil(MomentResponseParser.parse("no json here", validIDs: [0]))
    }

    func testAssemblerMergesAIAndFallsBack() {
        let cands = [cand(0, "Money is the lesson here."), cand(1, "Never quit on your dream.", start: 40), cand(2, "Listen to this story.", start: 80)]
        let ai = [AIClip(id: 1, score: 93, hook: "\"Never quit\" #fyp", reason: nil, writeup: "Real talk 💯\n\nWould you?",
                         cta: "Would you quit?", hashtags: ["#dream", "#motivation"])]
        let plans = ClipAssembler.assemble(candidates: cands, ai: ai, wanted: 5)
        XCTAssertEqual(plans.count, 3, "topped up to 3 with offline picks")
        XCTAssertEqual(plans[0].span.start, 40)
        XCTAssertEqual(plans[0].rank, 1)
        XCTAssertEqual(plans[0].viralScore, 93)
        XCTAssertEqual(plans[0].writing.hook, "Never quit")
        XCTAssertFalse(plans[0].writing.reason.isEmpty, "missing field filled offline")
        XCTAssertEqual(Array(plans[0].writing.hashtags.prefix(2)), ["#dream", "#motivation"])
        XCTAssertGreaterThanOrEqual(plans[0].writing.hashtags.count, 8)
        XCTAssertTrue(plans[0].postText.hasPrefix("Real talk"))
        let offline = ClipAssembler.assemble(candidates: cands, ai: [], wanted: 2)
        XCTAssertEqual(offline.count, 2)
        XCTAssertEqual(offline[0].span.start, 0)
    }

    func testPromptListsCandidatesAndTruncates() {
        let long = (0..<300).map { "w\($0)" }.joined(separator: " ")
        let p = MomentPrompt.user(MomentAIInput(title: "My Pod", candidates: [cand(0, long), cand(1, "")], wanted: 3), maxWordsPerClip: 50)
        XCTAssertTrue(p.contains("[0] 0:00-0:30"))
        XCTAssertTrue(p.contains("w49 …"))
        XCTAssertFalse(p.contains("w50 "))
        XCTAssertTrue(p.contains("no speech"))
        XCTAssertTrue(p.contains("best 3 clips"))
    }

    func testGroqRequestShape() throws {
        let r = try GroqMomentEngine.makeRequest(model: "llama-3.3-70b-versatile", system: "s", user: "u", apiKey: "gsk_test")
        XCTAssertEqual(r.url, GroqMomentEngine.endpoint)
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer gsk_test")
        let b = bodyJSON(r)
        XCTAssertEqual(b["model"] as? String, "llama-3.3-70b-versatile")
        XCTAssertEqual((b["response_format"] as? [String: String])?["type"], "json_object")
        XCTAssertTrue(GroqMomentEngine.isPlausibleKey("gsk_abcdefghijklmnopqrstuv"))
        XCTAssertFalse(GroqMomentEngine.isPlausibleKey("sk-abc"))
    }

    func testGroqFallsBackToSmallModelThenSucceeds() async throws {
        let ok = MockHTTP.groqReply("{\"clips\":[{\"id\":0,\"score\":77,\"hook\":\"Hi\"}]}")
        let mock = MockHTTP([(Data(), 500), (ok, 200)])
        let e = GroqMomentEngine(apiKey: "gsk_abcdefghijklmnopqrstuv", client: mock)
        let out = try await e.describe(MomentAIInput(title: "", candidates: [cand(0, "text")], wanted: 3))
        XCTAssertEqual(out.engine, "Groq (llama-3.1-8b-instant)")
        XCTAssertEqual(out.clips.first?.score, 77)
        XCTAssertEqual(mock.requests.count, 2)
        XCTAssertEqual(bodyJSON(mock.requests[1])["model"] as? String, "llama-3.1-8b-instant")
    }

    func testBadKeyStopsAndChainFallsBackOffline() async {
        let mock = MockHTTP([(Data(), 401), (Data(), 200)])
        let e = GroqMomentEngine(apiKey: "gsk_abcdefghijklmnopqrstuv", client: mock)
        let r = await MomentEngineChain.run([e], input: MomentAIInput(title: "", candidates: [cand(0, "x")], wanted: 3))
        XCTAssertEqual(mock.requests.count, 1, "401 is not retried on the second model")
        XCTAssertTrue(r.clips.isEmpty)
        XCTAssertEqual(r.engine, "Offline smart scoring")
        XCTAssertTrue(r.notes.first!.contains("rejected"))
    }
}
