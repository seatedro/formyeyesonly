import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct LibraryItem: Codable, Identifiable, Hashable {
    /// The engine's hash of the file, so the same book is never kept twice.
    var id: String
    var title: String
    var author: String
    var added: Date
    var opened: Date?
    var progress = 0.0
    var hasCover = false

    var folder: URL { Library.root.appending(path: id) }
    var file: URL { folder.appending(path: "book.epub") }
    var cover: URL { folder.appending(path: "cover.jpg") }
    var marks: URL { folder.appending(path: "marks.json") }
    fileprivate var record: URL { folder.appending(path: "item.json") }
}

@MainActor @Observable
final class Library {
    nonisolated static let root = URL.applicationSupportDirectory.appending(path: "Books")

    private(set) var items: [LibraryItem] = []
    private(set) var importing = false
    var problem: String?

    init() {
        try? FileManager.default.createDirectory(at: Library.root, withIntermediateDirectories: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: Library.root, includingPropertiesForKeys: nil)) ?? []
        items = folders.compactMap { try? JSONDecoder().decode(LibraryItem.self, from: Data(contentsOf: $0.appending(path: "item.json"))) }
        sort()
    }

    /// The first time the app opens, the books that came with it go on the shelf.
    func addSamples() async {
        let key = "samplesAdded"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let samples = Bundle.main.urls(forResourcesWithExtension: "epub", subdirectory: "Samples") ?? []
        if !samples.isEmpty { await add(samples) }
    }

    func add(_ urls: [URL]) async {
        importing = true
        defer { importing = false }
        for url in urls {
            do {
                let item = try await Task.detached(priority: .userInitiated) { try Library.bringIn(url) }.value
                if !items.contains(where: { $0.id == item.id }) {
                    withAnimation(.snappy) { items.append(item); sort() }
                }
            } catch {
                problem = "“\(url.deletingPathExtension().lastPathComponent)” wasn’t added. \(error.localizedDescription)"
            }
        }
    }

    func update(_ id: String, _ change: (inout LibraryItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        try? JSONEncoder().encode(items[i]).write(to: items[i].record, options: .atomic)
        sort()
    }

    func remove(_ item: LibraryItem) {
        try? FileManager.default.removeItem(at: item.folder)
        withAnimation(.snappy) { items.removeAll { $0.id == item.id } }
    }

    private func sort() { items.sort { ($0.opened ?? .distantPast, $0.added) > ($1.opened ?? .distantPast, $1.added) } }

    /// Copies a book into the library and keeps what the shelf shows of it.
    nonisolated private static func bringIn(_ source: URL) throws -> LibraryItem {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let files = FileManager.default
        let copy = files.temporaryDirectory.appending(path: UUID().uuidString + ".epub")
        defer { try? files.removeItem(at: copy) }
        var failed: NSError?, thrown: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &failed) { url in
            do { try files.copyItem(at: url, to: copy) } catch { thrown = error }
        }
        if let error = failed ?? thrown { throw error }
        let book = try Book(url: copy)
        let info = book.info
        let title = info.metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let authors = info.metadata.authors.map(\.name).filter { !$0.isEmpty }
        var item = LibraryItem(id: info.identity.hash, title: title.isEmpty ? source.deletingPathExtension().lastPathComponent : title, author: authors.joined(separator: ", "), added: .now)
        if let known = try? JSONDecoder().decode(LibraryItem.self, from: Data(contentsOf: item.record)) { return known }
        try files.createDirectory(at: item.folder, withIntermediateDirectories: true)
        if !files.fileExists(atPath: item.file.path) { try files.moveItem(at: copy, to: item.file) }
        if !info.cover.isEmpty, let data = book.resource(info.cover), let jpeg = smaller(data) {
            try jpeg.write(to: item.cover)
            item.hasCover = true
        }
        try JSONEncoder().encode(item).write(to: item.record, options: .atomic)
        // Books opened from another app are left in the inbox.
        if source.path.contains("/Documents/Inbox/") { try? files.removeItem(at: source) }
        return item
    }

    nonisolated private static func smaller(_ data: Data) -> Data? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1200, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let out = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(to) ? out as Data : nil
    }
}
