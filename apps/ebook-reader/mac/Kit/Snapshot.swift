import Foundation

struct Request: Decodable {
    var action: String
    var id: String
    var value: String
    var panel: String
    var shelf: String
    var series: String
    var detail: String
    var x: Float
    var y: Float
    var width: Float
    var height: Float
    var settings: String
}

struct Card: Encodable {
    var id: String
    var title: String
    var subtitle: String
    var progress: Double
    var series = ""
    var covers: [String]
    var status = ""

    init(_ item: LibraryItem, numbered: Bool = false) {
        id = item.id
        title = numbered ? item.numberedTitle : item.shortTitle
        subtitle = item.byline.isEmpty ? "Unknown author" : item.byline
        progress = item.progress
        covers = [item.id]
        if item.finished { status = "Finished" }
        else if item.opened != nil { status = item.progress < 0.005 ? "Just started" : "\(Int((item.progress * 100).rounded()))% read" }
    }

    init(_ group: Series) {
        self.init(group.current)
        title = group.name
        series = group.id
        subtitle = group.status
        covers += group.books.map(\.id).filter { $0 != id }.prefix(2)
    }
}

struct Line: Codable {
    var id = ""
    var title = ""
    var subtitle = ""
    var selected = false
    var kind = ""
}

struct Snapshot: Encodable {
    var cards: [Card] = []
    var shelves: [Line] = []
    var lines: [Line] = []
    var heading = ""
    var title = ""
    var author = ""
    var progress = 0.0
    var page = ""
    var selection = false
    var bookmarked = false
    var back = false
    var searching = false
    var reading = false
    var notice = ""
    var settings = ""
    var syncEnabled = false
    var syncLabel = "Library sync"
    var dark = false
    var busy = false
    var detail = ""
    var byline = ""
    var outcome = ""
    var source = ""

    mutating func library(_ store: Store, shelf: String, series: String, detail: String) {
        let chosen = store.shelves.visible.first { $0.id == shelf }
        let ids = Set(chosen?.books ?? [])
        let books = store.items.filter { chosen == nil || ids.contains($0.id) }
        shelves = store.shelves.visible.map {
            Line(id: $0.id, title: $0.name, subtitle: "\($0.books.count)", selected: $0.books.contains(detail))
        }
        heading = chosen?.name ?? "All Books"
        let volumes = books.filter { $0.series != nil && Series.key($0.series ?? "") == series }
        if !series.isEmpty, let name = volumes.first?.series {
            heading = name
            cards = Series(name: name, books: volumes).books.map { Card($0, numbered: true) }
        } else {
            let top = chosen == nil ? books.first : nil
            if let top { cards.append(Card(top)) }
            cards += Shelf.arranged(books, without: top?.id).map {
                switch $0 { case .book(let item): Card(item); case .series(let series): Card(series) }
            }
        }
        if let item = store.items.first(where: { $0.id == detail }) {
            self.detail = item.shown?.title ?? item.title
            byline = [item.byline, item.series].compactMap { $0 }.joined(separator: "  ·  ")
            if item.found != nil { source = item.prefersOwn == true ? "Use Open Library details" : "Use original details" }
            outcome = store.lookup(item.id)?.explanation ?? "Not yet looked up."
        }
    }
}

extension Store {
    func lookup(_ id: String) -> Lookup? {
        guard let data = try? Data(contentsOf: path(id, "lookup.json")) else { return nil }
        return try? LookupReport.decoder.decode(Lookup.self, from: data)
    }
}
