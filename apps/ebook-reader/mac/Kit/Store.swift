import Foundation

enum Problem: String, LocalizedError {
    case unsafe = "This file has changed, is damaged or needs a newer Shiori. It was left untouched."
    case protected = "Shiori can’t open a protected book. Choose a DRM-free EPUB."
    case unreadable = "This book couldn’t be read as an EPUB."
    case name = "Give the shelf a name."
    var errorDescription: String? { rawValue }
}

struct Shelves: Codable {
    var version = 1
    var shelves: [Bookshelf] = []
    var visible: [Bookshelf] { shelves.filter { !$0.deleted } }

    mutating func edit(_ action: String, id: String, value: String) throws {
        let name = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        if ["new", "rename"].contains(action), name.isEmpty { throw Problem.name }
        var live = visible
        let removed = shelves.filter(\.deleted)
        let now = milliseconds()
        if action == "new" {
            live.append(Bookshelf(id: UUID().uuidString, name: name, created: now, updated: now))
        } else {
            guard let i = live.firstIndex(where: { $0.id == id }) else { throw Problem.unsafe }
            live[i].updated = now
            switch action {
            case "rename": live[i].name = name
            case "delete":
                var old = live.remove(at: i)
                old.deleted = true
                live.append(old)
            case "up", "down":
                let j = i + (action == "up" ? -1 : 1)
                if live.indices.contains(j) { live.swapAt(i, j) }
            case "toggle":
                if live[i].books.contains(value) { live[i].books.removeAll { $0 == value } }
                else { live[i].books.append(value) }
            default: throw Problem.unsafe
            }
        }
        shelves = live + removed
    }
}

final class Store {
    let root: URL
    static func libraryRoot(in support: URL) throws -> URL {
        let fm = FileManager.default
        let target = support.appendingPathComponent("com.seatedro.shiori", isDirectory: true)
        let legacy = support.appendingPathComponent(["ro", "seated", "shiori"].joined(separator: "."))
        let names = try fm.contentsOfDirectory(atPath: support.path)
        guard !names.contains(target.lastPathComponent), names.contains(legacy.lastPathComponent) else { return target }

        let staging = support.appendingPathComponent(".shiori-\(UUID())")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let entries = try fm.contentsOfDirectory(atPath: legacy.path)
        for name in ["Books", "shelves.json", "settings.json", "Sync Recovery", "Diagnostics"] where entries.contains(name) {
            try fm.copyItem(at: legacy.appendingPathComponent(name), to: staging.appendingPathComponent(name))
        }
        try fm.moveItem(at: staging, to: target)
        return target
    }

    private var books: URL { root.appendingPathComponent("Books") }
    private var file: URL { root.appendingPathComponent("shelves.json") }
    private let fm = FileManager.default
    private(set) var items: [LibraryItem] = []
    private(set) var shelves = Shelves()
    private(set) var warning = ""
    private var originals: [URL: Data] = [:]
    private var locked = Set<URL>()

    init(root: URL) throws {
        self.root = root
        try fm.createDirectory(at: books, withIntermediateDirectories: true)
        for folder in try fm.contentsOfDirectory(at: books, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            do {
                let id = folder.lastPathComponent
                guard id.count == 64, id.allSatisfy(\.isHexDigit),
                      try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Problem.unsafe }
                let data = try load(path(id, "item.json"))
                let item = try JSONDecoder().decode(LibraryItem.self, from: data)
                guard item.id == id, (0...1).contains(item.progress), fm.fileExists(atPath: path(id, "book.epub").path) else { throw Problem.unsafe }
                items.append(item)
            } catch { warning = "A book folder couldn’t be read. It was left untouched." }
        }
        sort()
        if fm.fileExists(atPath: file.path) {
            do {
                let decoded = try JSONDecoder().decode(Shelves.self, from: load(file))
                guard decoded.version == 1, Set(decoded.shelves.map(\.id)).count == decoded.shelves.count,
                      decoded.shelves.allSatisfy({ shelf in
                          !shelf.id.isEmpty && !shelf.name.isEmpty &&
                          shelf.books.allSatisfy { $0.count == 64 && $0.allSatisfy(\.isHexDigit) }
                      }) else { throw Problem.unsafe }
                shelves = decoded
            } catch { locked.insert(file); warning = "Shelves couldn’t be read. The file is protected." }
        }
    }

    func path(_ id: String, _ name: String) -> URL {
        books.appendingPathComponent(id).appendingPathComponent(name)
    }

    private func sort() {
        items.sort { ($0.opened ?? .distantPast, $0.added) > ($1.opened ?? .distantPast, $1.added) }
    }

    func load(_ url: URL) throws -> Data {
        let bytes = try Data(contentsOf: url)
        if let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
           let version = object["version"], version as? Int != 1 { throw Problem.unsafe }
        originals[url] = bytes
        return bytes
    }

    func save(_ data: Data, to url: URL) throws {
        guard !locked.contains(url) else { throw Problem.unsafe }
        if fm.fileExists(atPath: url.path) {
            guard let before = originals[url], try Data(contentsOf: url) == before else { throw Problem.unsafe }
        } else if originals[url] != nil { throw Problem.unsafe }
        try data.write(to: url, options: .atomic)
        originals[url] = data
    }

    func marks(_ id: String) throws -> Data? {
        let url = path(id, "marks.json")
        guard fm.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try load(url)
            let m = try JSONDecoder().decode(Marks.self, from: data)
            let ids = m.bookmarks.map(\.id) + m.highlights.map(\.id)
            let anchors = m.bookmarks.map(\.anchor) + m.highlights.map(\.anchor) + [m.position?.anchor].compactMap { $0 }
            guard m.version == 1, m.book.hash == id,
                  Set(ids).count == ids.count, ids.allSatisfy({ (1...256).contains($0.utf8.count) }),
                  (0...1).contains(m.position?.progress ?? 0),
                  anchors.allSatisfy({ $0.section >= 0 && $0.start >= 0 && $0.end >= $0.start && $0.end <= Int(UInt32.max) })
            else { throw Problem.unsafe }
            return data
        } catch { locked.insert(url); throw Problem.unsafe }
    }

    func change(_ id: String, _ update: (inout LibraryItem) -> Void) throws {
        guard let i = items.firstIndex(where: { $0.id == id }) else { throw Problem.unsafe }
        var item = items[i]
        update(&item)
        let url = path(id, "item.json")
        var fields = try JSONSerialization.jsonObject(with: originals[url] ?? Data()) as? [String: Any] ?? [:]
        guard let new = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any] else { throw Problem.unsafe }
        fields.merge(new) { _, value in value }
        try save(JSONSerialization.data(withJSONObject: fields), to: url)
        items[i] = item
        sort()
    }

    func edit(_ action: String, id: String, value: String) throws {
        var next = shelves
        try next.edit(action, id: id, value: value)
        try save(JSONEncoder().encode(next), to: file)
        shelves = next
    }

    func add(_ bytes: Data, info: BookInfo, cover: Data?, fallback: String) throws {
        let id = info.identity.hash
        guard !items.contains(where: { $0.id == id }) else { return }
        guard id.count == 64, id.allSatisfy(\.isHexDigit) else { throw Problem.unsafe }
        let folder = books.appendingPathComponent(id)
        let stage = books.appendingPathComponent("." + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        let m = info.metadata
        let title = m.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let series = m.series.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = LibraryItem(id: id, title: title.isEmpty ? fallback : title,
                               author: m.authors.map(\.name).filter { !$0.isEmpty }.joined(separator: ", "),
                               added: .now, hasCover: cover != nil, ownSeries: series.isEmpty ? nil : series,
                               ownNumber: series.isEmpty ? nil : Double(m.seriesIndex))
        let record = try JSONEncoder().encode(item)
        try record.write(to: stage.appendingPathComponent("item.json"))
        try bytes.write(to: stage.appendingPathComponent("book.epub"))
        try cover?.write(to: stage.appendingPathComponent("cover.jpg"))
        try fm.moveItem(at: stage, to: folder)
        originals[path(id, "item.json")] = record
        items.append(item)
        sort()
    }
}
