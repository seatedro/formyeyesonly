import AVFoundation
import Foundation

struct Recording: Codable, Sendable {
    struct Part: Codable, Sendable {
        let track: Int
        let start: Int
        let end: Int
    }

    let files: [String]
    let parts: [Part]
    var track = 0
    var seconds = 0.0
    var speed: Float = 1
    var sentencesOnly = false
    var follow = true

    func save(in folder: URL) throws {
        try JSONEncoder().encode(self).write(to: folder.appending(path: "recording.json"), options: .atomic)
    }

    static func load(in folder: URL) -> Recording? {
        try? JSONDecoder().decode(Self.self, from: Data(contentsOf: folder.appending(path: "recording.json")))
    }

    static func attach(_ urls: [URL], in folder: URL) async throws -> Recording {
        let fm = FileManager.default
        var staging = folder.deletingLastPathComponent().appending(path: UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try staging.setResourceValues(values)
        var files = [String](), parts = [Part]()
        for source in urls.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            try Task.checkCancellation()
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let name = "\(files.count)-\(source.lastPathComponent)"
            let file = staging.appending(path: name)
            try fm.copyItem(at: source, to: file)
            let asset = AVURLAsset(url: file)
            guard try await !asset.load(.hasProtectedContent) else { throw AudioError.protected }
            let player = try AVAudioPlayer(contentsOf: file)
            guard player.duration.isFinite, player.duration > 0 else { throw AudioError.unreadable }
            let end = Int(player.duration * 1000)
            let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages)
            let boundaries = (groups ?? []).map { $0.timeRange.start.seconds }.filter { $0.isFinite && $0 > 0 && $0 < player.duration }
            var start = 0
            for boundary in boundaries.sorted().map({ Int($0 * 1000) }) + [end] {
                while start < boundary {
                    let next = min(boundary, start + 1_800_000)
                    parts.append(Part(track: files.count, start: start, end: next))
                    start = next
                }
            }
            files.append(name)
        }
        guard !parts.isEmpty else { throw AudioError.unreadable }
        let result = Recording(files: files, parts: parts)
        try result.save(in: staging)
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: folder)
        return result
    }

    func order() -> [Int] {
        let first = parts.firstIndex { $0.track == track && $0.end > Int(seconds * 1000) } ?? 0
        return Array(first..<parts.count) + Array(0..<first)
    }

    func transcript(_ cache: [Int: HeardTrack], language: String) -> Heard {
        var result = Heard(language: language)
        result.tracks = files.map { HeardTrack(name: $0, duration: 0) }
        for (i, part) in parts.enumerated() {
            result.tracks[part.track].duration = part.end
            guard let segment = cache[i] else { continue }
            result.tracks[part.track].words += segment.words
            result.tracks[part.track].starts += segment.starts.map { $0 + part.start }
            result.tracks[part.track].ends += segment.ends.map { $0 + part.start }
        }
        return result
    }

    @available(iOS 26, macOS 26, *)
    func hear(_ i: Int, in folder: URL, using listener: Listener) async throws -> HeardTrack {
        let part = parts[i]
        let source = folder.appending(path: files[part.track])
        if parts.count(where: { $0.track == part.track }) == 1 { return try await listener.listen(to: source) }
        let clip = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).m4a")
        defer { try? FileManager.default.removeItem(at: clip) }
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A) else { throw AudioError.unreadable }
        export.timeRange = CMTimeRange(start: CMTime(value: Int64(part.start), timescale: 1000), end: CMTime(value: Int64(part.end), timescale: 1000))
        try await export.export(to: clip, as: .m4a)
        return try await listener.listen(to: clip)
    }
}

enum AudioError: LocalizedError {
    case protected, unreadable

    var errorDescription: String? {
        switch self {
        case .protected: "This recording has copy protection. Choose a DRM-free audiobook."
        case .unreadable: "Can’t play this recording. Choose a DRM-free MP3, M4A or M4B."
        }
    }
}
