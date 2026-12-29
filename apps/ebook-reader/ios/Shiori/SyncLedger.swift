import Foundation

enum SyncError: String, LocalizedError {
    case unsafe = "A sync file is damaged or needs a newer Shiori. Your local books are still available."
    case changed = "The library changed. Shiori will try again."
    case access = "Shiori can’t reach this library in iCloud. Check iCloud Drive and try again."
    case unavailable = "iCloud Drive is unavailable. Check that you’re signed in and this build of Shiori has iCloud access."
    case account = "Sync paused. Sign back into the Apple Account you first used for this library."
    case waiting = "Waiting for iCloud to download library files."
    case pending = "Sync this book first. Its download hasn’t been verified yet."
    var errorDescription: String? { rawValue }
}

typealias SyncObject = [String: Any]

func syncObject(_ data: Data) throws -> SyncObject {
    guard let object = try JSONSerialization.jsonObject(with: data) as? SyncObject,
          object["version"] == nil || object["version"] as? Int == 1 else { throw SyncError.unsafe }
    return object
}

func syncData(_ value: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
}

func syncID(_ id: String) -> Bool {
    id.utf8.count == 64 && id.allSatisfy { $0.isASCII && $0.isHexDigit }
}

struct SyncCell: Codable, Equatable {
    let time: UInt64
    let data: Data

    var value: Any {
        get throws { try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }
    }

    func newest(_ other: Self) -> Self {
        if time != other.time { return time > other.time ? self : other }
        return data.lexicographicallyPrecedes(other.data) ? other : self
    }
}

struct SyncLedger: Codable, Equatable {
    var version = 1
    var rows: [String: [String: SyncCell]] = [:]

    static let preferences: Set<String> = [
        "theme", "font_family", "font_size", "font_weight", "line_height", "letter_spacing",
        "word_spacing", "paragraph_spacing", "paragraph_indent", "indent_first", "align",
        "hyphenation", "book_style"
    ]

    var ids: [String] {
        rows.keys.filter { $0.hasPrefix("item/") }.map { String($0.dropFirst(5)) }.sorted()
    }

    mutating func join(_ other: Self) throws {
        guard other.version == 1 else { throw SyncError.unsafe }
        for (row, fields) in other.rows {
            rows[row, default: [:]].merge(fields) { $0.newest($1) }
        }
    }

    mutating func set(_ row: String, _ field: String, _ value: Any, at time: UInt64) throws {
        let data = try syncData(value)
        let old = rows[row]?[field]
        guard old?.data != data else { return }
        guard time < UInt64.max, old?.time != UInt64.max else { throw SyncError.unsafe }
        rows[row, default: [:]][field] = SyncCell(time: max(time, (old?.time ?? 0) + 1), data: data)
    }

    func object(_ row: String) throws -> SyncObject {
        try (rows[row] ?? [:]).mapValues { try $0.value }
    }

    mutating func recordItem(_ data: Data, id: String, time: UInt64) throws {
        let item = try JSONDecoder().decode(LibraryItem.self, from: data)
        guard syncID(id), item.id == id, (0...1).contains(item.progress) else { throw SyncError.unsafe }
        let first = rows["item/" + id] == nil
        for (field, value) in try syncObject(data) {
            var date = time
            if first {
                switch field {
                case "opened", "progress": date = stamp(item.opened)
                case "found", "checked": date = stamp(item.checked)
                case "prefersOwn": break
                default: date = stamp(item.added)
                }
            }
            try set("item/" + id, field, value, at: date)
        }
    }

    private func stamp(_ date: Date?) -> UInt64 {
        guard let date, (0...1e12).contains(date.timeIntervalSince1970) else { return 1 }
        return UInt64(date.timeIntervalSince1970 * 1000)
    }

    func item(_ id: String) throws -> Data {
        var fields = try object("item/" + id)
        if let position = try rows["marks/" + id]?["position"]?.value as? SyncObject {
            fields["progress"] = position["progress"]
        }
        let data = try syncData(fields)
        let item = try JSONDecoder().decode(LibraryItem.self, from: data)
        guard syncID(id), item.id == id, (0...1).contains(item.progress) else { throw SyncError.unsafe }
        return data
    }

    mutating func recordMarks(_ data: Data, id: String) throws {
        let marks = try checkedMarks(data, id: id)
        let fields = try syncObject(data)
        try set("marks/" + id, "book", fields["book"]!, at: 1)
        if let place = marks.position {
            try set("marks/" + id, "position", fields["position"]!, at: place.updated)
        }
        for kind in ["bookmarks", "highlights"] {
            guard let records = fields[kind] as? [SyncObject] else { throw SyncError.unsafe }
            for record in records {
                guard let key = record["id"] as? String, let time = record["updated"] as? UInt64 else { throw SyncError.unsafe }
                try set(kind + "/" + id, key, record, at: time)
            }
        }
    }

    private func checkedMarks(_ data: Data, id: String) throws -> Marks {
        let marks = try JSONDecoder().decode(Marks.self, from: data)
        let keys = marks.bookmarks.map(\.id) + marks.highlights.map(\.id)
        let anchors = marks.bookmarks.map(\.anchor) + marks.highlights.map(\.anchor) + [marks.position?.anchor].compactMap { $0 }
        guard marks.version == 1, marks.book.hash == id, (0...1).contains(marks.position?.progress ?? 0),
              Set(keys).count == keys.count, keys.allSatisfy({ (1...256).contains($0.utf8.count) }),
              anchors.allSatisfy({ $0.section >= 0 && $0.start >= 0 && $0.end >= $0.start && $0.end <= Int(UInt32.max) })
        else { throw SyncError.unsafe }
        return marks
    }

    func marks(_ id: String) throws -> Data? {
        guard rows["marks/" + id] != nil else { return nil }
        var fields = try object("marks/" + id)
        fields["version"] = 1
        for kind in ["bookmarks", "highlights"] {
            let values = try object(kind + "/" + id)
            fields[kind] = values.keys.sorted().compactMap { values[$0] }
        }
        let data = try syncData(fields)
        _ = try checkedMarks(data, id: id)
        return data
    }

    struct ShelfFile: Codable {
        var version = 1
        var shelves: [Bookshelf] = []
    }

    mutating func recordShelves(_ data: Data, time: UInt64) throws {
        let file = try JSONDecoder().decode(ShelfFile.self, from: data)
        guard file.version == 1, Set(file.shelves.map(\.id)).count == file.shelves.count else { throw SyncError.unsafe }
        for shelf in file.shelves {
            let id = shelf.id
            guard !id.isEmpty, !shelf.name.isEmpty, shelf.books.allSatisfy(syncID) else { throw SyncError.unsafe }
            let row = "shelf/" + id
            try set(row, "name", shelf.name, at: shelf.updated)
            try set(row, "created", shelf.created, at: shelf.created)
            try set(row, "deleted", shelf.deleted, at: shelf.updated)
            let membership = "members/" + id
            let books = Set(shelf.books)
            for book in books.union((rows[membership] ?? [:]).keys) {
                try set(membership, book, books.contains(book), at: shelf.updated)
            }
        }
        try set("order", "shelves", file.shelves.map(\.id), at: time)
    }

    func shelves() throws -> Data? {
        let ids = rows.keys.filter { $0.hasPrefix("shelf/") }.map { String($0.dropFirst(6)) }.sorted()
        guard !ids.isEmpty else { return nil }
        let order = try object("order")["shelves"] as? [String] ?? []
        var file = ShelfFile()
        var seen = Set<String>()
        for id in order + ids where seen.insert(id).inserted {
            let row = "shelf/" + id
            let fields = try object(row)
            let members = try object("members/" + id)
            guard let name = fields["name"] as? String, !name.isEmpty, !id.isEmpty,
                  let created = fields["created"] as? UInt64, let deleted = fields["deleted"] as? Bool,
                  members.keys.allSatisfy(syncID) else { throw SyncError.unsafe }
            let books = members.filter { $0.value as? Bool == true }.keys.sorted()
            let updated = [row, "members/" + id].flatMap { (rows[$0] ?? [:]).values.map(\.time) }.max() ?? created
            file.shelves.append(Bookshelf(id: id, name: name, books: books, created: created, updated: updated, deleted: deleted))
        }
        return try JSONEncoder().encode(file)
    }

    mutating func recordSettings(_ data: Data, time: UInt64) throws {
        let fields = try syncObject(data)
        guard fields["version"] as? Int == 1 else { throw SyncError.unsafe }
        for (key, value) in fields where Self.preferences.contains(key) {
            try set("settings", key, value, at: time)
        }
        for theme in fields["themes"] as? [SyncObject] ?? [] {
            guard let name = theme["name"] as? String else { throw SyncError.unsafe }
            if !["Paper", "White", "Sepia", "Slate", "Night"].contains(name) {
                try set("themes", name, theme, at: time)
            }
        }
    }

    func settings(over data: Data) throws -> Data? {
        guard rows["settings"] != nil else { return nil }
        var fields = try syncObject(data)
        for (key, value) in try object("settings") where Self.preferences.contains(key) { fields[key] = value }
        let custom = try object("themes")
        var themes = (fields["themes"] as? [SyncObject] ?? []).filter { custom[$0["name"] as? String ?? ""] == nil }
        for key in custom.keys.sorted() {
            guard let theme = custom[key] as? SyncObject, theme["name"] as? String == key else { throw SyncError.unsafe }
            themes.append(theme)
        }
        fields["themes"] = themes
        return try syncData(fields)
    }
}
