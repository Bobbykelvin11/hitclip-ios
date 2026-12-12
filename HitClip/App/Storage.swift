import Foundation

enum Storage {
    static func dir(_ u: URL) -> URL {
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var library: URL { FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0] }

    /// Imported long videos (kept out of the Files app).
    static var importsDir: URL { dir(library.appendingPathComponent("Imports", isDirectory: true)) }
    static var projectsDir: URL { dir(library.appendingPathComponent("Projects", isDirectory: true)) }
    static var workDir: URL { dir(FileManager.default.temporaryDirectory.appendingPathComponent("Work", isDirectory: true)) }
    /// Shows in the Files app as On My iPhone > HitClip > Clips.
    static var exportsDir: URL { dir(documents.appendingPathComponent("Clips", isDirectory: true)) }

    static func importURL(_ fileName: String) -> URL { importsDir.appendingPathComponent(fileName) }

    /// Moves or copies a file into Imports with a unique name; returns the stored file name.
    static func store(_ src: URL, move: Bool, preferredName: String? = nil) throws -> String {
        var ext = src.pathExtension.lowercased()
        if ext.isEmpty { ext = "mp4" }
        let base = (preferredName ?? src.deletingPathExtension().lastPathComponent)
            .unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        let name = "\(String(base.prefix(40)))_\(UUID().uuidString.prefix(8)).\(ext)"
        let dest = importsDir.appendingPathComponent(name)
        if move {
            do { try FileManager.default.moveItem(at: src, to: dest) } catch { try FileManager.default.copyItem(at: src, to: dest) }
        } else {
            try FileManager.default.copyItem(at: src, to: dest)
        }
        return name
    }

    static func newWorkFile(_ ext: String) -> URL {
        workDir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    static func clearWork() {
        try? FileManager.default.removeItem(at: workDir)
    }
}
