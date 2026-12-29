import ImageIO
import Network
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
    // Added later, so older records lack these.
    /// The series that the file itself names.
    var ownSeries: String?
    var ownNumber: Double?
    var found: FoundDetails?
    /// When Open Library was last asked and gave an answer.
    var checked: Date?
    var prefersOwn: Bool?

    /// Without a subtitle, which many files put into the title.
    var shortTitle: String {
        let title = shown?.title ?? self.title
        for mark in [" / ", "; ", ": ", " (", " — "] {
            if let cut = title.range(of: mark), title.distance(from: title.startIndex, to: cut.lowerBound) >= 4 { return String(title[..<cut.lowerBound]) }
        }
        return title
    }

    /// What was found, unless the reader prefers the book's own details.
    var shown: FoundDetails? { prefersOwn == true ? nil : found }
    var byline: String { shown?.author ?? author }
    var series: String? { shown?.series ?? ownSeries }
    var number: Double? { shown?.series != nil ? shown?.number : ownNumber }
    var showsCover: Bool { hasCover || shown?.cover == true }
    var finished: Bool { progress >= 0.995 }

    var folder: URL { Library.root.appending(path: id) }
    var file: URL { folder.appending(path: "book.epub") }
    var cover: URL { shown?.cover == true ? foundCover : ownCover }
    fileprivate var ownCover: URL { folder.appending(path: "cover.jpg") }
    fileprivate var foundCover: URL { folder.appending(path: "cover-found.jpg") }
    var marks: URL { folder.appending(path: "marks.json") }
    fileprivate var lookup: URL { folder.appending(path: "lookup.json") }
    fileprivate var record: URL { folder.appending(path: "item.json") }
}

/// Why a file couldn't be copied, in words that say what to do.
private struct ImportError: LocalizedError {
    var errorDescription: String?

    init(_ error: Error, source: URL) {
        if let error = error as? EngineError { errorDescription = error.localizedDescription; return }
        let e = error as NSError
        let state = try? source.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        if state?.isUbiquitousItem == true, state?.ubiquitousItemDownloadingStatus == .notDownloaded || e.domain == NSURLErrorDomain {
            errorDescription = "It’s in iCloud and isn’t on this iPhone yet. Connect to the internet, download it in Files, and add it again."
        } else {
            errorDescription = "\(error.localizedDescription) (\(e.domain) \(e.code))"
        }
    }
}

@MainActor @Observable
final class Library {
    /// EPUBs as files, and as the folders that Apple Books keeps.
    nonisolated static let types: [UTType] = [.epub] + ["org.idpf.epub-folder", "com.apple.ibooks.epub"].compactMap { UTType($0) }
    nonisolated static let root = URL.applicationSupportDirectory.appending(path: "Books")

    private(set) var items: [LibraryItem] = []
    private(set) var importing = false
    var problem: String?
    let sync = SyncController(root: URL.applicationSupportDirectory)

    init() {
        try? FileManager.default.createDirectory(at: Library.root, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: Library.root, includingPropertiesForKeys: nil)) ?? []
        items = folders.compactMap { folder in
            guard let item = try? JSONDecoder().decode(LibraryItem.self, from: Data(contentsOf: folder.appending(path: "item.json"))),
                  syncID(item.id), folder.lastPathComponent == item.id else { return nil }
            return item
        }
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
        Task { await findDetails() }
    }

    func update(_ id: String, _ change: (inout LibraryItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        try? JSONEncoder().encode(items[i]).write(to: items[i].record, options: .atomic)
        sort()
    }

    // Details from Open Library

    @ObservationIgnored private var looking = false
    @ObservationIgnored private let network = NWPathMonitor()

    /// Looks up every book that hasn't been, now and whenever a connection comes back.
    func watchNetwork() {
        network.pathUpdateHandler = { [weak self] path in
            if path.status == .satisfied { Task { @MainActor in await self?.findDetails() } }
        }
        network.start(queue: .global(qos: .utility))
    }

    /// How each book was last looked up, once something has asked for it.
    private(set) var lookups: [String: Lookup] = [:]
    /// Books that the reader wants looked up again.
    private(set) var wanted: [String] = []

    func lookup(of item: LibraryItem) -> Lookup? {
        lookups[item.id] ?? (try? Data(contentsOf: item.lookup)).flatMap { try? LookupReport.decoder.decode(Lookup.self, from: $0) }
    }

    func lookAgain(_ item: LibraryItem) {
        guard !wanted.contains(item.id) else { return }
        wanted.append(item.id)
        Task { await findDetails() }
    }

    func findDetails() async {
        guard !looking else { return }
        looking = true
        defer { looking = false }
        // Books that found nothing before the app kept reasons, or whose last try didn't get through, are asked about once more.
        let unexplained = Set(items.filter { $0.checked != nil && $0.found == nil && lookup(of: $0)?.outcome.passing != false }.map(\.id))
        var done = Set<String>(), failures = 0
        while let item = items.first(where: { wanted.contains($0.id) })
            ?? (failures < 3 ? items.first { ($0.checked == nil || unexplained.contains($0.id)) && !done.contains($0.id) } : nil) {
            done.insert(item.id)
            let own = await Task.detached(priority: .utility) { Library.ownDetails(item) }.value
            var (match, lookup) = await OpenLibrary.look(title: item.title, author: item.author, isbn: own.isbn, language: own.language, code: self.lookup(of: item)?.code ?? Lookup.newCode())
            if let number = match?.cover {
                if let data = try? await OpenLibrary.cover(number) {
                    match?.details.cover = await Task.detached(priority: .utility) { Library.keepCover(data, for: item) }.value
                    lookup.cover = match?.details.cover == true ? "used" : "not better"
                } else { lookup.cover = "failed" }
            }
            withAnimation(.smooth) {
                wanted.removeAll { $0 == item.id }
                // It may have been removed meanwhile.
                guard items.contains(where: { $0.id == item.id }) else { return }
                explain(lookup, item)
                // No connection, or the site is busy: the book stays as it is and is asked about another time.
                if lookup.outcome.passing { failures += 1; return }
                update(item.id) {
                    if let match { $0.found = match.details }
                    $0.checked = .now
                    if $0.ownSeries == nil { ($0.ownSeries, $0.ownNumber) = (own.series, own.number) }
                }
            }
        }
        wanted = []
    }

    private func explain(_ lookup: Lookup, _ item: LibraryItem) {
        lookups[item.id] = lookup
        try? LookupReport.encoder.encode(lookup).write(to: item.lookup, options: .atomic)
        LookupReport.keep(lookup)
    }

    nonisolated private static func series(of info: BookInfo) -> (String?, Double?) {
        let name = info.metadata.series.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? (nil, nil) : (name, Double(info.metadata.seriesIndex))
    }

    nonisolated private static func ownDetails(_ item: LibraryItem) -> (isbn: String?, language: String, series: String?, number: Double?) {
        guard let info = try? Book(url: item.file).info else { return (nil, "en", nil, nil) }
        let digits = info.metadata.identifier.replacingOccurrences(of: "-", with: "")
        let isbn = digits.range(of: "97[89][0-9]{10}(?![0-9])", options: .regularExpression).map { String(digits[$0]) }
        let own = series(of: info)
        return (isbn, String(info.metadata.languages.first?.prefix(2) ?? "en").lowercased(), own.0, own.1)
    }

    /// Keeps a found cover if the book has none, or only a tiny one.
    nonisolated private static func keepCover(_ data: Data, for item: LibraryItem) -> Bool {
        func width(_ source: CGImageSource?) -> Int {
            source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[kCGImagePropertyPixelWidth] as? Int ?? 0
        }
        let own = item.hasCover ? width(CGImageSourceCreateWithURL(item.ownCover as CFURL, nil)) : 0
        let new = width(CGImageSourceCreateWithData(data as CFData, nil))
        guard own < 250, new >= 180, new > own, let jpeg = smaller(data) else { return false }
        return (try? jpeg.write(to: item.foundCover, options: .atomic)) != nil
    }

    func remove(_ item: LibraryItem) {
        if let lookup = lookup(of: item) { LookupReport.forget(lookup.code) }
        lookups[item.id] = nil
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
            do {
                var folder: ObjCBool = false
                files.fileExists(atPath: url.path, isDirectory: &folder)
                if folder.boolValue { try pack(url, to: copy) } else { try files.copyItem(at: url, to: copy) }
            } catch { thrown = error }
        }
        if let error = failed ?? thrown { throw ImportError(error, source: source) }
        let book = try Book(url: copy)
        let info = book.info
        let title = info.metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let authors = info.metadata.authors.map(\.name).filter { !$0.isEmpty }
        var item = LibraryItem(id: info.identity.hash, title: title.isEmpty ? source.deletingPathExtension().lastPathComponent : title, author: authors.joined(separator: ", "), added: .now)
        if let known = try? JSONDecoder().decode(LibraryItem.self, from: Data(contentsOf: item.record)) { return known }
        try files.createDirectory(at: item.folder, withIntermediateDirectories: true)
        if !files.fileExists(atPath: item.file.path) { try files.moveItem(at: copy, to: item.file) }
        if !info.cover.isEmpty, let data = book.resource(info.cover), let jpeg = smaller(data) {
            try jpeg.write(to: item.ownCover)
            item.hasCover = true
        }
        (item.ownSeries, item.ownNumber) = series(of: info)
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
