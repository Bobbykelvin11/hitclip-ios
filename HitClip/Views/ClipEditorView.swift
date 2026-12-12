import SwiftUI
import AVKit
import AVFoundation

@MainActor
final class PreviewModel: ObservableObject {
    let player = AVPlayer()
    @Published var loading = false
    @Published var error: String? = nil
    @Published var duration: Double = 0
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
                if let o = loopObserver { NotificationCenter.default.removeObserver(o) }
                loopObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.player.seek(to: .zero)
                        self?.player.play()
                    }
                }
                player.replaceCurrentItem(with: item)
                duration = built.duration
                if keep.seconds.isFinite, keep.seconds > 0, keep.seconds < built.duration {
                    _ = await player.seek(to: keep, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                if wasPlaying || error == nil { player.play() }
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

struct ClipEditorView: View {
    @EnvironmentObject var model: AppModel
    let projectID: UUID
    let clipID: UUID
    @StateObject private var preview = PreviewModel()
    @State private var plan: ClipPlan? = nil
    @State private var showPost = false
    @State private var showCaptions = false
    @State private var exporting: Double? = nil
    @State private var exportTask: Task<Void, Never>? = nil
    @State private var filesItem: URLItems? = nil
    @State private var message: String? = nil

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
            reload()
        }
        .onDisappear { preview.stop() }
        .onChange(of: plan) { newValue in
            guard let newValue else { return }
            model.update(projectID, clip: newValue)
            reload()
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
        .sheet(item: $filesItem) { item in FilesExporter(urls: item.urls) }
        .alert("HitClip", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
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
            }
            .frame(height: 360)
            Form {
                Section {
                    HStack {
                        ScoreBadge(score: plan.wrappedValue.viralScore)
                        Text(plan.wrappedValue.writing.reason).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button { showPost = true } label: { Label("Post", systemImage: "paperplane.fill") }
                            .buttonStyle(.borderedProminent)
                        Spacer()
                        Menu {
                            Button { export(project, plan.wrappedValue, toPhotos: true) } label: { Label("Save to Photos", systemImage: "photo") }
                            Button { export(project, plan.wrappedValue, toPhotos: false) } label: { Label("Save to Files", systemImage: "folder") }
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                    }
                    if let p = exporting {
                        HStack {
                            ProgressView(value: p)
                            Button("Cancel") { exportTask?.cancel(); exporting = nil }.font(.caption)
                        }
                    }
                }
                Section("Hook (first 3 seconds)") {
                    Toggle("Opening hook banner", isOn: plan.engagement.hookBanner)
                    TextField("Hook headline", text: plan.writing.hook, axis: .vertical)
                }
                Section {
                    Toggle("Trim pauses & dead air", isOn: plan.engagement.trimDeadAir)
                    Toggle("Emphasis zooms", isOn: plan.engagement.emphasisZoom)
                    Toggle("Progress bar", isOn: plan.engagement.progressBar)
                    if plan.wrappedValue.engagement.progressBar {
                        Picker("Bar position", selection: plan.engagement.progressAtTop) {
                            Text("Top").tag(true)
                            Text("Bottom").tag(false)
                        }
                        .pickerStyle(.segmented)
                    }
                    Toggle("End comment prompt", isOn: plan.engagement.endPrompt)
                    if plan.wrappedValue.engagement.endPrompt {
                        TextField("End question", text: plan.writing.cta, axis: .vertical)
                    }
                } header: {
                    Text("Engagement edits")
                } footer: {
                    Text("Pauses quieter than \(Int(model.settings.deadAir.threshold)) dB and longer than \(String(format: "%.2f", model.settings.deadAir.minSilence)) s are cut. Zooms are subtle 1.12x punch-ins on the loudest moments.")
                }
                Section("Frame") {
                    Picker("Shape", selection: plan.reframe) {
                        ForEach(ReframeMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                Section {
                    Toggle("Captions", isOn: plan.captions.enabled)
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
                    Text("The word being spoken is highlighted. Captions are cleaned up (no \"um\"/\"uh\", proper capitals); fix any word in Edit caption text.")
                }
            }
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
