import Foundation

struct BookInfo: Decodable {
    struct Identity: Codable, Equatable { var identifier: String; var hash: String }
    struct Person: Decodable { var name: String; var role: String }
    struct Metadata: Decodable { var title: String; var authors: [Person]; var languages: [String]; var identifier: String; var description: String; var series: String; var seriesIndex: String }
    struct Section: Decodable { var path: String; var linear: Bool; var bytes: Int }
    struct Entry: Decodable { var title: String; var depth: Int; var section: Int; var fragment: String }

    var identity: Identity
    var metadata: Metadata
    var cover: String
    var sections: [Section]
    var contents: [Entry]
}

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
}

/// A shelf that the reader made. A book can be on several, and none of them owns it.
struct Bookshelf: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    /// The engine's hashes of the books' files, as in `LibraryItem.id`.
    var books: [String] = []
    var created: UInt64
    var updated: UInt64
    /// Kept after deletion, as marks are, so that two devices can be brought together.
    var deleted = false
}

/// The books of one series that are in the library, in reading order.
struct Series: Identifiable {
    var name: String
    var books: [LibraryItem]
    var id: String { Series.key(name) }

    static func key(_ name: String) -> String { name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces) }

    init(name: String, books: [LibraryItem]) {
        self.name = name
        self.books = books.sorted { ($0.number ?? .infinity, $0.shortTitle) < ($1.number ?? .infinity, $1.shortTitle) }
    }

    /// The one being read, else the first that isn't finished.
    var current: LibraryItem {
        books.filter { $0.opened != nil && !$0.finished }.max { $0.opened! < $1.opened! } ?? books.first { !$0.finished } ?? books[0]
    }

    var next: LibraryItem? {
        guard let i = books.firstIndex(where: { $0.id == current.id }) else { return nil }
        return books[(i + 1)...].first { !$0.finished }
    }

    var status: String {
        if books.allSatisfy(\.finished) { return "\(books.count) books, finished" }
        guard current.opened != nil, let n = current.number else { return "\(books.count) books" }
        return "\(books.count) books, on book \(numeral(n))"
    }
}

extension LibraryItem {
    var numberedTitle: String { number.map { "\(numeral($0)). \(shortTitle)" } ?? shortTitle }
}

func numeral(_ n: Double) -> String { n.formatted(.number.precision(.fractionLength(0...2))) }

/// What stands on the library's shelf.
enum Shelf: Identifiable {
    case book(LibraryItem), series(Series)

    var id: String {
        switch self {
        case .book(let item): item.id
        case .series(let series): "series " + series.id
        }
    }

    /// Everything but the book on top, if there is one. Two or more books of a series stand together, where the latest of them would.
    static func arranged(_ items: [LibraryItem], without top: String?) -> [Shelf] {
        let groups = Dictionary(grouping: items.filter { $0.series != nil }) { Series.key($0.series!) }
        var done = Set<String>(), out: [Shelf] = []
        for item in items {
            if let name = item.series, let books = groups[Series.key(name)], books.count > 1 {
                if done.insert(Series.key(name)).inserted { out.append(.series(Series(name: name, books: books))) }
            } else if item.id != top {
                out.append(.book(item))
            }
        }
        return out
    }
}
