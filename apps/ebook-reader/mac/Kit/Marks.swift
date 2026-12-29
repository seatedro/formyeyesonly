import Foundation

/// What a reader leaves in a book, in the engine's own format (core/marks.blood), so that the Mac app can read it too.

struct Anchor: Codable, Hashable {
    var path: String
    var section: Int
    var start: Int
    var end: Int
    var before: String
    var text: String
    var after: String
}

struct Position: Codable, Equatable {
    var anchor: Anchor
    var progress: Double
    var updated: UInt64
    var device = ""
}

struct Bookmark: Codable, Identifiable, Equatable {
    var id: String
    var anchor: Anchor
    var title = ""
    var created: UInt64
    var updated: UInt64
    var deleted = false
}

struct Highlight: Codable, Identifiable, Equatable {
    var id: String
    var anchor: Anchor
    var color = 0
    var note = ""
    var tags: [String] = []
    var created: UInt64
    var updated: UInt64
    var deleted = false
}

struct Marks: Codable, Equatable {
    var version = 1
    var book: BookInfo.Identity
    var position: Position?
    var bookmarks: [Bookmark] = []
    var highlights: [Highlight] = []
}

func milliseconds() -> UInt64 { UInt64(Date.now.timeIntervalSince1970 * 1000) }
