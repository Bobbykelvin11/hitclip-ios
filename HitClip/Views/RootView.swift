import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ClipRoute: Hashable {
    let projectID: UUID
    let clipID: UUID
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var path = NavigationPath()
    @State private var showPicker = false
    @State private var showFiles = false
    @State private var showSettings = false
    @State private var link = ""

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Turn a long video into viral clips")
                            .font(.title3.weight(.bold))
                        Text("HitClip finds the best moments, reframes them to 9:16, adds animated captions, a hook and engagement edits, and writes the post with hashtags.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    Button { showPicker = true } label: {
                        Label("Import from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button { showFiles = true } label: {
                        Label("Import from Files", systemImage: "folder")
                    }
                }
                Section {
                    Picker("After import", selection: $model.importSplit) {
                        Text("Best Moments AI").tag(false)
                        Text("Split into Parts").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if model.importSplit {
                        Picker("Split by", selection: $model.importSplitMode) {
                            ForEach(SplitMode.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        if model.importSplitMode == .parts {
                            Stepper("\(Int(model.importSplitValue)) parts", value: $model.importSplitValue, in: 2...100, step: 1)
                        } else {
                            Stepper("Every \(Int(model.importSplitValue)) s", value: $model.importSplitValue, in: 5...600, step: 5)
                        }
                    }
                } header: {
                    Text("Clipping mode")
                } footer: {
                    Text(model.importSplit
                         ? "Group clipping: the whole video is cut into sized parts, each ready to edit, caption and export. You can also split any video later from its clip list."
                         : "HitClip listens to the video and picks the most viral moments. You can still split it into parts later.")
                }
                Section {
                    TextField("Paste a video link", text: $link)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    HStack {
                        Button {
                            if let s = UIPasteboard.general.string { link = s }
                        } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                        .buttonStyle(.bordered)
                        Spacer()
                        Button {
                            model.importLink(link)
                        } label: { Label("Get Video", systemImage: "arrow.down.circle.fill") }
                        .buttonStyle(.borderedProminent)
                        .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: {
                    Text("Link")
                } footer: {
                    Text("Direct .mp4 / .mov / .m3u8 links download on your iPhone. YouTube, TikTok, Instagram and X links need a Cobalt server in Settings, or save the video to Photos first. Only use videos you own or have permission to use.")
                }
                if !model.projects.isEmpty {
                    Section("Your videos") {
                        ForEach(model.projects) { p in
                            NavigationLink(value: p.id) {
                                HStack(spacing: 12) {
                                    ClipThumb(url: Storage.importURL(p.fileName), time: p.clips.first?.span.start ?? 0)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(p.title).font(.headline).lineLimit(2)
                                        Text("\(p.clips.count) clips • \(TimeText.short(p.duration)) long")
                                            .font(.caption).foregroundStyle(.secondary)
                                        Text(p.created.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .onDelete { idx in
                            for i in idx { model.delete(model.projects[i]) }
                        }
                    }
                }
            }
            .navigationTitle("HitClip")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .navigationDestination(for: UUID.self) { id in ProjectView(projectID: id) }
            .navigationDestination(for: ClipRoute.self) { r in ClipEditorView(projectID: r.projectID, clipID: r.clipID) }
        }
        .sheet(isPresented: $showPicker) {
            VideoPicker { model.importPicked($0) }.ignoresSafeArea()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(model)
        }
        .sheet(isPresented: $showFiles) {
            DocumentPicker(types: DocumentPicker.videoTypes) { url in
                showFiles = false
                model.importFile(url)
            } onCancel: {
                showFiles = false
            }
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            StatusBanner(text: $model.status).animation(.easeInOut, value: model.status)
        }
        .overlay {
            if let w = model.work {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    ProgressCard(title: w.title, stage: w.stage, progress: w.progress) { model.cancelWork() }
                }
            }
        }
        .onChange(of: model.openProjectID) { id in
            if let id {
                path = NavigationPath()
                path.append(id)
                model.openProjectID = nil
                link = ""
            }
        }
        .alert("HitClip", isPresented: Binding(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorText ?? "")
        }
    }
}
