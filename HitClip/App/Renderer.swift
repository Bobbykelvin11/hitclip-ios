import Foundation
import AVFoundation
import CoreImage
import UIKit

/// Everything the compositor needs to draw any frame of one clip.
final class ClipRecipe: @unchecked Sendable {
    let renderSize: CGSize
    let orientedSize: CGSize
    let orientation: CGImagePropertyOrientation
    let mode: ReframeMode
    let timeline: ClipTimeline
    let face: FaceTrack?
    let captions: CaptionSettings
    let engagement: EngagementOptions
    let studio: StudioOptions
    /// Playback speed (finished-clip time x speed = timeline time).
    let speed: Double
    let hookImage: CIImage?
    let promptImage: CIImage?
    private var cache: [String: CIImage] = [:]
    private let lock = NSLock()

    init(renderSize: CGSize, orientedSize: CGSize, orientation: CGImagePropertyOrientation, mode: ReframeMode,
         timeline: ClipTimeline, face: FaceTrack?, captions: CaptionSettings, engagement: EngagementOptions,
         studio: StudioOptions, hook: String, prompt: String) {
        self.renderSize = renderSize
        self.orientedSize = orientedSize
        self.orientation = orientation
        self.mode = mode
        self.timeline = timeline
        self.face = face
        self.captions = captions
        self.engagement = engagement
        self.studio = studio
        self.speed = SpeedControl.clamp(studio.speed)
        let base = min(renderSize.width, renderSize.height)
        hookImage = engagement.hookBanner ? OverlayArt.hook(hook, base: base).map { CIImage(cgImage: $0) } : nil
        promptImage = engagement.endPrompt ? OverlayArt.prompt(prompt, base: base).map { CIImage(cgImage: $0) } : nil
    }

    var base: CGFloat { min(renderSize.width, renderSize.height) }

    func captionImage(page index: Int, active: Int?) -> CIImage? {
        let key = "\(index)-\(active ?? -1)"
        lock.lock()
        if let c = cache[key] { lock.unlock(); return c }
        lock.unlock()
        guard index < timeline.pages.count,
              let cg = OverlayArt.caption(timeline.pages[index], active: active, settings: captions, base: base) else { return nil }
        let img = CIImage(cgImage: cg)
        lock.lock()
        if cache.count > 24 { cache.removeAll() }
        cache[key] = img
        lock.unlock()
        return img
    }

    /// Draws the finished frame at clip time t (seconds) from one source frame.
    func compose(source: CIImage, time t: Double) -> CIImage {
        let tl = SpeedControl.timelineTime(t, speed: speed)
        let frame = CGRect(origin: .zero, size: renderSize)
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: frame)
        var image = black
        if !source.extent.isEmpty && !source.extent.isInfinite {
            var up = source.oriented(orientation)
            up = up.transformed(by: CGAffineTransform(translationX: -up.extent.origin.x, y: -up.extent.origin.y))
            image = place(up, time: tl).cropped(to: frame).composited(over: black)
            if studio.colorPunch {
                let c = ColorPunch.pro
                image = image
                    .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: c.contrast, kCIInputSaturationKey: c.saturation,
                                                                    kCIInputBrightnessKey: c.brightness])
                    .applyingFilter("CIVibrance", parameters: ["inputAmount": c.vibrance])
                    .cropped(to: frame)
            }
        }
        image = overlays(on: image, time: tl, clipTime: t)
        return image.cropped(to: frame)
    }

    func place(_ up: CIImage, time t: Double) -> CIImage {
        let W = Double(orientedSize.width), H = Double(orientedSize.height)
        let RW = Double(renderSize.width), RH = Double(renderSize.height)
        let zoom = engagement.emphasisZoom ? timeline.zoom.zoom(at: t) : 1
        switch mode {
        case .track:
            let center: (x: Double, y: Double) = face?.center(at: timeline.map.toSource(t)) ?? (x: 0.5, y: 0.42)
            let crop = CropMath.crop916(sourceWidth: W, sourceHeight: H, centerX: center.x, centerY: center.y, zoom: zoom)
            let ciY = H - crop.y - crop.height
            let t1 = CGAffineTransform(translationX: CGFloat(-crop.x), y: CGFloat(-ciY))
                .concatenating(CGAffineTransform(scaleX: CGFloat(RW / crop.width), y: CGFloat(RH / crop.height)))
            return up.transformed(by: t1)
        case .splitScreen:
            let l = DualSplitLayout.make(sourceWidth: W, sourceHeight: H, renderWidth: RW, renderHeight: RH,
                                         focusA: studio.focusA, focusB: studio.focusB, dividerHeight: max(4, RH * 0.003),
                                         zoom: zoom, swap: studio.swapSpeakers)
            let top = panel(up, crop: l.topCrop, into: l.topPanel, H: H, RH: RH)
            let bottom = panel(up, crop: l.bottomCrop, into: l.bottomPanel, H: H, RH: RH)
            let dividerRect = CGRect(x: l.divider.x, y: RH - l.divider.y - l.divider.height, width: l.divider.width, height: l.divider.height)
            let divider = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.92)).cropped(to: dividerRect)
            return divider.composited(over: top.composited(over: bottom))
        case .blurFill:
            let fill = CropMath.aspectFill(width: W, height: H, into: RW, RH)
            let bgT = CGAffineTransform(scaleX: CGFloat(fill.width / W), y: CGFloat(fill.height / H))
                .concatenating(CGAffineTransform(translationX: CGFloat(fill.x), y: CGFloat(RH - fill.y - fill.height)))
            let bg = up.transformed(by: bgT).clampedToExtent()
                .applyingGaussianBlur(sigma: 38)
                .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.12, kCIInputSaturationKey: 1.1])
                .cropped(to: CGRect(x: 0, y: 0, width: RW, height: RH))
            let fg = fitted(up, W: W, H: H, RW: RW, RH: RH, zoom: zoom)
            return fg.composited(over: bg)
        case .original:
            return fitted(up, W: W, H: H, RW: RW, RH: RH, zoom: zoom)
        }
    }

    /// One source window (top-left origin pixels) scaled into one panel of the frame (top-left origin).
    func panel(_ up: CIImage, crop: PixelRect, into panel: PixelRect, H: Double, RH: Double) -> CIImage {
        guard crop.width > 0, crop.height > 0 else { return CIImage.empty() }
        let sx = panel.width / crop.width, sy = panel.height / crop.height
        let cropY = H - crop.y - crop.height
        let panelY = RH - panel.y - panel.height
        let tr = CGAffineTransform(translationX: CGFloat(-crop.x), y: CGFloat(-cropY))
            .concatenating(CGAffineTransform(scaleX: CGFloat(sx), y: CGFloat(sy)))
            .concatenating(CGAffineTransform(translationX: CGFloat(panel.x), y: CGFloat(panelY)))
        return up.transformed(by: tr).cropped(to: CGRect(x: panel.x, y: panelY, width: panel.width, height: panel.height))
    }

    /// Source fitted inside the frame, zoomed around the frame center.
    func fitted(_ up: CIImage, W: Double, H: Double, RW: Double, RH: Double, zoom: Double) -> CIImage {
        let fit = CropMath.aspectFit(width: W, height: H, into: RW, RH)
        let s = fit.width / W * zoom
        let dw = W * s, dh = H * s
        let x = (RW - dw) / 2, y = (RH - dh) / 2
        let tr = CGAffineTransform(scaleX: CGFloat(s), y: CGFloat(s)).concatenating(CGAffineTransform(translationX: CGFloat(x), y: CGFloat(y)))
        let visible = CGRect(x: max(0, fit.x), y: max(0, RH - fit.y - fit.height), width: min(RW, fit.width), height: min(RH, fit.height))
        return up.transformed(by: tr).cropped(to: visible)
    }

    /// t = timeline time (captions, progress); clipTime = real finished-clip time (hook and end prompt keep their real 3 s).
    func overlays(on base: CIImage, time t: Double, clipTime: Double) -> CIImage {
        let finished = timeline.duration / speed
        var image = base
        let RW = renderSize.width, RH = renderSize.height
        if captions.enabled, let p = CaptionPager.page(at: t, in: timeline.pages),
           let img = captionImage(page: p, active: timeline.pages[p].activeIndex(at: t)) {
            image = put(img, centerX: 0.5, centerYTop: captions.positionY, scale: 1, alpha: 1).composited(over: image)
        }
        if let hook = hookImage {
            let a = OverlayTiming.hookAlpha(clipTime)
            if a > 0.001 {
                image = put(hook, centerX: 0.5, centerYTop: 0.15, scale: OverlayTiming.hookScale(clipTime), alpha: a).composited(over: image)
            }
        }
        if let prompt = promptImage {
            let a = OverlayTiming.promptAlpha(clipTime, clipDuration: finished)
            if a > 0.001 {
                image = put(prompt, centerX: 0.5, centerYTop: 0.42, scale: 0.94 + 0.06 * a, alpha: a).composited(over: image)
            }
        }
        if engagement.progressBar {
            let h: CGFloat = max(8, RH * 0.006)
            let y: CGFloat = engagement.progressAtTop ? RH - h : 0
            let frac = CGFloat(OverlayTiming.progress(t, duration: timeline.duration))
            let trackRect = CGRect(x: 0, y: y, width: RW, height: h)
            let fillRect = CGRect(x: 0, y: y, width: RW * frac, height: h)
            image = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.28)).cropped(to: trackRect).composited(over: image)
            if frac > 0 {
                image = CIImage(color: CIColor(red: 1, green: 0.18, blue: 0.33, alpha: 1)).cropped(to: fillRect).composited(over: image)
            }
        }
        return image
    }

    /// Places an overlay by its center (x from left, y from top, as fractions), keeping it inside the frame.
    func put(_ img: CIImage, centerX: Double, centerYTop: Double, scale: Double, alpha: Double) -> CIImage {
        let w = Double(img.extent.width) * scale, h = Double(img.extent.height) * scale
        let fw = Double(renderSize.width), fh = Double(renderSize.height)
        let cx = min(max(centerX * fw, w / 2), max(w / 2, fw - w / 2))
        let cyTop = min(max(centerYTop * fh, h / 2), max(h / 2, fh - h / 2))
        let cy = fh - cyTop
        var t = CGAffineTransform(translationX: -img.extent.width / 2, y: -img.extent.height / 2)
        t = t.concatenating(CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))
        t = t.concatenating(CGAffineTransform(translationX: CGFloat(cx), y: CGFloat(cy)))
        var out = img.transformed(by: t)
        if alpha < 0.999 {
            out = out.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(alpha))])
        }
        return out
    }
}

final class ClipInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    let recipe: ClipRecipe

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, recipe: ClipRecipe) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.recipe = recipe
        self.requiredSourceTrackIDs = [NSNumber(value: trackID)]
        super.init()
    }
}

/// One compositor for preview and export.
final class ClipCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "hitclip.compositor", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in
            autoreleasepool {
                guard let instruction = request.videoCompositionInstruction as? ClipInstruction,
                      let out = request.renderContext.newPixelBuffer() else {
                    request.finish(with: NSError(domain: "HitClip", code: 1))
                    return
                }
                let source: CIImage
                if let buffer = request.sourceFrame(byTrackID: instruction.trackID) {
                    source = CIImage(cvPixelBuffer: buffer)
                } else {
                    source = CIImage.empty()
                }
                let t = request.compositionTime.seconds
                let image = instruction.recipe.compose(source: source, time: t)
                context.render(image, to: out, bounds: CGRect(origin: .zero, size: instruction.recipe.renderSize), colorSpace: colorSpace)
                request.finish(withComposedVideoFrame: out)
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {}
}

struct BuiltClip: @unchecked Sendable {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition
    let audioMix: AVMutableAudioMix?
    let duration: Double
    /// Things that didn't work but didn't stop the clip (shown in the editor, never silent).
    var warnings: [String] = []
}

enum ClipBuilder {
    static func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }

    static func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
        if t.a == 0 && t.b == 1 && t.c == -1 && t.d == 0 { return .right }
        if t.a == 0 && t.b == -1 && t.c == 1 && t.d == 0 { return .left }
        if t.a == -1 && t.b == 0 && t.c == 0 && t.d == -1 { return .down }
        return .up
    }

    static func build(project: HitProject, plan: ClipPlan, deadAir: DeadAirSettings) async throws -> BuiltClip {
        let url = Storage.importURL(project.fileName)
        let asset = AVURLAsset(url: url)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw AppError.message("The original video is missing or has no picture. Import it again.")
        }
        let (natural, preferred, range, fps) = try await vTrack.load(.naturalSize, .preferredTransform, .timeRange, .nominalFrameRate)
        let aTrack = try await asset.loadTracks(withMediaType: .audio).first
        let sourceEnd = CMTimeRangeGetEnd(range).seconds
        let speed = SpeedControl.clamp(plan.studio.speed)
        let audio = plan.studio.audio
        let gains = AudioMixMath.gains(audio)
        var warnings: [String] = []

        let timeline = ClipTimeline.build(plan: plan, words: project.words, loudness: project.loudness, deadAir: deadAir)
        let comp = AVMutableComposition()
        guard let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AppError.message("Could not prepare the clip.")
        }
        let ca = aTrack != nil ? comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) : nil
        var cursor = CMTime.zero
        var joins: [Double] = []
        var ranges: [CMTimeRange] = []
        for piece in timeline.map.pieces {
            let s = max(0, piece.start), e = min(piece.end, sourceEnd)
            if e - s < 0.04 { continue }
            let r = CMTimeRange(start: cm(s), end: cm(e))
            try cv.insertTimeRange(r, of: vTrack, at: cursor)
            if let ca, let aTrack { try? ca.insertTimeRange(r, of: aTrack, at: cursor) }
            ranges.append(r)
            cursor = CMTimeAdd(cursor, r.duration)
            joins.append(cursor.seconds)
        }
        if cursor.seconds < 0.1 { throw AppError.message("This clip is empty.") }
        joins.removeLast()

        // Voice effect on the original sound (rendered offline, then swapped in).
        var fxBaked = false
        if let ca, let aTrack, audio.voiceEffect != .original, gains.original > 0 {
            do {
                let key = project.fileName + "|" + ranges.map { String(format: "%.3f-%.3f", $0.start.seconds, $0.end.seconds) }.joined(separator: ",")
                let fxURL = try await AudioPrep.processedOriginal(sourceURL: url, track: aTrack, ranges: ranges, joins: joins,
                                                                  preset: audio.voiceEffect, cacheKey: key)
                let fxAsset = AVURLAsset(url: fxURL)
                if let fxTrack = try await fxAsset.loadTracks(withMediaType: .audio).first {
                    let fxDur = try await fxAsset.load(.duration)
                    ca.removeTimeRange(CMTimeRange(start: .zero, duration: cursor))
                    try ca.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(fxDur, cursor)), of: fxTrack, at: .zero)
                    fxBaked = true
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                warnings.append("Voice effect skipped: \(error.localizedDescription)")
            }
        }

        // Speed change (video + original sound together; pitch is kept by the time-pitch algorithm).
        if abs(speed - 1) > 0.001 {
            let whole = CMTimeRange(start: .zero, duration: cursor)
            let target = cm(cursor.seconds / speed)
            cv.scaleTimeRange(whole, toDuration: target)
            ca?.scaleTimeRange(whole, toDuration: target)
        }
        let videoDuration = cv.timeRange.duration
        let finished = videoDuration.seconds
        let cutTimes = fxBaked ? [] : joins.map { $0 / speed }.filter { $0 > 0.05 }

        // Optional voiceover.
        var voTrack: AVMutableCompositionTrack? = nil
        var voSpan: TimeSpan? = nil
        if let take = audio.voiceover {
            let raw = Storage.voiceoversDir.appendingPathComponent(take.fileName)
            if !FileManager.default.fileExists(atPath: raw.path) {
                warnings.append("The voiceover recording is missing. Record it again in the Audio tab.")
            } else if let span = take.span(clipDuration: finished) {
                var voURL = raw
                if audio.voiceoverEffect != .original || gains.voiceoverBoostDB > 0 {
                    do { voURL = try AudioPrep.processedVoiceover(raw, preset: audio.voiceoverEffect, boostDB: gains.voiceoverBoostDB) }
                    catch { warnings.append("Voiceover effect skipped: \(error.localizedDescription)") }
                }
                let voAsset = AVURLAsset(url: voURL)
                if let t = try? await voAsset.loadTracks(withMediaType: .audio).first,
                   let track = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    let avail = (try? await voAsset.load(.duration).seconds) ?? take.duration
                    let len = min(span.duration, avail)
                    if len > 0.05 {
                        try track.insertTimeRange(CMTimeRange(start: .zero, duration: cm(len)), of: t, at: cm(span.start))
                        voTrack = track
                        voSpan = TimeSpan(span.start, span.start + len)
                    }
                } else {
                    warnings.append("The voiceover recording can't be read. Record it again.")
                }
            } else {
                warnings.append("The voiceover starts after the end of this clip (the clip got shorter). Record it again.")
            }
        }

        // Optional background sound / music (looped to fill the clip).
        var musicTrack: AVMutableCompositionTrack? = nil
        if let mf = audio.musicFile {
            let mURL = Storage.soundsDir.appendingPathComponent(mf)
            let mAsset = AVURLAsset(url: mURL)
            let tracks = (try? await mAsset.loadTracks(withMediaType: .audio)) ?? []
            let mDur = (try? await mAsset.load(.duration).seconds) ?? 0
            if let mt = tracks.first, mDur > 0.2, gains.music > 0,
               let track = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                var at = 0.0
                while at < finished - 0.02 {
                    let len = min(mDur, finished - at)
                    try track.insertTimeRange(CMTimeRange(start: .zero, duration: cm(len)), of: mt, at: cm(at))
                    at += len
                }
                musicTrack = track
            } else if tracks.isEmpty || mDur <= 0.2 {
                warnings.append("The added sound (\(audio.musicName ?? mf)) can't be read. Pick it again.")
            }
        }

        // Nothing may run past the picture.
        for t in [ca, voTrack, musicTrack].compactMap({ $0 }) {
            let end = CMTimeRangeGetEnd(t.timeRange)
            if CMTimeCompare(end, videoDuration) > 0 {
                t.removeTimeRange(CMTimeRange(start: videoDuration, end: end))
            }
        }

        // 3-channel mixer with auto-duck under the voiceover.
        var params: [AVMutableAudioMixInputParameters] = []
        if let ca {
            let p = AVMutableAudioMixInputParameters(track: ca)
            AudioMixer.apply(VolumeEnvelope.ramps(duration: finished, base: gains.original, duckSpan: voSpan, duckFactor: gains.duckOriginal,
                                                  cuts: cutTimes), to: p)
            params.append(p)
        }
        if let voTrack {
            let p = AVMutableAudioMixInputParameters(track: voTrack)
            p.setVolume(Float(gains.voiceover), at: .zero)
            params.append(p)
        }
        if let musicTrack {
            let p = AVMutableAudioMixInputParameters(track: musicTrack)
            AudioMixer.apply(VolumeEnvelope.ramps(duration: finished, base: gains.music, duckSpan: voSpan, duckFactor: gains.duckMusic,
                                                  fadeOutEnd: finished > 4 ? 1 : 0), to: p)
            params.append(p)
        }
        var mix: AVMutableAudioMix? = nil
        if !params.isEmpty {
            let m = AVMutableAudioMix()
            m.inputParameters = params
            mix = m
        }

        let o = orientation(preferred)
        let oriented = (o == .left || o == .right) ? CGSize(width: abs(natural.height), height: abs(natural.width))
                                                   : CGSize(width: abs(natural.width), height: abs(natural.height))
        let rs = CropMath.renderSize(mode: plan.reframe, sourceWidth: Double(oriented.width), sourceHeight: Double(oriented.height))
        let renderSize = CGSize(width: rs.width, height: rs.height)
        let recipe = ClipRecipe(renderSize: renderSize, orientedSize: oriented, orientation: o, mode: plan.reframe,
                                timeline: timeline, face: plan.faceTrack, captions: plan.captions, engagement: plan.engagement,
                                studio: plan.studio, hook: plan.writing.hook, prompt: plan.writing.cta)
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = ClipCompositor.self
        vc.renderSize = renderSize
        let rate = fps > 1 ? min(60, max(24, Int32(fps.rounded()))) : 30
        vc.frameDuration = CMTime(value: 1, timescale: rate)
        vc.instructions = [ClipInstruction(timeRange: CMTimeRange(start: .zero, duration: comp.duration), trackID: cv.trackID, recipe: recipe)]
        return BuiltClip(composition: comp, videoComposition: vc, audioMix: mix, duration: finished, warnings: warnings)
    }
}
