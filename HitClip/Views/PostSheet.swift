import SwiftUI
import UIKit

struct PostSheet: View {
    @EnvironmentObject var model: AppModel
    let project: HitProject
    @Binding var plan: ClipPlan
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var tagLine = ""
    @State private var busy: String? = nil
    @State private var progress: Double = 0
    @State private var share: URLItems? = nil
    @State private var message: String? = nil
    @State private var channels: [PostizAPI.Channel] = []
    @State private var picked: Set<String> = []
    @State private var whenMode = 0
    @State private var scheduleDate = Date().addingTimeInterval(3600)
    @State private var hookPlatforms: Set<SocialPlatform> = Set(SocialPlatform.allCases)
    @State private var sendVideo = true

    var hasPostiz: Bool { Keychain.has(.postizKey) }
    var hasWebhook: Bool { !model.settings.webhookURL.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $plan.writing.writeUp)
                        .frame(minHeight: 140)
                    TextField("#hashtags", text: $tagLine, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: tagLine) { v in
                            let tags = PostText.parseTags(v)
                            if tags != plan.writing.hashtags { plan.writing.hashtags = tags }
                        }
                    Button {
                        UIPasteboard.general.string = plan.postText
                        message = "Caption and hashtags copied."
                    } label: {
                        Label("Copy Caption & Hashtags", systemImage: "doc.on.doc")
                    }
                } header: {
                    Text("Write-up")
                } footer: {
                    Text("\(plan.writing.hashtags.count) hashtags • \(plan.postText.count) characters")
                }

                Section {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(SocialPlatform.allCases, id: \.self) { p in
                            Button { quickPost(p) } label: {
                                Label(p.label, systemImage: icon(p))
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(color(p))
                        }
                    }
                    .padding(.vertical, 4)
                    .disabled(busy != nil)
                    Button { saveAndOpen() } label: {
                        Label("Save to Photos & open TikTok", systemImage: "arrow.up.forward.app")
                    }
                    .disabled(busy != nil)
                } header: {
                    Text("Post")
                } footer: {
                    Text("Each button exports the clip, copies the write-up and hashtags, and opens the share sheet: pick the app, then paste the caption.")
                }

                if hasPostiz {
                    Section {
                        if channels.isEmpty {
                            Button("Load connected accounts") { loadChannels() }
                        }
                        ForEach(channels) { ch in
                            Toggle(isOn: Binding(get: { picked.contains(ch.id) }, set: { on in
                                if on { picked.insert(ch.id) } else { picked.remove(ch.id) }
                            })) {
                                Label("\(ch.name) (\(ch.platform?.label ?? ch.identifier))", systemImage: ch.platform.map(icon) ?? "person.crop.circle")
                            }
                        }
                        Picker("When", selection: $whenMode) {
                            Text("Now").tag(0)
                            Text("Schedule").tag(1)
                            Text("Draft").tag(2)
                        }
                        .pickerStyle(.segmented)
                        if whenMode == 1 {
                            DatePicker("Post at", selection: $scheduleDate, in: Date()...)
                        }
                        Button { postizPost() } label: { Label("Post via Postiz", systemImage: "paperplane.circle.fill") }
                            .disabled(picked.isEmpty || busy != nil)
                    } header: {
                        Text("Direct posting (Postiz)")
                    } footer: {
                        Text("Postiz posts to the accounts you linked inside Postiz, using its approved apps.")
                    }
                }

                if hasWebhook {
                    Section("Direct posting (Webhook)") {
                        ForEach(SocialPlatform.allCases, id: \.self) { p in
                            Toggle(p.label, isOn: Binding(get: { hookPlatforms.contains(p) }, set: { on in
                                if on { hookPlatforms.insert(p) } else { hookPlatforms.remove(p) }
                            }))
                        }
                        Toggle("Send the video file", isOn: $sendVideo)
                        Button { webhookPost() } label: { Label("Send to webhook", systemImage: "bolt.horizontal.circle") }
                            .disabled(hookPlatforms.isEmpty || busy != nil)
                    }
                }

                if !hasPostiz && !hasWebhook {
                    Section {
                        Text("Want one-tap posting to your linked accounts? Add a free Postiz key or your own webhook in Settings > Connected Accounts.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }

                if let b = busy {
                    Section {
                        VStack(alignment: .leading) {
                            Text(b).font(.caption)
                            ProgressView(value: progress)
                        }
                    }
                }
            }
            .navigationTitle("Post clip #\(plan.rank)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear { tagLine = plan.writing.hashtags.joined(separator: " ") }
            .sheet(item: $share) { item in ShareSheet(items: item.urls) }
            .alert("HitClip", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
        }
    }

    func icon(_ p: SocialPlatform) -> String {
        switch p {
        case .tiktok: return "music.note"
        case .instagram: return "camera"
        case .youtube: return "play.rectangle.fill"
        case .facebook: return "f.circle.fill"
        }
    }

    func color(_ p: SocialPlatform) -> Color {
        switch p {
        case .tiktok: return .black
        case .instagram: return .pink
        case .youtube: return .red
        case .facebook: return .blue
        }
    }

    func exportFile() async throws -> URL {
        busy = "Exporting clip…"
        progress = 0
        defer { busy = nil }
        return try await model.exportedFile(project: project, plan: plan) { p in
            Task { @MainActor in progress = p }
        }
    }

    func quickPost(_ p: SocialPlatform) {
        Task {
            do {
                let url = try await exportFile()
                UIPasteboard.general.string = PostText.fitted(writeUp: plan.writing.writeUp, hashtags: plan.writing.hashtags, limit: p.captionLimit)
                share = URLItems(urls: [url])
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func saveAndOpen() {
        Task {
            do {
                let url = try await exportFile()
                UIPasteboard.general.string = PostText.fitted(writeUp: plan.writing.writeUp, hashtags: plan.writing.hashtags, limit: 2200)
                _ = try await PhotosSaver.save([url], useAlbum: model.settings.saveToAlbum)
                let app = SocialPlatform.tiktok.appURL
                if UIApplication.shared.canOpenURL(app) {
                    openURL(app)
                } else {
                    message = "Saved to Photos and the caption is copied. TikTok isn't installed, so open your app and pick the clip from Recents."
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func loadChannels() {
        Task {
            do {
                busy = "Loading accounts…"
                defer { busy = nil }
                channels = try await Poster.postizChannels(settings: model.settings)
                if channels.isEmpty { message = "No accounts are linked in Postiz yet. Link TikTok, Instagram, YouTube or Facebook inside Postiz first." }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func postizPost() {
        Task {
            do {
                let url = try await exportFile()
                busy = "Uploading to Postiz…"
                defer { busy = nil }
                let when: PostizAPI.When = whenMode == 0 ? .now : (whenMode == 1 ? .schedule(scheduleDate) : .draft)
                let chosen = channels.filter { picked.contains($0.id) }
                message = try await Poster.postViaPostiz(video: url, plan: plan, caption: plan.postText, channels: chosen,
                                                         when: when, settings: model.settings)
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func webhookPost() {
        Task {
            do {
                let url = try await exportFile()
                busy = "Sending…"
                defer { busy = nil }
                let platforms = SocialPlatform.allCases.filter { hookPlatforms.contains($0) }
                message = try await Poster.postViaWebhook(video: url, plan: plan, caption: plan.postText, platforms: platforms,
                                                          includeVideo: sendVideo, settings: model.settings)
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
