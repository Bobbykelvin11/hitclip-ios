import Foundation
import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

struct WorkState: Equatable {
    var title: String
    var stage: String
    var progress: Double
}

@MainActor
final class AppModel: ObservableObject {
    @Published var projects: [HitProject] = []
    @Published var work: WorkState? = nil
    @Published var errorText: String? = nil
    @Published var openProjectID: UUID? = nil
    @Published var settings = AppSettings.load() {
        didSet { if settings != oldValue { settings.save() } }
    }
    /// Exported files for clips whose edit hasn't changed since (clip id -> (edit fingerprint, file)).
    private var exported: [UUID: (Data, URL)] = [:]
    private var job: Task<Void, Never>? = nil

    init() { loadProjects() }

    // MARK: Projects

    func loadProjects() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Storage.projectsDir, includingPropertiesForKeys: nil)) ?? []
        let dec = JSONDecoder()
        projects = files.filter { $0.pathExtension == "json" }
            .compactMap { try? dec.decode(HitProject.self, from: Data(contentsOf: $0)) }
            .sorted { $0.created > $1.created }
    }

    func save(_ p: HitProject) {
        if let i = projects.firstIndex(where: { $0.id == p.id }) { projects[i] = p } else { projects.insert(p, at: 0) }
        let url = Storage.projectsDir.appendingPathComponent("\(p.id.uuidString).json")
        if let d = try? JSONEncoder().encode(p) { try? d.write(to: url, options: .atomic) }
    }

    func delete(_ p: HitProject) {
        projects.removeAll { $0.id == p.id }
        try? FileManager.default.removeItem(at: Storage.projectsDir.appendingPathComponent("\(p.id.uuidString).json"))
        if !projects.contains(where: { $0.fileName == p.fileName }) {
            try? FileManager.default.removeItem(at: Storage.importURL(p.fileName))
        }
    }

    func project(_ id: UUID) -> HitProject? { projects.first { $0.id == id } }

    func update(_ projectID: UUID, clip: ClipPlan) {
        guard var p = project(projectID), let i = p.clips.firstIndex(where: { $0.id == clip.id }) else { return }
        p.clips[i] = clip
        save(p)
    }

    // MARK: Import

    func cancelWork() {
        job?.cancel()
        job = nil
        work = nil
    }

    func importPicked(_ results: [PHPickerResult]) {
        guard let item = results.first?.itemProvider else { return }
        work = WorkState(title: "Importing", stage: "Copying video from Photos…", progress: 0)
        let type = item.hasItemConformingToTypeIdentifier(UTType.movie.identifier) ? UTType.movie.identifier : UTType.video.identifier
        item.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, error in
            var stored: String? = nil
            var failure = error?.localizedDescription
            if let url {
                do { stored = try Storage.store(url, move: false, preferredName: "Video") } catch { failure = error.localizedDescription }
            }
            let name = item.suggestedName ?? "Video"
            Task { @MainActor in
                guard let self else { return }
                if let stored { self.analyze(fileName: stored, title: name) }
                else {
                    self.work = nil
                    self.errorText = "Couldn't import that video. \(failure ?? "")"
                }
            }
        }
    }

    func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let name = try Storage.store(url, move: false)
            analyze(fileName: name, title: url.deletingPathExtension().lastPathComponent)
        } catch {
            errorText = "Couldn't import that file. \(error.localizedDescription)"
        }
    }

    func importLink(_ text: String) {
        let settings = self.settings
        work = WorkState(title: "Getting video", stage: "Reading link…", progress: 0)
        job = Task {
            do {
                let r = try await LinkDownloader.download(text: text, settings: settings) { stage, p in
                    Task { @MainActor in self.work = WorkState(title: "Getting video", stage: stage, progress: p) }
                }
                self.analyze(fileName: r.fileName, title: r.title)
            } catch is CancellationError {
                self.work = nil
            } catch {
                self.work = nil
                self.errorText = error.localizedDescription
            }
        }
    }

    // MARK: Analysis

    func analyze(fileName: String, title: String) {
        let settings = self.settings
        work = WorkState(title: title, stage: "Starting…", progress: 0)
        job = Task {
            do {
                let p = try await Self.runAnalysis(fileName: fileName, title: title, settings: settings) { stage, prog in
                    Task { @MainActor in self.work = WorkState(title: title, stage: stage, progress: prog) }
                }
                self.save(p)
                self.work = nil
                self.openProjectID = p.id
            } catch is CancellationError {
                self.work = nil
            } catch {
                self.work = nil
                self.errorText = error.localizedDescription
            }
            Storage.clearWork()
        }
    }

    nonisolated static func runAnalysis(fileName: String, title: String, settings: AppSettings,
                                        report: @escaping (String, Double) -> Void) async throws -> HitProject {
        let url = Storage.importURL(fileName)
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 3 else { throw AppError.message("This video is too short or can't be read.") }
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard !videoTracks.isEmpty else { throw AppError.message("This file has no video picture.") }
        var notes: [String] = []

        report("Measuring sound and energy…", 0.02)
        let loudness = try await AudioAnalyzer.loudness(url) { p in report("Measuring sound and energy…", 0.02 + 0.13 * p) }
        if loudness == nil { notes.append("This video has no sound, so clips were picked evenly.") }

        var words: [Word] = []
        if loudness != nil {
            report("Listening to the speech…", 0.15)
            do {
                let out = try await Transcriber.transcribe(url, duration: duration, language: settings.speech) { p in
                    report("Listening to the speech… \(Int(p * 100))%", 0.15 + 0.55 * p)
                }
                words = out.words
                notes += out.notes
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                notes.append("Speech: \(error.localizedDescription) Clips were picked by sound and energy.")
            }
        }
        try Task.checkCancellation()

        report("Finding the best moments…", 0.72)
        var poolSettings = MomentSettings()
        poolSettings.maxClips = 12
        poolSettings.minClips = 12
        let pool = MomentFinder.find(words: words, track: loudness, duration: duration, settings: poolSettings)
        var wantedSettings = MomentSettings()
        wantedSettings.maxClips = max(3, min(8, settings.maxClips))
        let wanted = MomentFinder.maxClipsFor(duration: duration, settings: wantedSettings)

        report("Writing hooks, captions and hashtags…", 0.76)
        var engines: [any MomentEngine] = []
        if settings.useApple, let apple = AppleAI.engine { engines.append(apple) }
        if settings.useGroq, let key = Keychain.load(.groqKey), GroqMomentEngine.isPlausibleKey(key) {
            engines.append(GroqMomentEngine(apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines), client: URLSessionHTTP()))
        }
        let input = MomentAIInput(title: title, candidates: pool, wanted: wanted)
        let ai = await MomentEngineChain.run(engines, input: input)
        notes += ai.notes
        var clips = ClipAssembler.assemble(candidates: pool, ai: ai.clips, wanted: wanted)
        if clips.isEmpty { throw AppError.message("No clip-worthy moments were found. Try a longer video.") }

        for i in clips.indices {
            try Task.checkCancellation()
            report("Tracking the speaker for clip \(i + 1) of \(clips.count)…", 0.85 + 0.14 * Double(i) / Double(clips.count))
            clips[i].faceTrack = await FaceTracker.track(url, span: clips[i].span)
            clips[i].captions = settings.defaultCaptions
            clips[i].reframe = settings.defaultReframe
        }
        report("Done", 1)
        return HitProject(title: title, fileName: fileName, duration: duration, created: Date(), words: words,
                          loudness: loudness, clips: clips, engine: ai.engine, notes: notes)
    }

    // MARK: Export

    func fingerprint(_ plan: ClipPlan) -> Data {
        var p = plan
        p.selected = true
        p.writing.writeUp = ""
        p.writing.hashtags = []
        p.writing.reason = ""
        return (try? JSONEncoder().encode(p)) ?? Data()
    }

    /// Exports a clip, or returns the file from an earlier export of the same edit.
    func exportedFile(project: HitProject, plan: ClipPlan, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let fp = fingerprint(plan)
        if let e = exported[plan.id], e.0 == fp, FileManager.default.fileExists(atPath: e.1.path) { return e.1 }
        let url = try await ClipExporter.export(project: project, plan: plan, deadAir: settings.deadAir, progress: progress)
        exported[plan.id] = (fp, url)
        return url
    }
}
