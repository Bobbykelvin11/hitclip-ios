import Foundation
import AVFoundation

/// Gets a video from a pasted link: direct files and HLS streams on the iPhone, other sites through a Cobalt instance.
enum LinkDownloader {
    struct Result {
        var fileName: String
        var title: String
    }

    static func download(text: String, settings: AppSettings, progress: @escaping (String, Double) -> Void) async throws -> Result {
        guard let url = LinkClassifier.extractURL(from: text) else {
            throw AppError.message("That doesn't look like a link. Paste a full link that starts with https://")
        }
        switch LinkClassifier.classify(url) {
        case .directVideo:
            return try await direct(url, title: url.deletingPathExtension().lastPathComponent, progress: progress)
        case .hls:
            return try await hls(url, progress: progress)
        case .platform(let name):
            guard let base = CobaltAPI.normalizedBase(settings.cobaltURL) else {
                throw AppError.message(LinkClassifier.needsHelpMessage(name))
            }
            return try await cobalt(url, base: base, platform: name, progress: progress)
        case .unknown:
            // Might still be a video file without an extension: try it, and explain if it's a web page.
            do {
                return try await direct(url, title: url.host ?? "Video", progress: progress)
            } catch {
                if let base = CobaltAPI.normalizedBase(settings.cobaltURL) {
                    return try await cobalt(url, base: base, platform: url.host ?? "This site", progress: progress)
                }
                throw AppError.message("That link is a web page, not a video file. Save the video to Photos or Files first, or add a Cobalt instance in Settings > Link Downloads.")
            }
        }
    }

    // MARK: Direct files

    final class Delegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let onProgress: (Double) -> Void
        var continuation: CheckedContinuation<(URL, URLResponse?), Error>?
        init(onProgress: @escaping (Double) -> Void) { self.onProgress = onProgress }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesExpectedToWrite > 0 { onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            // The temp file is deleted when this returns: move it first.
            let keep = Storage.newWorkFile("download")
            do {
                try FileManager.default.moveItem(at: location, to: keep)
                continuation?.resume(returning: (keep, downloadTask.response))
            } catch {
                continuation?.resume(throwing: error)
            }
            continuation = nil
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                continuation?.resume(throwing: error)
                continuation = nil
            }
        }
    }

    static func direct(_ url: URL, title: String, progress: @escaping (String, Double) -> Void) async throws -> Result {
        let delegate = Delegate { p in progress("Downloading video…", p) }
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<(URL, URLResponse?), Error>) in
                delegate.continuation = c
                session.downloadTask(with: request).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
        let http = response as? HTTPURLResponse
        let code = http?.statusCode ?? 200
        guard (200..<300).contains(code) else {
            try? FileManager.default.removeItem(at: file)
            throw AppError.message("The download failed (HTTP \(code)).")
        }
        let type = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if type.contains("text/html") || type.contains("json") {
            try? FileManager.default.removeItem(at: file)
            throw AppError.message("That link is a web page, not a video file.")
        }
        var ext = url.pathExtension.lowercased()
        if !LinkClassifier.videoExtensions.contains(ext) { ext = type.contains("quicktime") ? "mov" : "mp4" }
        let named = file.deletingPathExtension().appendingPathExtension(ext)
        try? FileManager.default.moveItem(at: file, to: named)
        // Make sure iOS can play it.
        let asset = AVURLAsset(url: named)
        let playable = (try? await asset.load(.isPlayable)) ?? false
        let hasVideo = !((try? await asset.loadTracks(withMediaType: .video)) ?? []).isEmpty
        guard playable, hasVideo else {
            try? FileManager.default.removeItem(at: named)
            throw AppError.message("That file isn't a video iPhone can play (for example .webm or .mkv). Convert it to .mp4 first.")
        }
        let name = try Storage.store(named, move: true, preferredName: title)
        return Result(fileName: name, title: title.isEmpty ? "Video" : title)
    }

    // MARK: HLS (.m3u8)

    final class HLSDelegate: NSObject, AVAssetDownloadDelegate, @unchecked Sendable {
        let onProgress: (Double) -> Void
        var location: URL?
        var continuation: CheckedContinuation<URL, Error>?
        init(onProgress: @escaping (Double) -> Void) { self.onProgress = onProgress }

        func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
            self.location = location
        }

        func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange,
                        totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
            let loaded = loadedTimeRanges.map { $0.timeRangeValue.duration.seconds }.reduce(0, +)
            let total = timeRangeExpectedToLoad.duration.seconds
            if total > 0 { onProgress(min(1, loaded / total)) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { continuation?.resume(throwing: error) }
            else if let location { continuation?.resume(returning: location) }
            else { continuation?.resume(throwing: AppError.message("The stream did not download.")) }
            continuation = nil
        }
    }

    /// Downloads the stream with Apple's HLS downloader, then exports it to MP4 with AVAssetExportSession.
    static func hls(_ url: URL, progress: @escaping (String, Double) -> Void) async throws -> Result {
        let delegate = HLSDelegate { p in progress("Downloading stream…", p * 0.8) }
        let config = URLSessionConfiguration.background(withIdentifier: "hitclip.hls.\(UUID().uuidString)")
        let session = AVAssetDownloadURLSession(configuration: config, assetDownloadDelegate: delegate, delegateQueue: .main)
        let asset = AVURLAsset(url: url)
        guard let task = session.makeAssetDownloadTask(asset: asset, assetTitle: "HitClip", assetArtworkData: nil,
                                                       options: [AVAssetDownloadTaskMinimumRequiredMediaBitrateKey: 2_000_000]) else {
            throw AppError.message("This stream can't be downloaded.")
        }
        let package = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, Error>) in
                delegate.continuation = c
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        session.finishTasksAndInvalidate()
        defer { try? FileManager.default.removeItem(at: package) }
        progress("Converting to MP4…", 0.8)
        let local = AVURLAsset(url: package)
        guard let export = AVAssetExportSession(asset: local, presetName: AVAssetExportPresetHighestQuality) else {
            throw AppError.message("This stream can't be converted (it may be DRM-protected).")
        }
        let out = Storage.newWorkFile("mp4")
        export.outputURL = out
        export.outputFileType = .mp4
        try await Export.run(export) { p in progress("Converting to MP4…", 0.8 + 0.2 * p) }
        let title = url.deletingLastPathComponent().lastPathComponent
        let name = try Storage.store(out, move: true, preferredName: title.isEmpty ? "Stream" : title)
        return Result(fileName: name, title: title.isEmpty ? "Stream" : title)
    }

    // MARK: Cobalt

    static func cobalt(_ link: URL, base: URL, platform: String, progress: @escaping (String, Double) -> Void) async throws -> Result {
        progress("Asking your Cobalt server…", 0)
        let request = try CobaltAPI.makeRequest(base: base, link: link, apiKey: Keychain.load(.cobaltKey))
        let (data, code) = try await URLSessionHTTP().send(request)
        let parsed = CobaltAPI.parse(data)
        switch parsed {
        case .file(let url, let filename):
            let title = (filename as NSString?)?.deletingPathExtension ?? "\(platform) video"
            return try await direct(url, title: title, progress: progress)
        case .picker(let urls):
            return try await direct(urls[0], title: "\(platform) video", progress: progress)
        case .failed(let message):
            if code == 0 { throw AppError.message("Couldn't reach the Cobalt server. Check the address in Settings.") }
            throw AppError.message(message)
        }
    }
}
