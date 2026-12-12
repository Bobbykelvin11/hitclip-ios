import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

#if canImport(FoundationModels)
@available(iOS 26.0, *)
struct AppleMomentEngine: MomentEngine {
    let name = "Apple Intelligence (on device)"

    static var isAvailable: Bool { SystemLanguageModel.default.isAvailable }

    func describe(_ input: MomentAIInput) async throws -> (clips: [AIClip], engine: String) {
        guard Self.isAvailable else { throw EngineError.unavailable("Apple Intelligence is not available or not turned on") }
        // The on-device model has a small context: fewer candidates, shorter excerpts.
        var small = input
        small.candidates = Array(input.candidates.prefix(8))
        let session = LanguageModelSession()
        let prompt = MomentPrompt.system + "\n\n" + MomentPrompt.user(small, maxWordsPerClip: 55)
        let response = try await session.respond(to: prompt)
        guard let clips = MomentResponseParser.parse(response.content, validIDs: Set(small.candidates.map(\.id))) else {
            throw EngineError.badResponse
        }
        return (clips, name)
    }
}
#endif

enum AppleAI {
    static var engine: (any MomentEngine)? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) { return AppleMomentEngine() }
        #endif
        return nil
    }

    static var statusText: String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return AppleMomentEngine.isAvailable ? "Available on this iPhone" : "Not available (turn on Apple Intelligence on a supported iPhone)"
        }
        #endif
        return "Needs iOS 26 with Apple Intelligence"
    }
}
