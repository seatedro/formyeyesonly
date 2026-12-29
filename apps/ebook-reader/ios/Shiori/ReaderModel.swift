import Observation
import SwiftUI

/// A page as it was laid out, with its picture.
struct Page {
    var section: Int
    var index: Int
    var count: Int
    var range: Range<Int>
    var chapter: Chapter
    var image: CGImage
}

/// Lays out and draws pages, on its own queue. Only `queue` may use its properties.
final class Typesetter: @unchecked Sendable {
    let queue = DispatchQueue(label: "typesetter", qos: .userInteractive)
    let book: Book
    private var chapters: [Int: (chapter: Chapter, layout: Int)] = [:]
    private var settings = Data()
    private var size = CGSize.zero
    private var scale: CGFloat = 3
    private var layout = 0
    var marks: [Int: [Mark]] = [:]

    init(book: Book) { self.book = book }

    func use(_ settings: Data, size: CGSize, scale: CGFloat) {
        guard settings != self.settings || size != self.size || scale != self.scale else { return }
        self.settings = settings
        self.size = size
        self.scale = scale
        layout += 1
    }

    func chapter(_ section: Int) -> Chapter? {
        guard section >= 0, section < book.info.sections.count, size.width > 0 else { return nil }
        if let known = chapters[section], known.layout == layout { return known.chapter }
        guard let chapter = try? chapters[section]?.chapter ?? book.chapter(section), (try? chapter.layOut(settings, size: size)) != nil else { return nil }
        chapters[section] = (chapter, layout)
        if chapters.count > 5 { chapters = chapters.filter { abs($0.key - section) <= 2 } }
        return chapter
    }

    func page(_ index: Int, of chapter: Chapter) -> Page? {
        guard let image = chapter.image(page: index, marks: marks[chapter.section] ?? [], size: size, scale: scale) else { return nil }
        return Page(section: chapter.section, index: index, count: chapter.pages, range: chapter.range(ofPage: index), chapter: chapter, image: image)
    }

    func page(section: Int, offset: Int) -> Page? { chapter(section).flatMap { page($0.page(of: offset), of: $0) } }

    func after(_ p: Page) -> Page? {
        if p.index + 1 < p.count { return chapter(p.section).flatMap { page(p.index + 1, of: $0) } }
        return neighbour(p.section, 1).flatMap { page(0, of: $0) }
    }

    func before(_ p: Page) -> Page? {
        if p.index > 0 { return chapter(p.section).flatMap { page(p.index - 1, of: $0) } }
        return neighbour(p.section, -1).flatMap { page($0.pages - 1, of: $0) }
    }

    /// The next section in a direction that has something on it.
    private func neighbour(_ section: Int, _ step: Int) -> Chapter? {
        var s = section + step
        while s >= 0, s < book.info.sections.count {
            if book.info.sections[s].linear, let c = chapter(s), c.pages > 0, c.text.contains(where: { !$0.isWhitespace }) { return c }
            s += step
        }
        return nil
    }
}

@MainActor @Observable
final class ReaderModel {
    struct Place: Equatable { var section: Int; var offset: Int }
    struct Footnote: Identifiable { let id = UUID(); var text: String }

    let item: LibraryItem
    let book: Book
    private(set) var page: Page? { didSet { measureChapter() } }
    @ObservationIgnored lazy var voice = Narration(reader: self)
    private(set) var minutesLeft = 0
    private(set) var opensChapter = false
    private(set) var palette: Palette
    private(set) var marks: Marks
    var footnote: Footnote?
    /// The highlight whose note is being written.
    var noting: Highlight?
    /// Where the reader was before following a link.
    var returnPlace: Place?

    /// Stays where the reader put it, whatever the settings do to the pages.
    @ObservationIgnored private(set) var place: Place
    /// Told how far the reader is whenever that is saved.
    @ObservationIgnored var onSave: (Double) -> Void = { _ in }
    @ObservationIgnored weak var pager: PagerView?
    @ObservationIgnored let typesetter: Typesetter
    @ObservationIgnored private var settings: ReaderSettings
    @ObservationIgnored private var size = CGSize.zero
    @ObservationIgnored private var insets = UIEdgeInsets.zero
    @ObservationIgnored private var scale: CGFloat = 3
    @ObservationIgnored private var request = Request()
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var mayWrite = true
    @ObservationIgnored private var moved = false
    /// For each section, its length and where the entries of the contents start in it.
    @ObservationIgnored private var sections: [Int: (length: Int, starts: [(title: String, offset: Int)])] = [:]

    /// The newest thing asked of the typesetter, so that it can skip older ones.
    private final class Request: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        func next() -> Int { lock.withLock { number += 1; return number } }
        func isLatest(_ n: Int) -> Bool { lock.withLock { n == number } }
    }

    init(item: LibraryItem, settings: ReaderSettings) throws {
        self.item = item
        self.settings = settings
        book = try Book(url: item.file)
        typesetter = Typesetter(book: book)
        palette = Palette(settings.json)
        marks = Marks(book: book.info.identity)
        place = Place(section: 0, offset: 0)
        if let data = try? Data(contentsOf: item.marks) {
            if let saved = try? JSONDecoder().decode(Marks.self, from: data), saved.version == 1 { marks = saved } else { mayWrite = false }
        }
        if let anchor = marks.position?.anchor {
            place = Place(section: book.section(path: anchor.path) ?? min(anchor.section, max(book.info.sections.count - 1, 0)), offset: anchor.start)
        }
        let byPage = markRanges()
        typesetter.queue.async { [typesetter] in typesetter.marks = byPage }
    }

    /// How long the rest of the chapter takes at an ordinary pace.
    private func measureChapter() {
        guard let page else { return }
        let starts = book.info.contents.filter { $0.section == page.section }.map { $0.fragment.isEmpty ? 0 : page.chapter.offset(ofID: $0.fragment) ?? 0 }
        opensChapter = page.index == 0 || starts.contains { page.range.contains($0) }
        let end = starts.filter { $0 >= page.range.upperBound }.min() ?? page.chapter.length
        let start = starts.filter { $0 < page.range.upperBound }.max() ?? 0
        // Title pages and the like are no chapters to be timed.
        minutesLeft = end - start < 2700 ? 0 : max(Int((Double(end - page.range.lowerBound) / 1350).rounded(.up)), 1)
    }

    // Showing pages

    func resize(_ size: CGSize, insets: UIEdgeInsets, scale: CGFloat) {
        guard size != self.size || insets != self.insets, size.width > 0 else { return }
        self.size = size
        self.insets = insets
        self.scale = scale
        show()
    }

    func use(_ settings: ReaderSettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        palette = Palette(settings.json)
        show()
    }

    func go(to place: Place, from old: Place? = nil) {
        voice.leavePage()
        returnPlace = old
        self.place = place
        moved = true
        show(fade: true)
        save()
    }

    func followVoice(_ passage: ReadingTimes.Passage) {
        let next = Place(section: passage.section, offset: passage.word.lowerBound)
        guard place != next else { return }
        place = next
        moved = true
        if page?.section != next.section || page?.range.contains(next.offset) != true { show() }
    }

    func go(toProgress progress: Double) {
        let at = book.place(at: progress)
        let length = typesetter.queue.sync { typesetter.chapter(at.section)?.length ?? 0 }
        go(to: Place(section: at.section, offset: Int(Double(length) * at.part)), from: place)
    }

    func open(_ entry: BookInfo.Entry) {
        guard entry.section >= 0 else { return }
        go(to: Place(section: entry.section, offset: offset(entry.fragment, in: entry.section)))
    }

    private func offset(_ fragment: String, in section: Int) -> Int {
        fragment.isEmpty ? 0 : typesetter.queue.sync { typesetter.chapter(section)?.offset(ofID: fragment) ?? 0 }
    }

    /// Lays out only the section being read, shows its page, and then prepares the pages beside it.
    private func show(fade: Bool = false) {
        guard size.width > 0 else { return }
        var s = settings
        // Lines of only a few words would be torn apart to fill the width.
        if (size.width - s.marginLeft - s.marginRight - insets.left - insets.right) / (s.fontSize * 0.45) < 30 { s.align = "start" }
        s.marginTop += insets.top
        s.marginBottom += insets.bottom
        s.marginLeft += insets.left
        s.marginRight += insets.right
        let json = s.json, place = place, size = size, scale = scale, number = request.next(), request = request
        typesetter.queue.async { [typesetter, weak self] in
            guard request.isLatest(number) else { return }
            typesetter.use(json, size: size, scale: scale)
            guard let page = typesetter.page(section: place.section, offset: place.offset) ?? typesetter.page(section: 0, offset: 0) else { return }
            DispatchQueue.main.async {
                guard let self, request.isLatest(number) else { return }
                self.page = page
                self.pager?.show(page, fade: fade)
            }
            Self.prepare(page, typesetter, request, number, self)
        }
    }

    nonisolated private static func prepare(_ page: Page, _ typesetter: Typesetter, _ request: Request, _ number: Int, _ model: ReaderModel?) {
        guard request.isLatest(number) else { return }
        let next = typesetter.after(page)
        guard request.isLatest(number) else { return }
        let previous = typesetter.before(page)
        DispatchQueue.main.async { if request.isLatest(number) { model?.pager?.setNeighbours(preceding: previous, following: next) } }
    }

    /// For a turn that comes before the page is ready.
    func neighbour(_ step: Int) -> Page? {
        guard let page else { return nil }
        return typesetter.queue.sync { step > 0 ? typesetter.after(page) : typesetter.before(page) }
    }

    func turned(to page: Page) {
        voice.leavePage()
        self.page = page
        place = Place(section: page.section, offset: page.range.lowerBound)
        moved = true
        let number = request.next(), request = request
        typesetter.queue.async { [typesetter, weak self] in Self.prepare(page, typesetter, request, number, self) }
        save()
    }

    // What the reader sees about the place

    var progress: Double {
        guard let page else { return marks.position?.progress ?? 0 }
        if page.index + 1 == page.count, page.section + 1 == book.info.sections.count { return 1 }
        return book.progress(section: page.section, part: Double(page.range.lowerBound) / Double(max(page.chapter.length, 1)))
    }

    var currentEntry: Int? {
        guard let page else { return nil }
        return book.info.contents.lastIndex {
            $0.section >= 0 && ($0.section < page.section || ($0.section == page.section && ($0.fragment.isEmpty || (page.chapter.offset(ofID: $0.fragment) ?? 0) < max(page.range.upperBound, 1))))
        }
    }

    var chapterTitle: String { currentEntry.map { book.info.contents[$0].title } ?? item.title }

    func title(at progress: Double) -> String {
        let place = book.place(at: progress)
        return title(section: place.section) { Int(Double($0) * place.part) }
    }

    func chapterTitle(of highlight: Highlight) -> String { title(section: highlight.anchor.section) { _ in highlight.anchor.start } }

    /// The entry of the contents that a place falls under. `offset` is given the length of the section.
    private func title(section: Int, offset: (Int) -> Int) -> String {
        if sections[section] == nil {
            let chapter = try? book.chapter(section)
            let starts = book.info.contents.filter { $0.section == section }.map { ($0.title, $0.fragment.isEmpty ? 0 : chapter?.offset(ofID: $0.fragment) ?? 0) }
            sections[section] = (chapter?.length ?? 0, starts)
        }
        let known = sections[section]!, at = offset(known.length)
        return known.starts.last { $0.offset <= at }?.title ?? book.info.contents.last { $0.section >= 0 && $0.section < section }?.title ?? item.title
    }

    /// Highlights in the order of the book.
    var notes: [Highlight] { marks.highlights.filter { !$0.deleted }.sorted { ($0.anchor.section, $0.anchor.start) < ($1.anchor.section, $1.anchor.start) } }

    // Links

    func follow(_ link: Chapter.Link) {
        if link.path.isEmpty {
            if let url = URL(string: link.url), ["http", "https", "mailto"].contains(url.scheme?.lowercased()) { UIApplication.shared.open(url) }
            return
        }
        guard let section = book.section(path: link.path) else { return }
        if link.note, let text = typesetter.queue.sync(execute: { typesetter.chapter(section).flatMap { c in c.note(link.fragment).map { c.string($0) } } }) {
            footnote = Footnote(text: text.replacingOccurrences(of: "\u{fffc}", with: "").trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            go(to: Place(section: section, offset: offset(link.fragment, in: section)), from: place)
        }
    }

    // Highlights

    private func markRanges() -> [Int: [Mark]] {
        Dictionary(grouping: marks.highlights.filter { !$0.deleted }, by: \.anchor.section).mapValues { $0.map { Mark(range: $0.anchor.start..<max($0.anchor.start, $0.anchor.end), color: $0.color) } }
    }

    func highlight(at offset: Int) -> Highlight? {
        guard let page else { return nil }
        return marks.highlights.last { !$0.deleted && $0.anchor.section == page.section && $0.anchor.start <= offset && offset < $0.anchor.end }
    }

    @discardableResult
    func addHighlight(_ range: Range<Int>) -> Highlight? {
        guard let page, let anchor = page.chapter.anchor(range) else { return nil }
        let now = milliseconds()
        let new = Highlight(id: UUID().uuidString, anchor: anchor, color: UserDefaults.standard.integer(forKey: "highlightColor"), created: now, updated: now)
        marks.highlights.append(new)
        marksChanged()
        return new
    }

    func changeHighlight(_ id: String, _ change: (inout Highlight) -> Void) {
        guard let i = marks.highlights.firstIndex(where: { $0.id == id }) else { return }
        change(&marks.highlights[i])
        marks.highlights[i].updated = milliseconds()
        marksChanged()
    }

    private func marksChanged() {
        let ranges = markRanges()
        typesetter.queue.async { [typesetter] in typesetter.marks = ranges }
        show()
        save()
    }

    // Saving

    private func save() {
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { self?.write() }
        }
    }

    func write() {
        guard let page else { return }
        saving?.cancel()
        onSave(!moved ? marks.position?.progress ?? progress : progress)
        guard mayWrite else { return }
        if (moved || marks.position == nil), page.section == place.section,
           let anchor = page.chapter.anchor(place.offset..<place.offset) {
            marks.position = Position(anchor: anchor, progress: progress, updated: milliseconds(), device: "iPhone")
            moved = false
        }
        try? JSONEncoder().encode(marks).write(to: item.marks, options: .atomic)
    }
}
