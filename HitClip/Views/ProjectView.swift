import SwiftUI
import UniformTypeIdentifiers

struct ProjectView: View {
    @EnvironmentObject var model: AppModel
    let projectID: UUID
    @State private var exporting: WorkState? = nil
    @State private var exportTask: Task<Void, Never>? = nil
    @State private var filesItem: URLItems? = nil
    @State private var askWhere = false
    @State private var message: String? = nil
    @State private var showBatch = false
    @State private var showSplit = false

    var project: HitProject? { model.project(projectID) }

    var body: some View {
        Group {
            if let p = project {
                list(p)
            } else {
                Text("This video was removed.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Clips")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if let w = exporting {
                ZStack {
                    Color.black.opacity(0.3).ignoresSafeArea()
                    ProgressCard(title: w.title, stage: w.stage, progress: w.progress) {
                        exportTask?.cancel()
                        exporting = nil
                    }
                }
            }
        }
        .sheet(item: $filesItem) { item in FilesExporter(urls: item.urls) }
        .sheet(isPresented: $showBatch) {
            if let p = project {
                BatchEditSheet(count: p.clips.filter(\.selected).count) { edit in
                    model.batchApply(projectID, edit: edit)
                }
                .environmentObject(model)
            }
        }
        .sheet(isPresented: $showSplit) {
            if let p = project {
                SplitPartsSheet(project: p) { mode, value, replace in
                    model.splitIntoParts(projectID, mode: mode, value: value, replace: replace)
                }
            }
        }
        .alert("Export", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    @ViewBuilder
    func list(_ p: HitProject) -> some View {
        let sourceBytes = Int64(Storage.fileSize(Storage.importURL(p.fileName)))
        let selectedCount = p.clips.filter(\.selected).count
        let allSelected = !p.clips.isEmpty && selectedCount == p.clips.count
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(p.title).font(.headline)
                    Text("\(TimeText.short(p.duration)) video • \(p.clips.count) clips • \(p.engine)")
                        .font(.caption).foregroundStyle(.secondary)
                    if sourceBytes > 0 {
                        Text("Source \(SplitSize.label(bytes: sourceBytes)) • \(String(format: "%.1f", SplitSize.bitrate(sourceBytes: sourceBytes, sourceDuration: p.duration) / 1_000_000)) Mbps")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Button { showSplit = true } label: {
                    Label("Split into Parts / Interval…", systemImage: "square.split.2x1")
                }
                if !p.notes.isEmpty {
                    DisclosureGroup("Notes (\(p.notes.count))") {
                        ForEach(p.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            Section {
                ForEach(p.clips) { clip in
                    row(p, clip, sourceBytes: sourceBytes)
                }
                .onDelete { idx in model.removeClips(p.id, at: idx) }
            } header: {
                HStack {
                    Text(p.clips.contains { $0.origin == .split } ? "Clips" : "Best moments (ranked)")
                    Spacer()
                    Button(allSelected ? "Select None" : "Select All") { model.toggleSelectAll(p.id) }
                        .font(.caption.weight(.semibold))
                        .textCase(nil)
                }
            } footer: {
                Text("Each card shows its exact start–end timecodes, finished length and estimated file size (from the source bitrate). Tick clips, then Batch Edit or Export All Selected. Swipe left to remove a clip.")
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                Button { showBatch = true } label: {
                    Label("Batch Edit (\(selectedCount))", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(selectedCount == 0)
                Button { askWhere = true } label: {
                    Label("Export All (\(selectedCount))", systemImage: "square.and.arrow.up.on.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedCount == 0 || exporting != nil)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .confirmationDialog("Export \(selectedCount) clips", isPresented: $askWhere, titleVisibility: .visible) {
            Button("Save to Photos") { batch(p, toPhotos: true) }
            Button("Save to Files") { batch(p, toPhotos: false) }
            Button("Cancel", role: .cancel) {}
        }
    }

    func row(_ p: HitProject, _ clip: ClipPlan, sourceBytes: Int64) -> some View {
        let tl = ClipTimeline.build(plan: clip, words: p.words, loudness: p.loudness, deadAir: model.settings.deadAir)
        let finished = clip.finishedDuration(timeline: tl.duration)
        let bytes = SplitSize.estimatedBytes(sourceBytes: sourceBytes, sourceDuration: p.duration, clipDuration: finished)
        return HStack(spacing: 10) {
            Button {
                var c = clip
                c.selected.toggle()
                model.update(p.id, clip: c)
            } label: {
                Image(systemName: clip.selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(clip.selected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            NavigationLink(value: ClipRoute(projectID: p.id, clipID: clip.id)) {
                HStack(spacing: 12) {
                    ClipThumb(url: Storage.importURL(p.fileName), time: clip.span.start)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("#\(clip.rank)").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                            if clip.origin == .ai { ScoreBadge(score: clip.viralScore) }
                            Spacer()
                            Text(SplitSize.label(bytes: bytes))
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                        Text(clip.writing.hook).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text("\(Timecode.string(clip.span.start)) – \(Timecode.string(clip.span.end))")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        Text(details(clip, finished: finished))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
    }

    func details(_ c: ClipPlan, finished: Double) -> String {
        var parts = [String(format: "%.1f s", finished), c.reframe.label]
        if abs(c.studio.speed - 1) > 0.001 { parts.append(SpeedControl.label(c.studio.speed)) }
        if c.studio.audio.hasVoiceover { parts.append("🎙 Voiceover") }
        if c.studio.audio.hasMusic { parts.append("♪ Sound") }
        if c.studio.audio.voiceEffect != .original { parts.append(c.studio.audio.voiceEffect.label) }
        return parts.joined(separator: " • ")
    }

    func batch(_ p: HitProject, toPhotos: Bool) {
        let clips = p.clips.filter(\.selected)
        exportTask = Task {
            var urls: [URL] = []
            do {
                for (i, c) in clips.enumerated() {
                    let label = "Clip \(i + 1) of \(clips.count)"
                    exporting = WorkState(title: "Exporting all selected", stage: label, progress: Double(i) / Double(clips.count))
                    let n = Double(clips.count)
                    let url = try await model.exportedFile(project: p, plan: c) { prog in
                        Task { @MainActor in
                            exporting = WorkState(title: "Exporting all selected", stage: label, progress: (Double(i) + prog) / n)
                        }
                    }
                    urls.append(url)
                }
                exporting = nil
                if toPhotos {
                    message = try await PhotosSaver.save(urls, useAlbum: model.settings.saveToAlbum)
                } else {
                    filesItem = URLItems(urls: urls)
                }
            } catch is CancellationError {
                exporting = nil
            } catch {
                exporting = nil
                message = (urls.isEmpty ? "" : "\(urls.count) clips finished before the error (they're in Files > HitClip > Clips). ") + error.localizedDescription
            }
        }
    }
}

/// Group clipping: cut the whole video into N parts or every N seconds.
struct SplitPartsSheet: View {
    let project: HitProject
    var onSplit: (SplitMode, Double, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode: SplitMode = .interval
    @State private var parts: Double = 5
    @State private var interval: Double = 60
    @State private var replace = false

    var value: Double { mode == .parts ? parts : interval }

    var body: some View {
        let spans = SplitPlanner.spans(mode: mode, value: value, duration: project.duration)
        let bytes = Int64(Storage.fileSize(Storage.importURL(project.fileName)))
        let first = spans.first?.duration ?? 0
        NavigationStack {
            Form {
                Section {
                    Picker("Split by", selection: $mode) {
                        ForEach(SplitMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if mode == .parts {
                        Stepper("\(Int(parts)) parts", value: $parts, in: 2...100, step: 1)
                    } else {
                        Stepper("Every \(Int(interval)) s", value: $interval, in: 5...600, step: 5)
                        HStack {
                            ForEach([15.0, 30, 60, 90, 180], id: \.self) { s in
                                Button("\(Int(s))s") { interval = s }
                                    .buttonStyle(.bordered)
                                    .tint(interval == s ? Color.accentColor : Color.gray)
                                    .font(.caption)
                            }
                        }
                    }
                } footer: {
                    Text("Tip: 15 s for Stories, 30–60 s for TikTok / Reels / Shorts, 90–180 s for longer posts.")
                }
                Section("Preview") {
                    LabeledContent("Parts", value: "\(spans.count)")
                    LabeledContent("Each part", value: String(format: "≈ %.1f s", first))
                    LabeledContent("Each size", value: SplitSize.label(bytes: SplitSize.estimatedBytes(sourceBytes: bytes, sourceDuration: project.duration, clipDuration: first)))
                    if first > AppModel.maxTrackedPart {
                        Text("Parts longer than 3 minutes use a centred 9:16 frame (no face tracking) to keep it fast.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Toggle("Replace the current clips", isOn: $replace)
                } footer: {
                    Text(replace ? "The current clips (and their edits) are removed." : "The parts are added after the current clips.")
                }
            }
            .navigationTitle("Split into Parts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Make \(spans.count) Parts") {
                        onSplit(mode, value, replace)
                        dismiss()
                    }
                    .disabled(spans.isEmpty)
                }
            }
        }
    }
}

/// One edit applied to every ticked clip.
struct BatchEditSheet: View {
    @EnvironmentObject var model: AppModel
    let count: Int
    var onApply: (BatchEdit) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var doFrame = false
    @State private var frame: ReframeMode = .track
    @State private var doCaptions = false
    @State private var captions = true
    @State private var doStyle = false
    @State private var style: CaptionStyle = .boldPop
    @State private var doHook = false
    @State private var hook = true
    @State private var doColor = false
    @State private var color = true
    @State private var doDeadAir = false
    @State private var deadAir = true
    @State private var doZoom = false
    @State private var zoom = true
    @State private var doBar = false
    @State private var bar = true
    @State private var doSpeed = false
    @State private var speed = 1.0
    @State private var doVoice = false
    @State private var voice: VoicePreset = .studioClarity
    @State private var doMusic = false
    @State private var music: (file: String, name: String)? = nil
    @State private var musicMode: MusicMode = .mix
    @State private var musicVolume = 0.35
    @State private var pickSound = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Change framing", isOn: $doFrame)
                    if doFrame {
                        Picker("Framing", selection: $frame) {
                            ForEach(ReframeMode.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                    Toggle("Change speed", isOn: $doSpeed)
                    if doSpeed {
                        Picker("Speed", selection: $speed) {
                            ForEach(SpeedControl.presets, id: \.self) { Text(SpeedControl.label($0)).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                } header: { Text("Picture") }
                Section("Edits (on / off for all)") {
                    pair("Captions", $doCaptions, $captions)
                    Toggle("Caption style", isOn: $doStyle)
                    if doStyle {
                        Picker("Style", selection: $style) {
                            ForEach(CaptionStyle.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                    pair("Hook title banner", $doHook, $hook)
                    pair("Pro Color Punch", $doColor, $color)
                    pair("Dead-air cut-out", $doDeadAir, $deadAir)
                    pair("Punch-in zooms", $doZoom, $zoom)
                    pair("Retention progress bar", $doBar, $bar)
                }
                Section {
                    Toggle("Change voice / sound effect", isOn: $doVoice)
                    if doVoice {
                        Picker("Effect", selection: $voice) {
                            ForEach(VoicePreset.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                    Toggle("Background sound / music", isOn: $doMusic)
                    if doMusic {
                        Button { pickSound = true } label: {
                            Label(music?.name ?? "Pick a sound from Files (.mp3 .m4a .wav)", systemImage: "music.note")
                        }
                        if music != nil {
                            Picker("Use it to", selection: $musicMode) {
                                ForEach(MusicMode.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            VStack(alignment: .leading) {
                                Text("Music volume \(Int(musicVolume * 100))%").font(.caption).foregroundStyle(.secondary)
                                Slider(value: $musicVolume, in: 0...1)
                            }
                            Button("Use no sound (remove)", role: .destructive) { music = nil }
                        } else {
                            Text("With no sound picked, music is removed from the selected clips.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("Sound") }
            }
            .navigationTitle("Batch Edit \(count) Clips")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        onApply(edit)
                        dismiss()
                    }
                    .disabled(edit.isEmpty || count == 0)
                }
            }
            .sheet(isPresented: $pickSound) {
                DocumentPicker(types: DocumentPicker.audioTypes) { url in
                    pickSound = false
                    if let m = model.importSound(url) { music = m }
                } onCancel: { pickSound = false }
                .ignoresSafeArea()
            }
        }
    }

    func pair(_ title: String, _ include: Binding<Bool>, _ value: Binding<Bool>) -> some View {
        HStack {
            Toggle(title, isOn: include)
            if include.wrappedValue {
                Picker("", selection: value) {
                    Text("On").tag(true)
                    Text("Off").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 110)
            }
        }
    }

    var edit: BatchEdit {
        var e = BatchEdit()
        if doFrame { e.reframe = frame }
        if doCaptions { e.captionsEnabled = captions }
        if doStyle { e.captionStyle = style }
        if doHook { e.hookBanner = hook }
        if doColor { e.colorPunch = color }
        if doDeadAir { e.trimDeadAir = deadAir }
        if doZoom { e.emphasisZoom = zoom }
        if doBar { e.progressBar = bar }
        if doSpeed { e.speed = speed }
        if doVoice { e.voiceEffect = voice }
        if doMusic {
            if let m = music {
                e.music = .some(m)
                e.musicMode = musicMode
                e.musicVolume = musicVolume
            } else {
                e.music = .some(nil)
            }
        }
        return e
    }
}
