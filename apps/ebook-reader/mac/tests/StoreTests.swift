import Foundation

@main
struct StoreTests {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let sample = URL(fileURLWithPath: CommandLine.arguments[2])
        let original = try Data(contentsOf: sample)
        let book = try Publication(sample)
        let id = book.info.identity.hash
        precondition(id.count == 64 && book.info.metadata.title == "Sample")
        let store = try Store(root: root)
        for _ in 0..<2 { try store.add(book.bytes, info: book.info, cover: nil, fallback: "Untitled") }
        let copy = try Data(contentsOf: root.appendingPathComponent("Books/\(id)/book.epub"))
        let untouched = try Data(contentsOf: sample)
        precondition(store.items.count == 1 && original == copy && original == untouched)

        let url = store.path(id, "item.json")
        let iphone = """
        {"id":"\(id)","title":"Winter","author":"A. Reader","added":800000000.5,"opened":800001000,
        "progress":0.4,"hasCover":true,"ownSeries":"Seasons","ownNumber":4,
        "found":{"title":"Winter Days","author":"Anya Reader","series":"Four Seasons","number":2,
        "about":"A book","cover":true,"source":"/works/OL42W"},"checked":800001200,"prefersOwn":false,"extension":"keep"}
        """
        try Data(iphone.utf8).write(to: url)
        let second = try Store(root: root)
        let item = second.items[0]
        precondition(item.added.timeIntervalSinceReferenceDate == 800000000.5)
        precondition(item.shown?.cover == true && item.series == "Four Seasons" && item.number == 2)
        try second.change(id) { $0.prefersOwn = true; $0.progress = 0.6; $0.opened = .now }
        let updated = try JSONDecoder().decode(LibraryItem.self, from: Data(contentsOf: url))
        let fields = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        precondition(updated.series == "Seasons" && updated.found == item.found && updated.progress == 0.6)
        precondition(fields["extension"] as? String == "keep")
        var other = item
        other.id = "other"
        other.found?.number = 1
        other.opened = nil
        let group = Series(name: "Four Seasons", books: [item, other])
        precondition(group.books[0].id == "other" && group.status == "2 books, on book 2")
        precondition(Shelf.arranged([item, other], without: item.id).count == 1)

        try second.edit("new", id: "", value: " Fiction  ")
        let fiction = second.shelves.visible[0].id
        try second.edit("toggle", id: fiction, value: id)
        try second.edit("new", id: "", value: "Summer")
        let summer = second.shelves.visible[1].id
        try second.edit("toggle", id: summer, value: id)
        try second.edit("up", id: summer, value: "")
        let third = try Store(root: root)
        precondition(third.shelves.visible.map(\.name) == ["Summer", "Fiction"])
        try third.edit("delete", id: fiction, value: "")
        let saved = try Store(root: root).shelves
        precondition(saved.visible[0].books == [id] && saved.shelves.last?.deleted == true)
        precondition(saved.shelves[0].created > 1_600_000_000_000)

        let anchor = Anchor(path: "text.xhtml", section: 0, start: 1, end: 5, before: "S", text: "ampl", after: "e")
        let uuid = UUID().uuidString
        let highlight = Highlight(id: uuid, anchor: anchor, color: 2, note: "一\nTwo", tags: ["test"], created: milliseconds(), updated: milliseconds())
        let position = Position(anchor: anchor, progress: 0.2, updated: milliseconds())
        let marks = Marks(book: book.info.identity, position: position, highlights: [highlight])
        let file = store.path(id, "marks.json")
        try JSONEncoder().encode(marks).write(to: file)
        let input = Array(try third.marks(id)!)
        let tidy = try fetch { book_marks_tidy(input, input.count, $0, $1, $2) }
        let decoded = try JSONDecoder().decode(Marks.self, from: tidy)
        precondition(decoded == marks)
        try third.save(tidy, to: file)
        let again = try Store(root: root).marks(id)
        precondition(again == tidy)

        let shelfURL = root.appendingPathComponent("shelves.json")
        for contents in ["{\"version\":2,\"shelves\":[]}", "{not JSON", "{}"] {
            let bytes = Data(contents.utf8)
            try bytes.write(to: shelfURL)
            try bytes.write(to: file)
            let locked = try Store(root: root)
            do { try locked.edit("new", id: "", value: "Do not overwrite"); fatalError() } catch {}
            do { _ = try locked.marks(id); fatalError() } catch {}
            do { try locked.save(tidy, to: file); fatalError() } catch {}
            let protected = try [shelfURL, file].map { try Data(contentsOf: $0) }
            precondition(protected == [bytes, bytes])
        }
        try Data("{\"version\":2}".utf8).write(to: url)
        do { try third.change(id) { $0.progress = 0 }; fatalError() } catch {}
        let corrupt = try Store(root: root)
        precondition(corrupt.items.isEmpty)
        do { try corrupt.add(book.bytes, info: book.info, cover: nil, fallback: "New"); fatalError() } catch {}

        let docs = try JSONDecoder().decode([OpenLibrary.Doc].self, from: Data("""
        [{"key":"a","title":"Winter","author_name":["Bill Reader"]},{"key":"b","title":"The Winter","author_name":["Anya Reader"]}]
        """.utf8))
        precondition(OpenLibrary.best(docs, title: "Winter: A Novel", author: "A. Reader") == 1)
        precondition(OpenLibrary.best(docs, title: "Summer", author: "A. Reader") == nil)
        precondition(OpenLibrary.best(docs, title: "Winter", author: "") == nil)
        precondition(OpenLibrary.best(docs, title: "Winter", author: "Z. Reader") == nil)
        print("EPUB, Swift dates, item fields, marks ABI, shelf order/deletion, series, matching and write guards passed")
    }
}
