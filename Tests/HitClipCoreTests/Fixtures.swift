import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HitClipCore

enum Fx {
    /// Words spaced evenly from a sentence list, each sentence followed by a pause.
    static func words(_ sentences: [String], start: Double = 0, wordDur: Double = 0.3, gap: Double = 0.05, pause: Double = 0.9) -> [Word] {
        var t = start
        var out: [Word] = []
        for s in sentences {
            for w in s.split(separator: " ") {
                out.append(Word(text: String(w), start: t, duration: wordDur))
                t += wordDur + gap
            }
            t += pause
        }
        return out
    }

    /// A loudness track: -20 dB speech everywhere, with silences and loud bursts where given.
    static func track(duration: Double, window: Double = 0.05, base: Double = -20,
                      silences: [TimeSpan] = [], loud: [TimeSpan] = [], loudLevel: Double = -8) -> LoudnessTrack {
        let n = Int((duration / window).rounded())
        var db = [Double](repeating: base, count: n)
        for i in 0..<n {
            let t = Double(i) * window + window / 2
            if silences.contains(where: { $0.contains(t) }) { db[i] = -60 }
            if loud.contains(where: { $0.contains(t) }) { db[i] = loudLevel }
        }
        return LoudnessTrack(window: window, db: db)
    }
}

final class MockHTTP: HTTPClient, @unchecked Sendable {
    var responses: [(Data, Int)]
    private(set) var requests: [URLRequest] = []
    init(_ responses: [(Data, Int)]) { self.responses = responses }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.append(request)
        if responses.isEmpty { throw URLError(.notConnectedToInternet) }
        return responses.removeFirst()
    }

    static func groqReply(_ content: String) -> Data {
        let obj: [String: Any] = ["choices": [["message": ["role": "assistant", "content": content]]]]
        return try! JSONSerialization.data(withJSONObject: obj)
    }
}

func bodyJSON(_ r: URLRequest) -> [String: Any] {
    guard let d = r.httpBody, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
    return o
}
