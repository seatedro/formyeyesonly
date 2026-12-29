import Foundation

struct Passage: Decodable {
    var id: String?
    var kind: String?
    var title: String
    var section: Int
    var start: UInt32?
    var end: UInt32?
    var depth: Int?
    var text: String?
    var note: String?
    var before: String?
    var match: String?
    var after: String?

    /// The last few whole words before a match, so that a narrow list still shows the match itself.
    private var lead: String {
        let all = before ?? ""
        let near = all.suffix(16)
        guard near.count < all.count, let space = near.firstIndex(where: \.isWhitespace) else { return String(near) }
        return "…" + near[near.index(after: space)...]
    }

    func line(_ index: Int) -> Line {
        let label = text ?? (match == nil ? title : lead + (match ?? "") + (after ?? ""))
        let caption = note?.isEmpty == false ? (note ?? "") : start == nil ? "" : title
        let indent = String(repeating: "  ", count: min(5, max(0, depth ?? 0)))
        return Line(id: id ?? "\(index)", title: indent + label, subtitle: caption, kind: kind ?? "")
    }
}

final class Reader {
    let handle: OpaquePointer
    let item: LibraryItem
    var lines: [Passage] = []
    var settings = ""
    var width: Float = 0
    var height: Float = 0
    var scroll = false
    var color: UInt32 = 0

    init(handle: OpaquePointer, item: LibraryItem) {
        self.handle = handle
        self.item = item
    }

    deinit { book_reader_close(handle) }

    var state: BookState {
        var s = BookState()
        book_reader_state(handle, &s)
        return s
    }

    func layout(_ req: Request) throws {
        guard width != req.width || height != req.height || settings != req.settings else { return }
        let bytes = Array(req.settings.utf8)
        guard book_reader_layout(handle, bytes, bytes.count, req.width, req.height) == 1 else { throw Problem.unreadable }
        width = req.width
        height = req.height
        settings = req.settings
        scroll = (try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any])?["flow"] as? String == "scroll"
    }

    func passages(_ panel: String) throws -> [Passage] {
        let data: Data
        switch panel {
        case "Contents": data = try fetch { book_reader_contents(handle, $0, $1, $2) }
        case "Search": data = try fetch { book_reader_results(handle, $0, $1, $2) }
        case "Notes": data = try fetch { book_reader_marks(handle, $0, $1, $2) }
        default: return []
        }
        return try JSONDecoder().decode([Passage].self, from: data)
    }

    func snapshot(_ panel: String, _ result: inout Snapshot) throws {
        let s = state
        result.reading = true
        result.title = item.shortTitle
        result.author = item.byline
        result.progress = s.progress
        result.page = scroll || s.book_pages == 0 ? "\(Int(s.progress * 100))%" : "\(s.book_page) of \(s.book_pages)"
        result.selection = s.selection_end > s.selection_start
        result.bookmarked = s.bookmarked != 0
        result.back = s.can_go_back != 0
        result.searching = s.searching != 0
        lines = try passages(panel)
        result.lines = lines.enumerated().map { i, passage in
            var line = passage.line(i)
            line.selected = panel == "Contents" && i == s.entry
            return line
        }
    }

    func selection() throws -> String {
        let s = state
        let data = try fetch { book_reader_text(handle, UInt64(s.selection_section), s.selection_start, s.selection_end, $0, $1, $2) }
        return String(decoding: data, as: UTF8.self)
    }

    func highlight() throws -> String {
        var id = [UInt8](repeating: 0, count: 256)
        var n: UInt64 = 0
        guard book_reader_highlight_id(handle, color, &id, id.count, &n) == 1, n <= id.count else { throw Problem.unsafe }
        return String(decoding: id.prefix(Int(n)), as: UTF8.self)
    }

    func execute(_ req: Request, native: Native) throws {
        try layout(req)
        let r = handle
        let key = Array(req.id.utf8)
        switch req.action {
        case "previous": book_reader_turn(r, -1)
        case "next": book_reader_turn(r, 1)
        case "wheel": book_reader_scroll(r, req.y)
        case "back": book_reader_back(r)
        case "seek": book_reader_go_progress(r, Double(req.x))
        case "bookmark": guard book_reader_toggle_bookmark(r) == 1 else { throw Problem.unsafe }
        case "search":
            let bytes = Array(req.value.utf8)
            book_reader_search(r, bytes, bytes.count)
        case "go":
            guard let i = Int(req.value), lines.indices.contains(i) else { return }
            let p = lines[i]
            if let start = p.start, p.section >= 0 {
                book_reader_go(r, UInt64(p.section), start)
                if let end = p.end, p.match != nil { book_reader_select(r, UInt64(p.section), start, end) }
            } else { book_reader_go_entry(r, UInt64(i)) }
        case "press": book_reader_select_at(r, req.x, req.y, Int32(req.value) ?? 0)
        case "drag": book_reader_select_to(r, req.x, req.y)
        case "click":
            var box = book_Box()
            let hit = book_reader_hit(r, req.x, req.y, &box)
            if hit == 1 || hit == 2 { book_reader_follow(r) }
            if hit == 3 || hit == 5 {
                let text = String(decoding: try fetch { book_reader_hit_text(r, $0, $1, $2) }, as: UTF8.self)
                if hit == 3 { native.link(text) } else { try note(text, native) }
            }
        case "copy": native.copy(try selection())
        case "define": native.define(try selection())
        case "highlight":
            color = UInt32(req.value) ?? color
            _ = try highlight()
        case "note": try note(req.id, native)
        case "remove":
            guard book_reader_remove_mark(r, key, key.count) == 1 else { throw Problem.unsafe }
        default: break
        }
    }

    func note(_ key: String, _ native: Native) throws {
        let old = key.isEmpty ? nil : try passages("Notes").first { $0.id == key }
        guard let text = native.edit(old?.note ?? "") else { return }
        let id = Array((try key.isEmpty ? highlight() : key).utf8)
        let bytes = Array(text.utf8)
        guard book_reader_set_note(handle, id, id.count, bytes, bytes.count) == 1 else { throw Problem.unsafe }
    }
}
