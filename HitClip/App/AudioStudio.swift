import Foundation
import AVFoundation

/// Offline voice / sound effects: AVAudioEngine manual rendering through AVAudioUnitTimePitch + AVAudioUnitEQ.
enum SoundFX {
    static func filterType(_ k: EQKind) -> AVAudioUnitEQFilterType {
        switch k {
        case .parametric: return .parametric
        case .lowShelf: return .lowShelf
        case .highShelf: return .highShelf
        case .highPass: return .highPass
        case .lowPass: return .lowPass
        }
    }

    /// Renders input through the effect into a CAF (PCM float) file. Length stays the same (rate is always 1).
    static func render(input: URL, output: URL, params: VoiceEffectParams, extraGainDB: Double) throws {
        let file = try AVAudioFile(forReading: input)
        let format = file.processingFormat
        guard file.length > 0 else { throw AppError.message("That sound is empty.") }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let pitch = AVAudioUnitTimePitch()
        pitch.pitch = Float(params.pitchCents)
        pitch.rate = 1
        let eq = AVAudioUnitEQ(numberOfBands: max(1, params.bands.count))
        eq.globalGain = Float(max(-24, min(24, params.globalGain + extraGainDB)))
        for (i, b) in params.bands.enumerated() {
            let band = eq.bands[i]
            band.filterType = filterType(b.kind)
            band.frequency = Float(b.frequency)
            band.gain = Float(b.gain)
            band.bandwidth = Float(b.bandwidth)
            band.bypass = false
        }
        if params.bands.isEmpty { eq.bands[0].bypass = true }
        engine.attach(player)
        engine.attach(pitch)
        engine.attach(eq)
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        defer {
            player.stop()
            engine.stop()
        }
        player.scheduleFile(file, at: nil)
        player.play()
        try? FileManager.default.removeItem(at: output)
        let rf = engine.manualRenderingFormat
        let out = try AVAudioFile(forWriting: output, settings: rf.settings, commonFormat: rf.commonFormat, interleaved: rf.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: rf, frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw AppError.message("Not enough memory to apply the sound effect.")
        }
        let total = file.length
        var stalls = 0
        while engine.manualRenderingSampleTime < total {
            if Task.isCancelled { throw CancellationError() }
            let remaining = total - engine.manualRenderingSampleTime
            let frames = AVAudioFrameCount(min(Int64(buffer.frameCapacity), remaining))
            let status = try engine.renderOffline(frames, to: buffer)
            switch status {
            case .success:
                try out.write(from: buffer)
                stalls = 0
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                stalls += 1
                if stalls > 2000 { throw AppError.message("The sound effect stalled. Try another preset.") }
            case .error:
                throw AppError.message("The sound effect could not be applied.")
            @unknown default:
                throw AppError.message("The sound effect could not be applied.")
            }
        }
    }
}

/// Prepares effect-processed audio, cached on disk by a key so preview rebuilds stay fast.
enum AudioPrep {
    static func hash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    /// The clip's original sound (all kept pieces back to back, with tiny fades at each cut) run through a voice preset.
    static func processedOriginal(sourceURL: URL, track: AVAssetTrack, ranges: [CMTimeRange], joins: [Double],
                                  preset: VoicePreset, cacheKey: String) async throws -> URL {
        let out = Storage.audioCacheDir.appendingPathComponent("orig_" + hash(cacheKey + "|" + preset.rawValue)).appendingPathExtension("caf")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        let comp = AVMutableComposition()
        guard let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AppError.message("Could not prepare the sound.")
        }
        var cursor = CMTime.zero
        for r in ranges {
            try ca.insertTimeRange(r, of: track, at: cursor)
            cursor = CMTimeAdd(cursor, r.duration)
        }
        let p = AVMutableAudioMixInputParameters(track: ca)
        AudioMixer.apply(VolumeEnvelope.ramps(duration: cursor.seconds, base: 1, duckSpan: nil, duckFactor: 1, cuts: joins), to: p)
        let mix = AVMutableAudioMix()
        mix.inputParameters = [p]
        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A) else {
            throw AppError.message("This sound can't be processed on this device.")
        }
        let tmp = Storage.newWorkFile("m4a")
        session.outputURL = tmp
        session.outputFileType = .m4a
        session.audioMix = mix
        try await Export.run(session)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try SoundFX.render(input: tmp, output: out, params: preset.params, extraGainDB: 0)
        return out
    }

    /// A voiceover take with its effect and any boost above 100%.
    static func processedVoiceover(_ url: URL, preset: VoicePreset, boostDB: Double) throws -> URL {
        let key = url.lastPathComponent + "|" + preset.rawValue + "|" + String(format: "%.2f", boostDB)
        let out = Storage.audioCacheDir.appendingPathComponent("vo_" + hash(key)).appendingPathExtension("caf")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        try SoundFX.render(input: url, output: out, params: preset.params, extraGainDB: boostDB)
        return out
    }
}

enum AudioMixer {
    static func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }

    static func apply(_ ramps: [VolumeRamp], to p: AVMutableAudioMixInputParameters) {
        guard let first = ramps.first else { return }
        p.setVolume(Float(first.from), at: .zero)
        for r in ramps where r.end - r.start > 0.0005 {
            if abs(r.from - r.to) < 0.0001 {
                p.setVolume(Float(r.from), at: cm(r.start))
            } else {
                p.setVolumeRamp(fromStartVolume: Float(r.from), toEndVolume: Float(r.to), timeRange: CMTimeRange(start: cm(r.start), end: cm(r.end)))
            }
        }
    }
}

/// Mic voiceover recorder with a live level meter. Takes are saved per clip in Library/Voiceovers.
@MainActor
final class VoiceRecorder: NSObject, ObservableObject {
    @Published var state: VoiceoverRecorderState = .idle
    @Published var level: Double = 0
    @Published var elapsed: Double = 0
    @Published var error: String? = nil
    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var fileName: String?

    func sync(_ take: VoiceoverTake?) {
        if !state.isRecording { state = .initial(take) }
    }

    func requestPermission() async -> Bool {
        await withCheckedContinuation { c in
            AVAudioSession.sharedInstance().requestRecordPermission { ok in c.resume(returning: ok) }
        }
    }

    /// Starts recording; clipTime is where in the finished clip the voiceover will begin.
    func start(at clipTime: Double) async -> Bool {
        error = nil
        guard await requestPermission() else {
            error = "Microphone access is off. Turn it on in iPhone Settings > HitClip > Microphone."
            return false
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
            let name = "VO_\(UUID().uuidString.prefix(8)).m4a"
            let url = Storage.voiceoversDir.appendingPathComponent(name)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else { throw AppError.message("The microphone couldn't start. Close other apps using it and try again.") }
            recorder = r
            fileName = name
            state = state.start(at: clipTime, now: Date())
            elapsed = 0
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            return true
        } catch {
            self.error = error.localizedDescription
            restoreSession()
            return false
        }
    }

    func tick() {
        guard let r = recorder else { return }
        r.updateMeters()
        level = LevelMeter.normalized(Double(r.averagePower(forChannel: 0)))
        elapsed = state.elapsed(now: Date())
    }

    /// Stops and returns the finished take (nil if it was too short).
    func stop(clipDuration: Double) -> VoiceoverTake? {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        level = 0
        restoreSession()
        guard let name = fileName else { return nil }
        fileName = nil
        state = state.stop(fileName: name, now: Date(), clipDuration: clipDuration)
        if state.take == nil {
            try? FileManager.default.removeItem(at: Storage.voiceoversDir.appendingPathComponent(name))
        }
        return state.take
    }

    func cancel(previous: VoiceoverTake?) {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder?.deleteRecording()
        recorder = nil
        fileName = nil
        level = 0
        restoreSession()
        state = state.cancel(previous: previous)
    }

    func restoreSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }
}
