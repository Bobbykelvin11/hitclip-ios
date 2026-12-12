import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HitClipCore

final class LinksPostingTests: XCTestCase {
    func testExtractAndClassifyLinks() {
        let u = LinkClassifier.extractURL(from: "Look at this (https://www.tiktok.com/@me/video/123). #fyp")
        XCTAssertEqual(u?.absoluteString, "https://www.tiktok.com/@me/video/123")
        XCTAssertEqual(LinkClassifier.classify(u!), .platform("TikTok"))
        XCTAssertEqual(LinkClassifier.classify(URL(string: "https://youtu.be/abc")!), .platform("YouTube"))
        XCTAssertEqual(LinkClassifier.classify(URL(string: "https://m.youtube.com/watch?v=1")!), .platform("YouTube"))
        XCTAssertEqual(LinkClassifier.classify(URL(string: "https://cdn.example.com/a/b/video.MP4?sig=1")!), .directVideo)
        XCTAssertEqual(LinkClassifier.classify(URL(string: "https://cdn.example.com/live/master.m3u8")!), .hls)
        XCTAssertEqual(LinkClassifier.classify(URL(string: "https://example.com/page")!), .unknown)
        XCTAssertNil(LinkClassifier.extractURL(from: "no link"))
    }

    func testCobaltRequestAndResponses() throws {
        let base = CobaltAPI.normalizedBase("cobalt.example.com/")!
        XCTAssertEqual(base.absoluteString, "https://cobalt.example.com")
        let r = try CobaltAPI.makeRequest(base: base, link: URL(string: "https://youtu.be/x")!, apiKey: "abc")
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Api-Key abc")
        XCTAssertEqual(bodyJSON(r)["url"] as? String, "https://youtu.be/x")
        let tunnel = Data(#"{"status":"tunnel","url":"https://cobalt.example.com/tunnel?id=1","filename":"v.mp4"}"#.utf8)
        XCTAssertEqual(CobaltAPI.parse(tunnel), .file(URL(string: "https://cobalt.example.com/tunnel?id=1")!, "v.mp4"))
        let picker = Data(#"{"status":"picker","picker":[{"type":"photo","url":"https://a/p.jpg"},{"type":"video","url":"https://a/v.mp4"}]}"#.utf8)
        XCTAssertEqual(CobaltAPI.parse(picker), .picker([URL(string: "https://a/v.mp4")!]))
        let err = Data(#"{"status":"error","error":{"code":"error.api.auth.key.missing"}}"#.utf8)
        if case .failed(let m) = CobaltAPI.parse(err) { XCTAssertTrue(m.contains("API key")) } else { XCTFail() }
        if case .failed = CobaltAPI.parse(Data("oops".utf8)) {} else { XCTFail() }
    }

    func testPostizBaseAndChannels() {
        XCTAssertEqual(PostizAPI.apiBase("")!.absoluteString, "https://api.postiz.com/public/v1")
        XCTAssertEqual(PostizAPI.apiBase("https://postiz.me.com/api/")!.absoluteString, "https://postiz.me.com/api/public/v1")
        XCTAssertEqual(PostizAPI.apiBase("https://x.com/public/v1")!.absoluteString, "https://x.com/public/v1")
        let r = PostizAPI.channelsRequest(base: PostizAPI.apiBase("")!, key: " key123 ")
        XCTAssertEqual(r.url?.absoluteString, "https://api.postiz.com/public/v1/integrations")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "key123")
        let data = Data(#"[{"id":"a","name":"My TikTok","identifier":"tiktok","disabled":false},{"id":"b","name":"IG","providerIdentifier":"instagram-standalone"},{"name":"bad"}]"#.utf8)
        let ch = PostizAPI.parseChannels(data)!
        XCTAssertEqual(ch.count, 2)
        XCTAssertEqual(ch[0].platform, .tiktok)
        XCTAssertEqual(ch[1].platform, .instagram)
    }

    func testPostizUploadAndCreatePost() throws {
        let base = PostizAPI.apiBase("")!
        let up = PostizAPI.uploadRequest(base: base, key: "k", video: Data([1, 2, 3]), filename: "c.mp4")
        XCTAssertTrue(up.value(forHTTPHeaderField: "Content-Type")!.hasPrefix("multipart/form-data; boundary="))
        let body = String(decoding: up.httpBody!, as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"c.mp4\""))
        XCTAssertTrue(body.contains("Content-Type: video/mp4"))
        XCTAssertEqual(PostizAPI.parseUpload(Data(#"{"id":"m1","path":"https://u/c.mp4"}"#.utf8)), PostizAPI.Media(id: "m1", path: "https://u/c.mp4"))
        let chans = [PostizAPI.Channel(id: "t", name: "T", identifier: "tiktok", disabled: false),
                     PostizAPI.Channel(id: "y", name: "Y", identifier: "youtube", disabled: false)]
        let req = try PostizAPI.createPostRequest(base: base, key: "k", channels: chans, content: "Hello #fyp",
                                                  media: .init(id: "m1", path: "https://u/c.mp4"), title: "Big moment",
                                                  tags: ["#fyp", "#clips"], when: .now)
        XCTAssertEqual(req.url?.absoluteString, "https://api.postiz.com/public/v1/posts")
        let b = bodyJSON(req)
        XCTAssertEqual(b["type"] as? String, "now")
        let posts = b["posts"] as! [[String: Any]]
        XCTAssertEqual(posts.count, 2)
        let tiktok = posts[0]["settings"] as! [String: Any]
        XCTAssertEqual(tiktok["__type"] as? String, "tiktok")
        XCTAssertEqual(tiktok["privacy_level"] as? String, "PUBLIC_TO_EVERYONE")
        let yt = posts[1]["settings"] as! [String: Any]
        XCTAssertEqual(yt["title"] as? String, "Big moment")
        XCTAssertEqual((yt["tags"] as! [[String: String]]).first?["value"], "fyp")
        let value = (posts[0]["value"] as! [[String: Any]])[0]
        XCTAssertEqual(value["content"] as? String, "Hello #fyp")
        XCTAssertEqual(((value["image"] as! [[String: String]])[0])["id"], "m1")
        let sched = try PostizAPI.createPostRequest(base: base, key: "k", channels: chans, content: "x", media: .init(id: "m", path: "p"),
                                                    title: "t", tags: [], when: .schedule(Date(timeIntervalSince1970: 0)))
        XCTAssertEqual(bodyJSON(sched)["date"] as? String, "1970-01-01T00:00:00.000Z")
    }

    func testWebhookPayloadAndMultipart() throws {
        let plan = ClipPlan(rank: 1, span: TimeSpan(10, 40), viralScore: 88,
                            writing: ClipWriting(hook: "Hook", reason: "r", writeUp: "Write", cta: "c", hashtags: ["#a"]), transcript: "")
        let p = WebhookAPI.payload(platforms: [.tiktok, .youtube], clip: plan, caption: plan.postText)
        XCTAssertEqual(p["platforms"] as? [String], ["tiktok", "youtube"])
        XCTAssertEqual(p["caption"] as? String, "Write\n\n#a")
        let r = try WebhookAPI.request(url: URL(string: "https://hook.example.com/x")!, secret: "s3", payload: p, video: Data([0]), filename: "c.mp4")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer s3")
        let s = String(decoding: r.httpBody!, as: UTF8.self)
        XCTAssertTrue(s.contains("name=\"payload\""))
        XCTAssertTrue(s.contains("name=\"video\"; filename=\"c.mp4\""))
        XCTAssertTrue(s.hasSuffix("--\r\n"))
        let j = try WebhookAPI.request(url: URL(string: "https://hook.example.com/x")!, secret: nil, payload: p, video: nil, filename: "c.mp4")
        XCTAssertEqual(j.value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    func testPlatformsAndNaming() {
        XCTAssertEqual(SocialPlatform.from(postizIdentifier: "Instagram-Standalone"), .instagram)
        XCTAssertNil(SocialPlatform.from(postizIdentifier: "x"))
        XCTAssertEqual(SocialPlatform.allCases.count, 4)
        let d = Date(timeIntervalSince1970: 0)
        let name = ExportNaming.fileName(rank: 2, hook: "Wait, what?! 😳 He said", date: d)
        XCTAssertTrue(name.hasPrefix("HitClip_2_Wait_what_He_said_"))
        XCTAssertTrue(name.hasSuffix(".mp4"))
    }

    func testProjectRoundTripsThroughJSON() throws {
        var plan = ClipPlan(rank: 1, span: TimeSpan(1, 20), viralScore: 70,
                            writing: ClipWriting(hook: "h", reason: "r", writeUp: "w", cta: "c", hashtags: ["#a"]), transcript: "t")
        plan.captionEdits = [2: "edited"]
        plan.captions.style = .karaoke
        let p = HitProject(title: "T", fileName: "f.mp4", duration: 100, created: Date(timeIntervalSince1970: 5),
                           words: [Word(text: "a", start: 1, duration: 0.2)], loudness: LoudnessTrack(window: 0.05, db: [-20, -30]),
                           clips: [plan], engine: "Offline", notes: [])
        let back = try JSONDecoder().decode(HitProject.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
    }
}
