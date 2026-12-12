import SwiftUI
import AVKit
import AVFoundation

@MainActor
final class PreviewModel: ObservableObject {
    let player = AVPlayer()
    @Published var loading = false
    @Published var error: String? = nil
    @Published var duration: Double = 0
    @Published var warning: String? = nil
    /// Set while recording a voiceover: called at the end instead of looping.
    var onReachEnd: (() -> Void)? = nil
    private var loopObserver: NSObjectProtocol?
    private var buildTask: Task<Void, Never>?

    init() {
        player.actionAtItemEnd = .none
    }

    func load(project: HitProject, plan: ClipPlan, deadAir: DeadAirSettings) {
        buildTask?.cancel()
        buildTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)   // let quick toggles settle
            if Task.isCancelled { return }
            loading = true
            defer { loading = false }
            do {
                let built = try await ClipBuilder.build(project: project, plan: plan, deadAir: deadAir)
                if Task.isCancelled { return }
                let keep = player.currentTime()
                let wasPlaying = player.rate > 0
                let item = AVPlayerItem(asset: built.composition)
                item.videoComposition = built.videoComposition
                item.audioMix = built.audioMix
                item.audioTimePitchAlgorithm = .spectral
                warning = built.warnings.isEmpty ? nil : built.warnings.joined(separator: "\n")
                if let o = loopObserver { NotificationCenter.default.removeObserver(o) }
                loopObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        if let end = self.onReachEnd {
                            end()
                        } else {
                            self.player.seek(to: .zero)
                            self.player.play()
                        }
                    }
                }
                player.replaceCurrentItem(with: item)
                duration = built.duration
                if keep.seconds.isFinite, keep.seconds > 0, keep.seconds < built.duration {
                    _ = await player.seek(to: keep, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                if onReachEnd == nil && (wasPlaying || error == nil) { player.play() }
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func stop() {
        buildTask?.cancel()
        player.pause()
    }
}

enum EditorTab: String, CaseIterable {
    case edit = "Edit", audio = "Audio & Voiceover", text = "Captions"
}

struct ClipEditorView: View {
    @EnvironmentObject var model: AppModel
    let projectID: UUID
    let clipID: UUID
    @StateObject private var preview = PreviewModel()
    @StateObject private var recorder = VoiceRecorder()
    @State private var plan: ClipPlan? = nil
    @State private var tab: EditorTab = .edit
    @State private var showPost = false
    @State private var showCaptions = false
    @State private var exporting: Double? = nil
    @State private var exportTask: Task<Void, Never>? = nil
    @State private var filesItem: URLItems? = nil
    @State private var message: String? = nil
    @State private var pickSound = false
    @State private var muteWhileRecording = true
    @State private var confirmDeleteVO = false

    var project: HitProject? { model.project(projectID) }

    var body: some View {
        Group {
            if let project, let binding = Binding($plan) {
                editor(project, plan: binding)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(plan.map { "Clip #\($0.rank)" } ?? "Clip")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if plan == nil, let p = project { plan = p.clips.first { $0.id == clipID } }
            recorder.sync(plan?.studio.audio.voiceover)
            reload()
        }
        .onDisappear {
            if recorder.state.isRecording { stopRecording() }
            preview.stop()
        }
        .onChange(of: plan) { newValue in
            guard let newValue else { return }
            model.update(projectID, clip: newValue)
            if !recorder.state.isRecording { reload() }
        }
        .sheet(isPresented: $showPost) {
            if let project, let binding = Binding($plan) {
                PostSheet(project: project, plan: binding).environmentObject(model)
            }
        }
        .sheet(isPresented: $showCaptions) {
            if let project, let binding = Binding($plan) {
                CaptionEditor(project: project, plan: binding, deadAir: model.settings.deadAir)
            }
        }
        .sheet(isPresented: $pickSound) {
            DocumentPicker(types: DocumentPicker.audioTypes) { url in
                pickSound = false
                if let m = model.importSound(url) {
                    plan?.studio.audio.musicFile = m.file
                    plan?.studio.audio.musicName = m.name
                }
            } onCancel: { pickSound = false }
            .ignoresSafeArea()
        }
        .sheet(item: $filesItem) { item in FilesExporter(urls: item.urls) }
        .alert("HitClip", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
        .alert("Microphone", isPresented: Binding(get: { recorder.error != nil }, set: { if !$0 { recorder.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(recorder.error ?? "") }
    }

    func ratio(_ p: ClipPlan) -> CGFloat? {
        p.reframe == .original ? nil : CGFloat(9.0 / 16.0)
    }

    func reload() {
        guard let project, let plan else { return }
        preview.load(project: project, plan: plan, deadAir: model.settings.deadAir)
    }

    @ViewBuilder
    func editor(_ project: HitProject, plan: Binding<ClipPlan>) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                VideoPlayer(player: preview.player)
                    .aspectRatio(ratio(plan.wrappedValue), contentMode: .fit)
                if preview.loading { ProgressView().tint(.white) }
                if let e = preview.error {
                    Text(e).font(.caption).foregroundStyle(.white).padding().multilineTextAlignment(.center)
                }
                if recorder.state.isRecording {
                    VStack {
                        HStack(spacing: 6) {
                            Circle().fill(Color.red).frame(width: 10, height: 10)
                            Text("REC " + TimeText.short(recorder.elapsed)).font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.black.opacity(0.6), in: Capsule())
                        .padding(8)
                        Spacer()
                    }
                }
            }
            .frame(height: 340)
            Picker("Section", selection: $tab) {
                ForEach(EditorTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 6)
            Form {
                if let w = preview.warning {
                    Section {
                        Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    }
                }
                switch tab {
                case .edit: editSections(project, plan: plan)
                case .audio: audioSections(plan: plan)
                case .text: captionSections(plan: plan)
                }
            }
        }
    }

    // MARK: Edit tab

    @ViewBuilder
    func editSections(_ project: HitProject, plan: Binding<ClipPlan>) -> some View {
        let p = plan.wrappedValue
        let finished = preview.duration > 0 ? preview.duration
            : p.finishedDuration(timeline: ClipTimeline.build(plan: p, words: project.words, loudness: project.loudness, deadAir: model.settings.deadAir).duration)
        let bytes = SplitSize.estimatedBytes(sourceBytes: Int64(Storage.fileSize(Storage.importURL(project.fileName))),
                                             sourceDuration: project.duration, clipDuration: finished)
        Section {
            HStack {
                if p.origin == .ai { ScoreBadge(score: p.viralScore) }
                Text(p.writing.reason).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                stat("Length", String(format: "%.1f s", finished))
                stat("Est. size", SplitSize.label(bytes: bytes))
                stat("Speed", SpeedControl.label(p.studio.speed))
            }
            Text("\(Timecode.string(p.span.start)) – \(Timecode.string(p.span.end))")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack {
                Button { showPost = true } label: { Label("Post", systemImage: "paperplane.fill") }
                    .buttonStyle(.borderedProminent)
                Spacer()
                Menu {
                    Button { export(project, p, toPhotos: true) } label: { Label("Save to Photos", systemImage: "photo") }
                    Button { export(project, p, toPhotos: false) } label: { Label("Save to Files", systemImage: "folder") }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
            }
            if let e = exporting {
                HStack {
                    ProgressView(value: e)
                    Button("Cancel") { exportTask?.cancel(); exporting = nil }.font(.caption)
                }
            }
        }
        Section {
            Picker("Framing", selection: plan.reframe) {
                ForEach(ReframeMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if p.reframe == .splitScreen {
                VStack(alignment: .leading) {
                    Text("Top panel: Speaker A (left half) ← focus →").font(.caption).foregroundStyle(.secondary)
                    Slider(value: plan.studio.focusA, in: 0...1)
                }
                VStack(alignment: .leading) {
                    Text("Bottom panel: Speaker B (right half) ← focus →").font(.caption).foregroundStyle(.secondary)
                    Slider(value: plan.studio.focusB, in: 0...1)
                }
                Toggle("Swap top / bottom speakers", isOn: plan.studio.swapSpeakers)
            }
        } header: {
            Text("Frame")
        } footer: {
            Text(frameFooter(p.reframe))
        }
        Section {
            HStack {
                Text("Speed")
                Spacer()
                Text(SpeedControl.label(p.studio.speed)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: plan.studio.speed, in: SpeedControl.range, step: 0.05)
            HStack {
                ForEach(SpeedControl.presets, id: \.self) { s in
                    Button(SpeedControl.label(s)) { plan.wrappedValue.studio.speed = s }
                        .buttonStyle(.bordered)
                        .tint(abs(p.studio.speed - s) < 0.001 ? Color.accentColor : Color.gray)
                        .font(.caption2)
                }
            }
        } header: {
            Text("Speed (0.5x – 2.0x)")
        }
        Section("Hook (first 3 seconds)") {
            Toggle("Hook title banner", isOn: plan.engagement.hookBanner)
            TextField("Hook headline", text: plan.writing.hook, axis: .vertical)
        }
        Section {
            Toggle("Dead-air / silence cut-out", isOn: plan.engagement.trimDeadAir)
            Toggle("Dynamic punch-in zooms", isOn: plan.engagement.emphasisZoom)
            Toggle("Pro Color Punch", isOn: plan.studio.colorPunch)
            Toggle("Retention progress bar", isOn: plan.engagement.progressBar)
            if p.engagement.progressBar {
                Picker("Bar position", selection: plan.engagement.progressAtTop) {
                    Text("Top").tag(true)
                    Text("Bottom").tag(false)
                }
                .pickerStyle(.segmented)
            }
            Toggle("End comment prompt", isOn: plan.engagement.endPrompt)
            if p.engagement.endPrompt {
                TextField("End question", text: plan.writing.cta, axis: .vertical)
            }
        } header: {
            Text("Pro edits")
        } footer: {
            Text("Pauses quieter than \(Int(model.settings.deadAir.threshold)) dB and longer than \(String(format: "%.2f", model.settings.deadAir.minSilence)) s are cut. Zooms are subtle 1.12x punch-ins on the loudest moments. Color Punch adds a little contrast and vibrance without changing skin tones.")
        }
    }

    func frameFooter(_ m: ReframeMode) -> String {
        switch m {
        case .track: return "Follows the speaker's face and crops to a full 9:16 picture."
        case .splitScreen: return "For podcasts, interviews and reactions filmed side by side: the left person goes on top, the right person below, each filling half of the 9:16 frame."
        case .blurFill: return "Keeps the whole picture and fills the 9:16 frame with a soft blurred copy behind it."
        case .original: return "Keeps the video's own shape."
        }
    }

    func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.bold)).monospacedDigit()
        }
    }

    // MARK: Audio tab

    @ViewBuilder
    func audioSections(plan: Binding<ClipPlan>) -> some View {
        let a = plan.wrappedValue.studio.audio
        Section {
            if recorder.state.isRecording {
                HStack {
                    Image(systemName: "mic.fill").foregroundStyle(.red)
                    Text(TimeText.short(recorder.elapsed) + String(format: ".%01d", Int((recorder.elapsed * 10).truncatingRemainder(dividingBy: 10))))
                        .font(.title3.weight(.bold).monospacedDigit())
                    Spacer()
                }
                ProgressView(value: recorder.level)
                    .tint(recorder.level > 0.85 ? .red : .green)
                Button(role: .destructive) { stopRecording() } label: {
                    Label("Stop & Save", systemImage: "stop.circle.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button("Cancel take") {
                    recorder.cancel(previous: plan.wrappedValue.studio.audio.voiceover)
                    preview.onReachEnd = nil
                    preview.player.pause()
                    preview.player.isMuted = false
                }
            } else if let take = a.voiceover {
                HStack {
                    Image(systemName: "waveform").foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading) {
                        Text(String(format: "Voiceover %.1f s", take.duration)).font(.subheadline.weight(.semibold))
                        Text("Starts at \(Timecode.string(take.startAt)) • recorded \(take.recorded.formatted(date: .omitted, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button { previewVoiceover(take) } label: { Label("Preview", systemImage: "play.fill") }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button { startRecording() } label: { Label("Re-record", systemImage: "arrow.counterclockwise") }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button(role: .destructive) { confirmDeleteVO = true } label: { Label("Delete", systemImage: "trash") }
                        .buttonStyle(.bordered)
                }
                .confirmationDialog("Delete this voiceover?", isPresented: $confirmDeleteVO, titleVisibility: .visible) {
                    Button("Delete Voiceover", role: .destructive) {
                        if let old = plan.wrappedValue.studio.audio.removeVoiceover() { model.deleteVoiceoverFile(old) }
                        recorder.sync(nil)
                        model.status = "Voiceover deleted"
                    }
                }
            } else {
                Button { startRecording() } label: {
                    Label("Record Voiceover", systemImage: "mic.circle.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            if !recorder.state.isRecording {
                Toggle("Mute clip while recording", isOn: $muteWhileRecording)
            }
        } header: {
            Text("Voiceover (optional)")
        } footer: {
            Text("Totally optional — skip it and export as normal, or come back any time to talk over this clip. Recording starts from where the preview is paused (scrub first to start later) and the clip plays while you talk. Use earphones to hear the clip without it leaking into the mic.")
        }
        Section {
            Picker("Original sound", selection: plan.studio.audio.voiceEffect) {
                ForEach(VoicePreset.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Voiceover", selection: plan.studio.audio.voiceoverEffect) {
                ForEach(VoicePreset.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        } header: {
            Text("Change sound / voice effect")
        } footer: {
            Text("Studio Clarity = clean broadcast EQ • Podcast Warm = fuller low end • Deep Voice / High Pitch shift the pitch without changing the timing • Radio / Lo-Fi = phone-speaker sound. Processed on your iPhone.")
        }
        Section {
            if let name = a.musicName ?? a.musicFile {
                HStack {
                    Image(systemName: "music.note").foregroundStyle(Color.accentColor)
                    Text(name).lineLimit(1)
                    Spacer()
                    Button("Remove", role: .destructive) {
                        plan.wrappedValue.studio.audio.musicFile = nil
                        plan.wrappedValue.studio.audio.musicName = nil
                    }
                    .font(.caption)
                }
                Picker("Use it to", selection: plan.studio.audio.musicMode) {
                    ForEach(MusicMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Button { pickSound = true } label: { Label("Pick another sound", systemImage: "folder") }
            } else {
                Button { pickSound = true } label: { Label("Add sound / music from Files", systemImage: "music.note.list") }
            }
        } header: {
            Text("Replace or mix background sound")
        } footer: {
            Text(".mp3, .m4a or .wav from Files. Short sounds loop to fill the clip and fade out at the end. Only use music you have the rights to post.")
        }
        Section {
            mixerRow("Original audio", value: plan.studio.audio.originalVolume, range: AudioMixMath.originalRange,
                     disabled: a.originalMuted || (a.hasMusic && a.musicMode == .replace))
            Toggle("Mute original audio", isOn: plan.studio.audio.originalMuted)
            mixerRow("Voiceover", value: plan.studio.audio.voiceoverVolume, range: AudioMixMath.voiceoverRange, disabled: !a.hasVoiceover)
            mixerRow("Added sound / music", value: plan.studio.audio.musicVolume, range: AudioMixMath.musicRange, disabled: !a.hasMusic)
            Toggle("Auto-Duck under voiceover", isOn: plan.studio.audio.autoDuck)
        } header: {
            Text("Audio mixer")
        } footer: {
            Text("Auto-Duck lowers the original sound to \(Int(AudioMixMath.duckOriginalFactor * 100))% and music to \(Int(AudioMixMath.duckMusicFactor * 100))% only while your voiceover is talking. Voiceover can go up to 150%.")
        }
    }

    func mixerRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, disabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: 0.05)
        }
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    func startRecording() {
        let current = preview.player.currentTime().seconds
        let total = preview.duration
        let startAt = (current.isFinite && current > 0 && current < total - 0.5) ? current : 0
        Task {
            preview.player.pause()
            if muteWhileRecording { preview.player.isMuted = true }
            _ = await preview.player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            if await recorder.start(at: startAt) {
                preview.onReachEnd = { stopRecording() }
                preview.player.play()
            } else {
                preview.player.isMuted = false
            }
        }
    }

    func stopRecording() {
        preview.onReachEnd = nil
        preview.player.pause()
        preview.player.isMuted = false
        let total = preview.duration > 0 ? preview.duration : 600
        if let take = recorder.stop(clipDuration: total) {
            if var p = plan {
                if let old = p.studio.audio.setVoiceover(take) { model.deleteVoiceoverFile(old) }
                plan = p
            }
            model.status = String(format: "Voiceover saved (%.1f s)", take.duration)
        } else {
            recorder.sync(plan?.studio.audio.voiceover)
            model.status = "That take was too short — tap Record and talk a little longer."
        }
    }

    func previewVoiceover(_ take: VoiceoverTake) {
        preview.player.isMuted = false
        Task {
            _ = await preview.player.seek(to: CMTime(seconds: take.startAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            preview.player.play()
        }
    }

    // MARK: Captions tab

    @ViewBuilder
    func captionSections(plan: Binding<ClipPlan>) -> some View {
        Section {
            Toggle("Word-highlighted captions", isOn: plan.captions.enabled)
            if plan.wrappedValue.captions.enabled {
                Picker("Style", selection: plan.captions.style) {
                    ForEach(CaptionStyle.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                VStack(alignment: .leading) {
                    Text("Size").font(.caption).foregroundStyle(.secondary)
                    Slider(value: plan.captions.size, in: 0.6...1.6)
                }
                VStack(alignment: .leading) {
                    Text("Position (top ↔ bottom)").font(.caption).foregroundStyle(.secondary)
                    Slider(value: plan.captions.positionY, in: 0.2...0.88)
                }
                Toggle("ALL CAPS", isOn: plan.captions.uppercase)
                Button { showCaptions = true } label: { Label("Edit caption text", systemImage: "character.cursor.ibeam") }
            }
        } header: {
            Text("Animated captions")
        } footer: {
            Text("The word being spoken is highlighted. Captions are cleaned up (no \"um\"/\"uh\", proper capitals); fix any word in Edit caption text. Speech language (US / Nigeria / UK English) is in Settings.")
        }
    }

    func export(_ project: HitProject, _ plan: ClipPlan, toPhotos: Bool) {
        exporting = 0
        exportTask = Task {
            do {
                let url = try await model.exportedFile(project: project, plan: plan) { p in
                    Task { @MainActor in if exporting != nil { exporting = p } }
                }
                exporting = nil
                if toPhotos {
                    message = try await PhotosSaver.save([url], useAlbum: model.settings.saveToAlbum)
                } else {
                    filesItem = URLItems(urls: [url])
                }
            } catch is CancellationError {
                exporting = nil
            } catch {
                exporting = nil
                message = error.localizedDescription
            }
        }
    }
}

/// Lists the caption lines so any word can be fixed before export.
struct CaptionEditor: View {
    let project: HitProject
    @Binding var plan: ClipPlan
    let deadAir: DeadAirSettings
    @Environment(\.dismiss) private var dismiss
    @State private var pages: [CaptionPage] = []
    @State private var texts: [String] = []

    var body: some View {
        NavigationStack {
            List {
                if pages.isEmpty {
                    Text("No speech was found in this clip, so there are no captions to edit.").foregroundStyle(.secondary)
                }
                ForEach(pages.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(TimeText.short(pages[i].start) + String(format: ".%01d", Int((pages[i].start * 10).truncatingRemainder(dividingBy: 10))))
                            .font(.caption2).foregroundStyle(.secondary)
                        TextField("Caption", text: $texts[i])
                    }
                }
            }
            .navigationTitle("Caption text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        plan.captionEdits = [:]
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        var edits: [Int: String] = [:]
                        for i in pages.indices where texts[i] != pages[i].text { edits[i] = texts[i] }
                        plan.captionEdits = edits
                        dismiss()
                    }
                }
            }
            .onAppear {
                pages = ClipTimeline.basePages(plan: plan, words: project.words, loudness: project.loudness, deadAir: deadAir)
                texts = pages.indices.map { plan.captionEdits[$0] ?? pages[$0].text }
            }
        }
    }
}
