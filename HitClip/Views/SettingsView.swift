import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var groqKey = ""
    @State private var hasGroq = Keychain.has(.groqKey)
    @State private var cobaltKey = ""
    @State private var hasCobaltKey = Keychain.has(.cobaltKey)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Speech language", selection: $model.settings.speech) {
                        ForEach(SpeechLanguage.allCases) { Text($0.label).tag($0) }
                    }
                    Stepper("Up to \(model.settings.maxClips) clips", value: $model.settings.maxClips, in: 3...8)
                } header: {
                    Text("Finding moments")
                } footer: {
                    Text("English (Nigeria) understands Nigerian accents better when your iPhone supports it; otherwise English (US) is used. Long videos are listened to in 45-second pieces, so there is no length limit. Clip count also depends on video length (about one clip per 2 minutes).")
                }

                Section {
                    Toggle("Apple Intelligence (on device)", isOn: $model.settings.useApple)
                    Text(AppleAI.statusText).font(.caption).foregroundStyle(.secondary)
                    Toggle("Groq (your free key)", isOn: $model.settings.useGroq)
                    if hasGroq {
                        HStack {
                            Label("Groq key saved in Keychain", systemImage: "key.fill")
                            Spacer()
                            Button("Remove", role: .destructive) {
                                Keychain.delete(.groqKey)
                                hasGroq = false
                            }
                        }
                    } else {
                        SecureField("gsk_…", text: $groqKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save key") {
                            if GroqMomentEngine.isPlausibleKey(groqKey), Keychain.save(groqKey, for: .groqKey) {
                                hasGroq = true
                                groqKey = ""
                            }
                        }
                        .disabled(!GroqMomentEngine.isPlausibleKey(groqKey))
                    }
                } header: {
                    Text("AI writer")
                } footer: {
                    Text("Order: Apple on-device → Groq → offline smart scoring (always works, no internet). Get a free Groq key at console.groq.com; it stays in this iPhone's Keychain. Only the transcript text is sent to Groq, never your video.")
                }

                Section {
                    VStack(alignment: .leading) {
                        Text("Quiet below \(Int(model.settings.deadAir.threshold)) dB").font(.caption)
                        Slider(value: $model.settings.deadAir.threshold, in: -50...(-25), step: 1)
                    }
                    VStack(alignment: .leading) {
                        Text("Cut pauses longer than \(String(format: "%.2f", model.settings.deadAir.minSilence)) s").font(.caption)
                        Slider(value: $model.settings.deadAir.minSilence, in: 0.3...1.5, step: 0.05)
                    }
                    Picker("Default captions", selection: $model.settings.defaultCaptions.style) {
                        ForEach(CaptionStyle.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Default frame", selection: $model.settings.defaultReframe) {
                        ForEach(ReframeMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                } header: {
                    Text("Editing")
                }

                Section {
                    TextField("https://your-cobalt-server.com", text: $model.settings.cobaltURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    if hasCobaltKey {
                        HStack {
                            Label("Cobalt API key saved", systemImage: "key.fill")
                            Spacer()
                            Button("Remove", role: .destructive) { Keychain.delete(.cobaltKey); hasCobaltKey = false }
                        }
                    } else {
                        SecureField("API key (optional)", text: $cobaltKey)
                        Button("Save key") {
                            if Keychain.save(cobaltKey, for: .cobaltKey) { hasCobaltKey = !cobaltKey.isEmpty; cobaltKey = "" }
                        }
                        .disabled(cobaltKey.isEmpty)
                    }
                } header: {
                    Text("Link downloads")
                } footer: {
                    Text("For YouTube, TikTok, Instagram and X links, enter a Cobalt server you run yourself or have permission to use (the public cobalt.tools API doesn't allow other apps). Direct video links work without it. Only download videos you own or have rights to.")
                }

                Section {
                    NavigationLink {
                        ConnectedAccountsView().environmentObject(model)
                    } label: {
                        Label("Connected Accounts", systemImage: "person.2.badge.gearshape")
                    }
                    Toggle("Save into a \"HitClip\" album", isOn: $model.settings.saveToAlbum)
                } header: {
                    Text("Posting & saving")
                }

                Section {
                    Text("HitClip 1.0 • Everything runs on your iPhone except the optional Groq, Cobalt, Postiz and webhook services you add yourself.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct ConnectedAccountsView: View {
    @EnvironmentObject var model: AppModel
    @State private var postizKey = ""
    @State private var hasPostiz = Keychain.has(.postizKey)
    @State private var secret = ""
    @State private var hasSecret = Keychain.has(.webhookSecret)
    @State private var channels: [PostizAPI.Channel] = []
    @State private var testing = false
    @State private var status: String? = nil

    var body: some View {
        Form {
            Section {
                Text("TikTok, Instagram, YouTube and Facebook only allow direct posting from apps that pass their developer review. A personal, sideloaded app like HitClip can't get that approval, so it can't sign in to those accounts itself.")
                Text("What works today:\n• Post buttons: export + copy caption + share sheet (always free).\n• Postiz: a free, open-source scheduler with approved apps. Link your accounts inside Postiz once, paste its API key here, and HitClip can post or schedule to them in one tap.\n• Webhook: send the clip and caption to your own n8n / Make / Zapier flow.")
            } header: {
                Text("How direct posting works")
            }
            .font(.footnote)

            Section {
                TextField("Postiz API URL", text: $model.settings.postizURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                if hasPostiz {
                    HStack {
                        Label("Postiz API key saved", systemImage: "key.fill")
                        Spacer()
                        Button("Remove", role: .destructive) {
                            Keychain.delete(.postizKey)
                            hasPostiz = false
                            channels = []
                        }
                    }
                    Button(testing ? "Checking…" : "Test & show linked accounts") { test() }.disabled(testing)
                    ForEach(channels) { ch in
                        Label("\(ch.name) — \(ch.platform?.label ?? ch.identifier)", systemImage: "checkmark.seal.fill")
                    }
                } else {
                    SecureField("Postiz API key", text: $postizKey)
                    Button("Save key") {
                        if Keychain.save(postizKey, for: .postizKey) { hasPostiz = true; postizKey = "" }
                    }
                    .disabled(postizKey.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("Postiz")
            } footer: {
                Text("Cloud: https://api.postiz.com. Self-hosted (free): your backend URL, for example https://postiz.example.com/api. Find the key in Postiz > Settings > Public API.")
            }

            Section {
                TextField("https://your-webhook-url", text: $model.settings.webhookURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                if hasSecret {
                    HStack {
                        Label("Secret saved", systemImage: "key.fill")
                        Spacer()
                        Button("Remove", role: .destructive) { Keychain.delete(.webhookSecret); hasSecret = false }
                    }
                } else {
                    SecureField("Secret (optional, sent as Bearer token)", text: $secret)
                    Button("Save secret") {
                        if Keychain.save(secret, for: .webhookSecret) { hasSecret = !secret.isEmpty; secret = "" }
                    }
                    .disabled(secret.isEmpty)
                }
            } header: {
                Text("Custom webhook")
            } footer: {
                Text("HitClip sends a POST with a JSON \"payload\" field (title, caption, hashtags, platforms) and the MP4 as \"video\" (multipart/form-data).")
            }
        }
        .navigationTitle("Connected Accounts")
        .navigationBarTitleDisplayMode(.inline)
    }

    func test() {
        testing = true
        status = nil
        Task {
            defer { testing = false }
            do {
                channels = try await Poster.postizChannels(settings: model.settings)
                status = channels.isEmpty ? "Connected, but no accounts are linked in Postiz yet." : "Connected: \(channels.count) account(s)."
            } catch {
                status = error.localizedDescription
            }
        }
    }
}
