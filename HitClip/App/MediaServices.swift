import Foundation
import AVFoundation
import Speech
import Vision
import CoreImage
import UIKit

/// Calls the closure at most once (speech callbacks can fire more than once).
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

enum Export {
    final class Box: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ s: AVAssetExportSession) { session = s }
    }

    /// Runs an export session, reporting progress (0...1), honoring task cancellation.
    static func run(_ session: AVAssetExportSession, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let box = Box(session)
        let poll = Task {
            while !Task.isCancelled {
                progress(Double(box.session.progress))
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { poll.cancel() }
        try await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                box.session.exportAsynchronously { c.resume() }
            }
        } onCancel: {
            box.session.cancelExport()
        }
        switch box.session.status {
        case .completed: progress(1)
        case .cancelled: throw CancellationError()
        default: throw AppError.message("Export failed: \(box.session.error?.localizedDescription ?? "unknown error")")
        }
    }
}

// MARK: - Loudness

enum AudioAnalyzer {
    /// Reads the sound as 16 kHz mono and measures loudness every 50 ms (streams, so hour-long videos are fine).
    static func loudness(_ url: URL, progress: @escaping (Double) -> Void) async throws -> LoudnessTrack? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let duration = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { throw AppError.message("Could not read the sound of this video.") }
        let meter = LoudnessMeter(sampleRate: 16_000, window: 0.05)
        var buffer = [Float]()
        var lastReport = 0.0
        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            if count == 0 { continue }
            if buffer.count < count { buffer = [Float](repeating: 0, count: count) }
            buffer.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: raw.baseAddress!)
            }
            buffer.withUnsafeBufferPointer { p in
                meter.append(UnsafeBufferPointer(rebasing: p[0..<count]))
            }
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if duration > 0, t - lastReport > 5 {
                lastReport = t
                progress(min(1, t / duration))
            }
        }
        if reader.status == .failed { throw AppError.message("Reading the sound failed: \(reader.error?.localizedDescription ?? "unknown")") }
        return meter.finish()
    }
}

// MARK: - Speech (chunked, so long videos work)

enum Transcriber {
    static func requestAccess() async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
    }

    struct Output {
        var words: [Word]
        var notes: [String]
    }

    /// Transcribes the whole video in ~45 s overlapping chunks and stitches the words into one timeline.
    static func transcribe(_ url: URL, duration: Double, language: SpeechLanguage,
                           progress: @escaping (Double) -> Void) async throws -> Output {
        var notes: [String] = []
        guard await requestAccess() else {
            throw AppError.message("Speech recognition is off for HitClip. Turn it on in Settings > HitClip, or clips will be picked by sound only.")
        }
        var locale = Locale(identifier: language.rawValue)
        let supported = SFSpeechRecognizer.supportedLocales().map { $0.identifier.replacingOccurrences(of: "_", with: "-") }
        if !supported.contains(language.rawValue) {
            notes.append("\(language.label) speech isn't available on this iPhone, so English (US) was used.")
            locale = Locale(identifier: "en-US")
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw AppError.message("Speech recognition isn't available right now.")
        }
        let onDevice = recognizer.supportsOnDeviceRecognition
        if !onDevice { notes.append("On-device speech isn't available for this language, so Apple's free speech service was used (needs internet).") }
        let asset = AVURLAsset(url: url)
        let chunks = ChunkPlanner.chunks(duration: duration, length: 45, overlap: 5)
        var parts: [(chunk: ChunkPlanner.Chunk, words: [Word])] = []
        var failures = 0
        for (i, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            progress(Double(i) / Double(max(1, chunks.count)))
            do {
                let audio = try await exportChunk(asset, span: chunk.span)
                defer { try? FileManager.default.removeItem(at: audio) }
                let words = try await recognize(audio, recognizer: recognizer, onDevice: onDevice)
                parts.append((chunk, words))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures += 1
                parts.append((chunk, []))
            }
        }
        progress(1)
        if failures > 0 { notes.append("\(failures) of \(chunks.count) speech chunks could not be read (music, silence or a network issue).") }
        return Output(words: TranscriptStitcher.stitch(parts), notes: notes)
    }

    static func exportChunk(_ asset: AVURLAsset, span: TimeSpan) async throws -> URL {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw AppError.message("Could not read the sound of this video.")
        }
        let out = Storage.newWorkFile("m4a")
        session.outputURL = out
        session.outputFileType = .m4a
        session.timeRange = CMTimeRange(start: CMTime(seconds: span.start, preferredTimescale: 600),
                                        end: CMTime(seconds: span.end, preferredTimescale: 600))
        try await Export.run(session)
        return out
    }

    static func recognize(_ audio: URL, recognizer: SFSpeechRecognizer, onDevice: Bool) async throws -> [Word] {
        let request = SFSpeechURLRecognitionRequest(url: audio)
        request.requiresOnDeviceRecognition = onDevice
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.addsPunctuation = true
        let once = Once()
        final class TaskBox: @unchecked Sendable { var task: SFSpeechRecognitionTask? }
        let box = TaskBox()
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<[Word], Error>) in
            box.task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    guard once.claim() else { return }
                    c.resume(returning: result.bestTranscription.segments.map {
                        Word(text: $0.substring, start: $0.timestamp, duration: $0.duration)
                    })
                } else if let error {
                    guard once.claim() else { return }
                    let ns = error as NSError
                    // 1110 = no speech detected: an empty chunk, not a failure.
                    if ns.code == 1110 || ns.code == 203 { c.resume(returning: []) } else { c.resume(throwing: error) }
                }
            }
            // Watchdog: a stuck recognition must not hang the whole analysis.
            DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
                guard once.claim() else { return }
                box.task?.cancel()
                c.resume(throwing: AppError.message("Speech timed out"))
            }
        }
    }
}

// MARK: - Face / person tracking

enum FaceTracker {
    /// Samples the clip twice a second and finds the main face (or person) in the upright frame.
    static func track(_ url: URL, span: TimeSpan) async -> FaceTrack {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 480)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
        var samples: [FaceTrack.Sample] = []
        var t = span.start
        let step = span.duration > 90 ? 1.0 : 0.5
        while t < span.end {
            if Task.isCancelled { break }
            let time = CMTime(seconds: t, preferredTimescale: 600)
            if let cg = try? await gen.image(at: time).image, let c = mainSubject(cg) {
                samples.append(.init(time: t, x: c.x, y: c.y, found: true))
            } else {
                samples.append(.init(time: t, x: 0.5, y: 0.42, found: false))
            }
            t += step
        }
        return FaceTrack(samples: samples).smoothed()
    }

    /// Center of the biggest face (Vision is bottom-left origin; returned top-left, 0...1).
    /// A face sits in the upper part of the crop, so y is nudged down to frame the head and shoulders.
    static func mainSubject(_ image: CGImage) -> (x: Double, y: Double)? {
        let faces = VNDetectFaceRectanglesRequest()
        let humans = VNDetectHumanRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([faces, humans])
        if let f = (faces.results ?? []).max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }) {
            let b = f.boundingBox
            return (Double(b.midX), min(0.75, Double(1 - b.midY) + 0.12))
        }
        if let h = (humans.results ?? []).max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }) {
            let b = h.boundingBox
            return (Double(b.midX), Double(1 - b.midY))
        }
        return nil
    }
}

// MARK: - Thumbnails

enum Thumbnails {
    static func image(_ url: URL, at seconds: Double, maxSide: CGFloat = 320) async -> UIImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxSide, height: maxSide)
        guard let cg = try? await gen.image(at: CMTime(seconds: max(0, seconds), preferredTimescale: 600)).image else { return nil }
        return UIImage(cgImage: cg)
    }
}
