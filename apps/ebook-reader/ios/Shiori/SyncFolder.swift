import Foundation

struct SyncCursor: Codable, Equatable {
    var ledger = SyncLedger()
    var excluded = Set<String>()
}

struct SyncActions: Codable {
    var remove: [String: UInt64] = [:]
    var evict = Set<String>()
    var download = false

    static func load(_ root: URL) throws -> Self {
        let file = root.appendingPathComponent("SyncActions.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    func save(_ root: URL) throws {
        try JSONEncoder().encode(self).write(to: root.appendingPathComponent("SyncActions.json"), options: .atomic)
    }
}

private struct SyncFile: Equatable {
    var size: Int
    var date: Date
    var inode: UInt64

    static func read(_ url: URL, directory: Bool = false) throws -> Self? {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
        guard attributes[.type] as? FileAttributeType == (directory ? .typeDirectory : .typeRegular),
              let date = attributes[.modificationDate] as? Date, let size = attributes[.size] as? Int,
              let inode = attributes[.systemFileNumber] as? UInt64 else { throw SyncError.unsafe }
        return Self(size: size, date: date, inode: inode)
    }

    var stamp: UInt64 { UInt64(max(0, date.timeIntervalSince1970 * 1000)) }
}

final class SyncPass {
    private let fm = FileManager.default
    private let root: URL
    private let state: URL
    private let stage: URL
    private let defaults: Data
    private let bookID: (URL) throws -> String
    private let coverID: (Data) -> String
    private var observed: [URL: SyncFile?] = [:]
    private var writes: [URL: Data] = [:]
    private var additions = Set<String>()
    private var removals = Set<String>()
    private var cursor = SyncCursor()
    private var previous: SyncCursor?
    private var actions = SyncActions()
    private var books: URL { root.appendingPathComponent("Books") }
    private var offline: URL { root.appendingPathComponent("Removed Downloads") }
    private var cursorFile: URL { state.appendingPathComponent("SyncCursor.json") }
    private var settings: URL { root.appendingPathComponent("settings.json") }
    private var shelves: URL { root.appendingPathComponent("shelves.json") }
    private let covers = ["cover.jpg", "cover-found.jpg"]
    var changed: Bool { !writes.isEmpty || !additions.isEmpty || !removals.isEmpty }

    init(root: URL, state: URL? = nil, defaults: Data, bookID: @escaping (URL) throws -> String, coverID: @escaping (Data) -> String) throws {
        self.root = root
        self.state = state ?? root
        self.defaults = defaults
        self.bookID = bookID
        self.coverID = coverID
        stage = root.appendingPathComponent(".sync-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
    }

    deinit { try? fm.removeItem(at: stage) }

    private func observe(_ url: URL) throws -> SyncFile? {
        let file = try SyncFile.read(url)
        observed.updateValue(file, forKey: url)
        return file
    }

    private func capture() throws {
        if try observe(cursorFile) != nil {
            cursor = try JSONDecoder().decode(SyncCursor.self, from: Data(contentsOf: cursorFile))
            guard cursor.ledger.version == 1 else { throw SyncError.unsafe }
            previous = cursor
        }
        _ = try observe(state.appendingPathComponent("SyncActions.json"))
        actions = try SyncActions.load(state)
        if actions.download { cursor.excluded.removeAll() }
        if let file = try observe(settings) {
            try cursor.ledger.recordSettings(Data(contentsOf: settings), time: file.stamp)
        }
        if let file = try observe(shelves) {
            try cursor.ledger.recordShelves(Data(contentsOf: shelves), time: file.stamp)
        }
        guard try SyncFile.read(books, directory: true) != nil else { throw SyncError.changed }
        for folder in try fm.contentsOfDirectory(at: books, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            let id = folder.lastPathComponent
            let item = folder.appendingPathComponent("item.json")
            guard syncID(id), try SyncFile.read(folder, directory: true) != nil,
                  let file = try observe(item), try observe(folder.appendingPathComponent("book.epub")) != nil
            else { throw SyncError.unsafe }
            cursor.excluded.remove(id)
            if try cursor.ledger.object("deleted")[id] as? Bool == true, actions.remove[id] == nil {
                try cursor.ledger.set("deleted", id, false, at: file.stamp)
            }
            try cursor.ledger.recordItem(Data(contentsOf: item), id: id, time: file.stamp)
            let marks = folder.appendingPathComponent("marks.json")
            if try observe(marks) != nil { try cursor.ledger.recordMarks(Data(contentsOf: marks), id: id) }
            for name in covers {
                let url = folder.appendingPathComponent(name)
                if let file = try observe(url) {
                    try cursor.ledger.set("covers/" + id, name, coverID(Data(contentsOf: url)), at: file.stamp)
                }
            }
        }
        for (id, time) in actions.remove {
            guard syncID(id) else { throw SyncError.unsafe }
            try cursor.ledger.set("deleted", id, true, at: time)
        }
    }

    static func register(in folder: URL, device: UUID) throws {
        let file = folder.appendingPathComponent("Shiori-\(device).json")
        try JSONEncoder().encode(SyncLedger()).write(to: file, options: .withoutOverwriting)
    }

    private func available(_ url: URL, needsBytes: Bool = true) throws -> Bool {
        #if canImport(Darwin)
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        if fm.fileExists(atPath: placeholder.path) {
            if !needsBytes { return true }
            try fm.startDownloadingUbiquitousItem(at: url)
            throw SyncError.waiting
        }
        if let info = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey]) {
            if info.ubiquitousItemHasUnresolvedConflicts == true { throw SyncError.unsafe }
            if needsBytes, info.isUbiquitousItem == true, info.ubiquitousItemDownloadingStatus != .current {
                try fm.startDownloadingUbiquitousItem(at: url)
                throw SyncError.waiting
            }
        }
        #endif
        return try SyncFile.read(url) != nil
    }

    func prepare(folder: URL, device: UUID, checkAccount: () throws -> Void = {}, validateSettings: (Data) throws -> Void = { _ in }) throws {
        guard try SyncFile.read(folder, directory: true) != nil else { throw SyncError.access }
        let own = folder.appendingPathComponent("Shiori-\(device).json")
        guard try available(own) else { throw SyncError.access }
        try capture()
        let local = cursor.ledger
        var published: SyncLedger?
        for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let name = file.lastPathComponent
            if name.hasPrefix(".Shiori-"), name.hasSuffix(".icloud") {
                #if canImport(Darwin)
                try fm.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(String(name.dropFirst().dropLast(7))))
                #endif
                throw SyncError.waiting
            }
            guard name.hasPrefix("Shiori-"), name.hasSuffix(".json") else { continue }
            guard try available(file) else { throw SyncError.waiting }
            let ledger = try JSONDecoder().decode(SyncLedger.self, from: Data(contentsOf: file))
            try cursor.ledger.join(ledger)
            if name == own.lastPathComponent { published = ledger }
        }
        guard let published else { throw SyncError.access }
        let deleted = try cursor.ledger.object("deleted")
        for id in cursor.ledger.ids {
            guard syncID(id) else { throw SyncError.unsafe }
            let source = books.appendingPathComponent(id)
            let present = try SyncFile.read(source, directory: true) != nil
            if present && local.rows["item/" + id] == nil { throw SyncError.changed }
            if deleted[id] as? Bool == true {
                if present { removals.insert(id) }
                continue
            }
            guard !cursor.excluded.contains(id) else { continue }
            let target = present ? source : stage.appendingPathComponent(id)
            if !present {
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
                additions.insert(id)
            }
            let epub = target.appendingPathComponent("book.epub")
            let asset = folder.appendingPathComponent(id + ".epub")
            if try !available(asset, needsBytes: !present || actions.evict.contains(id)) {
                guard present else { throw SyncError.waiting }
                guard try bookID(epub) == id else { throw SyncError.unsafe }
                try checkAccount()
                try publish(epub, to: asset)
            }
            if !present {
                try fm.copyItem(at: asset, to: epub)
                guard try bookID(epub) == id else { throw SyncError.unsafe }
            }
            if actions.evict.contains(id), present {
                #if canImport(Darwin)
                let info = try asset.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey])
                if info.isUbiquitousItem == true, info.ubiquitousItemIsUploaded != true { throw SyncError.pending }
                #endif
                guard try bookID(asset) == id, fm.contentsEqual(atPath: epub.path, andPath: asset.path) else { throw SyncError.pending }
                cursor.excluded.insert(id)
                removals.insert(id)
            }
            let refs = try cursor.ledger.object("covers/" + id)
            for name in covers {
                guard let ref = refs[name] as? String else { continue }
                guard syncID(ref) else { throw SyncError.unsafe }
                let cover = target.appendingPathComponent(name)
                let remote = folder.appendingPathComponent(ref + ".jpg")
                let current = try local.object("covers/" + id)[name] as? String
                let needsCover = !present || current != ref || !fm.fileExists(atPath: cover.path)
                if try !available(remote, needsBytes: needsCover) {
                    guard present, current == ref else { throw SyncError.waiting }
                    try checkAccount()
                    try publish(cover, to: remote)
                }
                if needsCover {
                    let data = try Data(contentsOf: remote)
                    guard coverID(data) == ref else { throw SyncError.unsafe }
                    if present { writes[cover] = data } else { try data.write(to: cover) }
                }
            }
            try plan(cursor.ledger.item(id), to: target.appendingPathComponent("item.json"), new: !present)
            try plan(cursor.ledger.marks(id), to: target.appendingPathComponent("marks.json"), new: !present)
        }
        try plan(cursor.ledger.shelves(), to: shelves)
        let base = fm.fileExists(atPath: settings.path) ? try Data(contentsOf: settings) : defaults
        if let data = try cursor.ledger.settings(over: base) {
            try validateSettings(data)
            try plan(data, to: settings)
        }
        if published != cursor.ledger {
            try checkLocal()
            guard try available(own) else { throw SyncError.access }
            try checkAccount()
            try JSONEncoder().encode(cursor.ledger).write(to: own, options: .atomic)
        }
    }

    private func publish(_ source: URL, to remote: URL) throws {
        let temp = remote.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try fm.copyItem(at: source, to: temp)
        try fm.moveItem(at: temp, to: remote)
    }

    private func plan(_ data: Data?, to url: URL, new: Bool = false) throws {
        guard let data else { return }
        if new { try data.write(to: url); return }
        if fm.fileExists(atPath: url.path), try syncData(syncObject(Data(contentsOf: url))) == syncData(syncObject(data)) { return }
        writes[url] = data
    }

    private func checkLocal() throws {
        for (url, file) in observed where try SyncFile.read(url) != file { throw SyncError.changed }
        for id in additions where fm.fileExists(atPath: books.appendingPathComponent(id).path) { throw SyncError.changed }
    }

    func commit() throws {
        try checkLocal()
        if !changed, cursor == previous, actions.remove.isEmpty, actions.evict.isEmpty, !actions.download { return }
        let archive = root.appendingPathComponent("Sync Recovery").appendingPathComponent(UUID().uuidString)
        if !removals.isEmpty || !writes.isEmpty {
            try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        }
        for (url, data) in writes {
            if fm.fileExists(atPath: url.path) {
                let backup = archive.appendingPathComponent(url.deletingLastPathComponent().lastPathComponent + "-" + url.lastPathComponent)
                try fm.copyItem(at: url, to: backup)
            }
            try data.write(to: url, options: .atomic)
        }
        for id in additions { try fm.moveItem(at: stage.appendingPathComponent(id), to: books.appendingPathComponent(id)) }
        for id in cursor.ledger.ids where !cursor.excluded.contains(id) {
            let previous = offline.appendingPathComponent(id)
            let active = books.appendingPathComponent(id)
            guard fm.fileExists(atPath: previous.path), fm.fileExists(atPath: active.path) else { continue }
            for name in ["Narration", "lookup.json"] {
                let source = previous.appendingPathComponent(name), target = active.appendingPathComponent(name)
                if fm.fileExists(atPath: source.path), !fm.fileExists(atPath: target.path) {
                    try fm.moveItem(at: source, to: target)
                }
            }
            try fm.createDirectory(at: archive, withIntermediateDirectories: true)
            try fm.moveItem(at: previous, to: archive.appendingPathComponent(id + "-previous"))
        }
        for id in removals {
            let evicted = cursor.excluded.contains(id)
            if evicted { try fm.createDirectory(at: offline, withIntermediateDirectories: true) }
            let saved = (evicted ? offline : archive).appendingPathComponent(id)
            try fm.moveItem(at: books.appendingPathComponent(id), to: saved)
            if evicted { try fm.removeItem(at: saved.appendingPathComponent("book.epub")) }
        }
        if cursor != previous {
            try JSONEncoder().encode(cursor).write(to: cursorFile, options: .atomic)
        }
        if !actions.remove.isEmpty || !actions.evict.isEmpty || actions.download { try SyncActions().save(state) }
    }
}
