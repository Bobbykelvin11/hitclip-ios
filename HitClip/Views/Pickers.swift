import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers

struct VideoPicker: UIViewControllerRepresentable {
    var onPick: ([PHPickerResult]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = 1
        config.filter = .videos
        config.preferredAssetRepresentationMode = .current
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: ([PHPickerResult]) -> Void
        init(onPick: @escaping ([PHPickerResult]) -> Void) { self.onPick = onPick }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            onPick(results)
        }
    }
}

/// Files picker that always hands back a private copy (asCopy: true), so iOS 16 never greys files out
/// and the app never loses access to them.
struct DocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    var onPick: (URL) -> Void
    var onCancel: () -> Void = {}

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        vc.allowsMultipleSelection = false
        vc.shouldShowFileExtensions = true
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onCancel: onCancel) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        let onCancel: () -> Void
        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) { self.onPick = onPick; self.onCancel = onCancel }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let u = urls.first { onPick(u) } else { onCancel() }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onCancel() }
    }

    static let videoTypes: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .audiovisualContent, .item]
    static let audioTypes: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .item]
}

/// A short banner at the top for status messages; taps or 3 s dismiss it.
struct StatusBanner: View {
    @Binding var text: String?

    var body: some View {
        if let t = text {
            Text(t)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.black.opacity(0.82), in: Capsule())
                .padding(.top, 6)
                .padding(.horizontal, 20)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { text = nil }
                .task(id: t) {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if text == t { withAnimation { text = nil } }
                }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// "Save to Files" for one or more finished clips.
struct FilesExporter: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: urls, asCopy: true)
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
}

struct URLItems: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ProgressCard: View {
    let title: String
    let stage: String
    let progress: Double
    var onCancel: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Text(title).font(.headline).lineLimit(1)
            ProgressView(value: min(1, max(0, progress)))
                .progressViewStyle(.linear)
            Text(stage).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let onCancel {
                Button("Cancel", role: .cancel, action: onCancel).buttonStyle(.bordered)
            }
        }
        .padding(22)
        .frame(maxWidth: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(radius: 20)
    }
}

struct ScoreBadge: View {
    let score: Int
    var color: Color {
        score >= 80 ? .green : (score >= 60 ? .orange : .gray)
    }
    var body: some View {
        Text("\(score)")
            .font(.system(.subheadline, design: .rounded).weight(.heavy))
            .foregroundStyle(.white)
            .frame(minWidth: 34, minHeight: 26)
            .padding(.horizontal, 4)
            .background(color, in: Capsule())
            .accessibilityLabel("Viral score \(score)")
    }
}

struct ClipThumb: View {
    let url: URL
    let time: Double
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color.black.opacity(0.85))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .frame(width: 64, height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: time) { image = await Thumbnails.image(url, at: time + 1) }
    }
}
