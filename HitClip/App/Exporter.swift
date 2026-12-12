import Foundation
import AVFoundation
import Photos
import UIKit

enum ClipExporter {
    /// Renders a clip to a clean MP4 (no metadata copied from the source) in Files > HitClip > Clips.
    static func export(project: HitProject, plan: ClipPlan, deadAir: DeadAirSettings,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let built = try await ClipBuilder.build(project: project, plan: plan, deadAir: deadAir)
        guard let session = AVAssetExportSession(asset: built.composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw AppError.message("This clip can't be exported on this device.")
        }
        let out = Storage.exportsDir.appendingPathComponent(ExportNaming.fileName(rank: plan.rank, hook: plan.writing.hook, date: Date()))
        try? FileManager.default.removeItem(at: out)
        session.outputURL = out
        session.outputFileType = .mp4
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix
        session.audioTimePitchAlgorithm = .spectral
        session.metadata = []
        session.metadataItemFilter = AVMetadataItemFilter.forSharing()
        session.shouldOptimizeForNetworkUse = true
        try await Export.run(session, progress: progress)
        return out
    }
}

enum PhotosSaver {
    static let albumName = "HitClip"

    /// Saves to the "HitClip" album when full Photos access is given, otherwise to Recents.
    @discardableResult
    static func save(_ urls: [URL], useAlbum: Bool) async throws -> String {
        if useAlbum {
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            if status == .authorized {
                let album = try await findOrCreateAlbum()
                try await PHPhotoLibrary.shared().performChanges {
                    var placeholders: [PHObjectPlaceholder] = []
                    for url in urls {
                        if let ph = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)?.placeholderForCreatedAsset {
                            placeholders.append(ph)
                        }
                    }
                    PHAssetCollectionChangeRequest(for: album)?.addAssets(placeholders as NSArray)
                }
                return "Saved to Photos > Albums > HitClip"
            }
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw AppError.message("Photos access is off. The clips are still in Files > On My iPhone > HitClip > Clips.")
        }
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls { _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }
        }
        return "Saved to Photos"
    }

    static func findOrCreateAlbum() async throws -> PHAssetCollection {
        let opts = PHFetchOptions()
        opts.predicate = NSPredicate(format: "title = %@", albumName)
        if let found = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: opts).firstObject {
            return found
        }
        final class IDBox: @unchecked Sendable { var id: String? }
        let box = IDBox()
        try await PHPhotoLibrary.shared().performChanges {
            box.id = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumName).placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let id = box.id, let made = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else {
            throw AppError.message("Could not create the HitClip album.")
        }
        return made
    }
}

/// Direct posting through services the user connects (Postiz or their own webhook).
enum Poster {
    static func postizChannels(settings: AppSettings) async throws -> [PostizAPI.Channel] {
        guard let key = Keychain.load(.postizKey), let base = PostizAPI.apiBase(settings.postizURL) else {
            throw AppError.message("Add your Postiz API key in Settings > Connected Accounts first.")
        }
        let (data, code) = try await URLSessionHTTP().send(PostizAPI.channelsRequest(base: base, key: key))
        guard code == 200 else { throw AppError.message(PostizAPI.friendly(status: code)) }
        guard let list = PostizAPI.parseChannels(data) else { throw AppError.message("Postiz sent a reply HitClip can't read.") }
        return list.filter { !$0.disabled }
    }

    static func postViaPostiz(video: URL, plan: ClipPlan, caption: String, channels: [PostizAPI.Channel], when: PostizAPI.When,
                              settings: AppSettings) async throws -> String {
        guard let key = Keychain.load(.postizKey), let base = PostizAPI.apiBase(settings.postizURL) else {
            throw AppError.message("Add your Postiz API key in Settings > Connected Accounts first.")
        }
        if channels.isEmpty { throw AppError.message("Pick at least one connected account.") }
        let data = try Data(contentsOf: video)
        let (upData, upCode) = try await URLSessionHTTP().send(PostizAPI.uploadRequest(base: base, key: key, video: data, filename: video.lastPathComponent))
        guard upCode == 200 || upCode == 201 else { throw AppError.message(PostizAPI.friendly(status: upCode)) }
        guard let media = PostizAPI.parseUpload(upData) else { throw AppError.message("Postiz didn't accept the video upload.") }
        let req = try PostizAPI.createPostRequest(base: base, key: key, channels: channels, content: caption, media: media,
                                                  title: plan.writing.hook, tags: plan.writing.hashtags, when: when)
        let (_, code) = try await URLSessionHTTP().send(req)
        guard code == 200 || code == 201 else { throw AppError.message(PostizAPI.friendly(status: code)) }
        switch when {
        case .now: return "Sent to Postiz: posting now to \(channels.map(\.name).joined(separator: ", "))."
        case .schedule(let d): return "Scheduled in Postiz for \(d.formatted(date: .abbreviated, time: .shortened))."
        case .draft: return "Saved as a draft in Postiz."
        }
    }

    static func postViaWebhook(video: URL, plan: ClipPlan, caption: String, platforms: [SocialPlatform], includeVideo: Bool,
                               settings: AppSettings) async throws -> String {
        guard let url = URL(string: settings.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.hasPrefix("http") == true else {
            throw AppError.message("Add your webhook URL in Settings > Connected Accounts first.")
        }
        let payload = WebhookAPI.payload(platforms: platforms, clip: plan, caption: caption)
        let data = includeVideo ? try Data(contentsOf: video) : nil
        let req = try WebhookAPI.request(url: url, secret: Keychain.load(.webhookSecret), payload: payload, video: data, filename: video.lastPathComponent)
        let (_, code) = try await URLSessionHTTP().send(req)
        guard (200..<300).contains(code) else { throw AppError.message("Your webhook answered HTTP \(code).") }
        return "Sent to your webhook for \(platforms.map(\.label).joined(separator: ", "))."
    }
}
