import Foundation

/// Downloads the personalized developer disk image once and caches it.
enum DDIDownloader {
    static let base = URL(string: "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/PersonalizedImages/Xcode_iOS_DDI_Personalized/")!
    static let names = ["Image.dmg", "Image.dmg.trustcache", "BuildManifest.plist"]

    struct Files { let image: Data; let trustCache: Data; let manifest: Data }

    static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DDI", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var isCached: Bool {
        names.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    static func canDownload() async -> Bool {
        var request = URLRequest(url: base.appendingPathComponent(names[2]), timeoutInterval: 15)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let response = try? await URLSession.shared.data(for: request).1
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    static func clear() {
        for name in names { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    @MainActor private static var running: Task<Files, Error>?

    /// Only one download at a time; who comes later waits for the same one.
    @MainActor
    static func ensureFiles(progress: @escaping @MainActor (String) -> Void) async throws -> Files {
        if let running {
            progress("Disk Image wird geladen…")
            if let files = try? await running.value { return files }
            // That one began before mobile data was switched off. Once more, with internet.
        }
        let task = Task { try await load(progress: progress) }
        running = task
        defer { running = nil }
        return try await task.value
    }

    @MainActor
    private static func load(progress: @escaping @MainActor (String) -> Void) async throws -> Files {
        var out: [Data] = []
        for name in names {
            let local = folder.appendingPathComponent(name)
            if let d = try? Data(contentsOf: local), d.count > 100 {
                out.append(d)
                continue
            }
            progress("Disk Image wird geladen…")
            let (tmp, resp) = try await URLSession.shared.download(from: base.appendingPathComponent(name))
            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                throw DeviceError(message: "Download von \(name) fehlgeschlagen (HTTP \(http.statusCode))", code: -2)
            }
            guard let size = try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 100 else {
                throw DeviceError(message: "Download von \(name) war leer", code: -2)
            }
            try? FileManager.default.removeItem(at: local)
            try FileManager.default.moveItem(at: tmp, to: local)
            out.append(try Data(contentsOf: local))
        }
        return Files(image: out[0], trustCache: out[1], manifest: out[2])
    }
}
