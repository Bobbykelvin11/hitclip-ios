import SwiftUI

struct ProjectView: View {
    @EnvironmentObject var model: AppModel
    let projectID: UUID
    @State private var exporting: WorkState? = nil
    @State private var exportTask: Task<Void, Never>? = nil
    @State private var filesItem: URLItems? = nil
    @State private var askWhere = false
    @State private var message: String? = nil

    var project: HitProject? { model.project(projectID) }

    var body: some View {
        Group {
            if let p = project {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(p.title).font(.headline)
                            Text("\(TimeText.short(p.duration)) video • \(p.clips.count) clips • \(p.engine)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !p.notes.isEmpty {
                            DisclosureGroup("Notes (\(p.notes.count))") {
                                ForEach(p.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                    Section {
                        ForEach(p.clips) { clip in
                            HStack(spacing: 10) {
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
                                                ScoreBadge(score: clip.viralScore)
                                                Spacer()
                                                Text("\(TimeText.short(clip.span.start))–\(TimeText.short(clip.span.end)) • \(Int(clip.span.duration.rounded()))s")
                                                    .font(.caption2).foregroundStyle(.secondary)
                                            }
                                            Text(clip.writing.hook).font(.subheadline.weight(.semibold)).lineLimit(2)
                                            Text(clip.writing.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("Best moments (ranked)")
                    } footer: {
                        Text("Tap a clip to preview and edit it, change captions, and post. Tick clips to export several at once.")
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            askWhere = true
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.up.on.square")
                        }
                        .disabled(p.clips.filter(\.selected).isEmpty || exporting != nil)
                    }
                }
                .confirmationDialog("Export \(p.clips.filter(\.selected).count) clips", isPresented: $askWhere, titleVisibility: .visible) {
                    Button("Save to Photos") { batch(p, toPhotos: true) }
                    Button("Save to Files") { batch(p, toPhotos: false) }
                    Button("Cancel", role: .cancel) {}
                }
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
        .alert("Export", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    func batch(_ p: HitProject, toPhotos: Bool) {
        let clips = p.clips.filter(\.selected)
        exportTask = Task {
            var urls: [URL] = []
            do {
                for (i, c) in clips.enumerated() {
                    let label = "Clip \(i + 1) of \(clips.count)"
                    exporting = WorkState(title: "Exporting", stage: label, progress: Double(i) / Double(clips.count))
                    let n = Double(clips.count)
                    let url = try await model.exportedFile(project: p, plan: c) { prog in
                        Task { @MainActor in
                            exporting = WorkState(title: "Exporting", stage: label, progress: (Double(i) + prog) / n)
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
                message = error.localizedDescription
            }
        }
    }
}
