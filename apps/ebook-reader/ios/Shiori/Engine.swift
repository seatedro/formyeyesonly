import BookApple
import CoreGraphics
import Foundation

/// The only file that talks to the reading engine. Everything above it sees `Book` and `Chapter`.

enum EngineError: Error {
    case notAnEpub, damaged, protected, tooLarge, newer, failed(Int32)

    init(_ code: Int32) {
        switch code {
        case -3: self = .notAnEpub
        case -4: self = .damaged
        case -5: self = .protected
        case -6: self = .tooLarge
        case -9: self = .newer
        default: self = .failed(code)
        }
    }
}

extension EngineError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .notAnEpub: "This file isn’t an EPUB book."
        case .damaged: "The file is damaged and can’t be read."
        case .protected: "This book has copy protection, so only the shop’s own app can open it."
        case .tooLarge: "This book is too large to open."
        case .newer: "This was saved by a newer version of the app."
        case .failed: "The book couldn’t be opened."
        }
    }
}

private let ok: Int32 = 1
private let busy: Int32 = -2

/// Calls a function of the engine that fills a buffer: once for the size and once for the content.
private func fetch<T>(_ blank: T, _ call: (UnsafeMutablePointer<T>?, Int, UnsafeMutablePointer<UInt64>) -> Int32) throws -> [T] {
    for _ in 0..<500 {
        var needed: UInt64 = 0
        var code = call(nil, 0, &needed)
        if code == ok {
            if needed == 0 { return [] }
            var out = [T](repeating: blank, count: Int(needed))
            code = out.withUnsafeMutableBufferPointer { call($0.baseAddress, $0.count, &needed) }
            if code == ok { return out }
        }
        if code != busy { throw EngineError(code) }
        usleep(1000)
    }
    throw EngineError(busy)
}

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

private let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return d
}()

/// An open book. It may be used from any thread.
final class Book: @unchecked Sendable {
    /// Shaped words are shared by every chapter of every book.
    private static let fonts = book_fonts_create()

    let info: BookInfo
    private let file: OpaquePointer
    /// Bytes of the sections before each one, and then of all of them.
    private let bytesBefore: [Int]

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var opened: OpaquePointer?
        let code = data.withUnsafeBytes { book_file_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &opened) }
        guard code == ok, let opened else { throw EngineError(code) }
        do {
            let handle = book_file_handle(opened)
            info = try decoder.decode(BookInfo.self, from: Data(try fetch(UInt8(0)) { book_info(handle, $0, $1, $2) }))
        } catch {
            book_file_close(opened)
            throw error
        }
        file = opened
        var sum = [0]
        for s in info.sections { sum.append(sum.last! + s.bytes) }
        bytesBefore = sum
    }

    deinit { book_file_close(file) }

    func resource(_ path: String) -> Data? {
        let name = Array(path.utf8), handle = book_file_handle(file)
        return (try? fetch(UInt8(0)) { book_resource(handle, name, name.count, $0, $1, $2) }).map { Data($0) }
    }

    func chapter(_ section: Int) throws -> Chapter {
        for _ in 0..<500 {
            var text: OpaquePointer?
            let code = book_text_open(file, Book.fonts, UInt64(section), &text)
            if code == ok, let text { return try Chapter(text, section: section) }
            if code != busy { throw EngineError(code) }
            usleep(1000)
        }
        throw EngineError(busy)
    }

    /// From 0 to 1 through the whole book.
    func progress(section: Int, part: Double) -> Double {
        let all = Double(bytesBefore.last!)
        guard all > 0, section < info.sections.count else { return 0 }
        return min((Double(bytesBefore[section]) + Double(info.sections[section].bytes) * min(max(part, 0), 1)) / all, 1)
    }

    /// The section and the part of it at a place from 0 to 1.
    func place(at progress: Double) -> (section: Int, part: Double) {
        let wanted = progress * Double(bytesBefore.last!)
        for (i, s) in info.sections.enumerated() where Double(bytesBefore[i + 1]) > wanted && s.bytes > 0 {
            return (i, (wanted - Double(bytesBefore[i])) / Double(s.bytes))
        }
        return (max(info.sections.count - 1, 0), 1)
    }

    func section(path: String) -> Int? { info.sections.firstIndex { $0.path == path } }

    func align(_ heard: Heard) throws -> ReadingTimes {
        let data = try JSONEncoder().encode(heard)
        var handle: UInt64 = 0
        let code = data.withUnsafeBytes {
            book_sync_align(book_file_handle(file), $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &handle)
        }
        guard code == ok else { throw EngineError(code) }
        return try ReadingTimes(handle)
    }
}

final class ReadingTimes: Sendable {
    struct Passage: Equatable {
        let section: Int
        let word: Range<Int>
        let sentence: Range<Int>
        let confident: Bool
    }

    private struct Summary: Decodable { let verdict: String }
    private let handle: UInt64
    let matches: Bool

    fileprivate init(_ handle: UInt64) throws {
        do {
            let data = try fetch(UInt8(0)) { book_sync_summary(handle, $0, $1, $2) }
            matches = try JSONDecoder().decode(Summary.self, from: Data(data)).verdict == "good"
            self.handle = handle
        } catch {
            _ = book_sync_close(handle)
            throw error
        }
    }

    deinit { _ = book_sync_close(handle) }

    func spoken(track: Int, at milliseconds: Int) -> (passage: Passage?, until: Int) {
        var s = book_cabi_Spoken()
        guard matches, book_sync_spoken(handle, UInt32(track), UInt32(clamping: milliseconds), &s) == ok else { return (nil, .max) }
        guard s.known != 0 else { return (nil, Int(s.until)) }
        let word = Int(s.start)..<Int(s.end)
        let sentence = s.sentence_end > s.sentence_start ? Int(s.sentence_start)..<Int(s.sentence_end) : word
        return (Passage(section: Int(s.section), word: word, sentence: sentence, confident: s.confidence >= 50), Int(s.until))
    }

    func moment(section: Int, offset: Int, onPage range: Range<Int>) -> (track: Int, seconds: Double)? {
        var m = book_cabi_Moment()
        guard matches, book_sync_moment(handle, UInt32(section), UInt32(clamping: offset), &m) == ok,
              Int(m.section) == section, Int(m.end) > offset, range.contains(Int(m.start)) else { return nil }
        return (Int(m.track), Double(m.at) / 1000)
    }
}

struct Mark: Equatable {
    var range: Range<Int>
    /// An index into the theme's highlight colours, or -1 for the selection.
    var color: Int
}

/// One section of a book. Offsets count bytes of its UTF-8 text. Calls from several threads wait for each other.
final class Chapter: @unchecked Sendable {
    struct Block: Decodable { var kind: String; var level: Int; var start: Int; var end: Int }
    struct Link: Decodable { var start: Int; var end: Int; var path: String; var fragment: String; var url: String; var note: Bool }
    struct Picture: Decodable { var at: Int; var path: String; var alt: String }
    struct Model: Decodable { var title: String; var language: String; var blocks: [Block]; var links: [Link]; var pictures: [Picture] }

    let section: Int
    let text: String
    let model: Model
    private(set) var pages = 0
    /// The height of a page: in scroll mode, of the whole chapter.
    private(set) var height: CGFloat = 0
    private let pointer: OpaquePointer
    private let handle: UInt64
    private let lock = NSRecursiveLock()

    fileprivate init(_ pointer: OpaquePointer, section: Int) throws {
        self.pointer = pointer
        self.section = section
        let handle = book_text_handle(pointer)
        self.handle = handle
        do {
            text = String(decoding: try fetch(UInt8(0)) { book_chapter_text(handle, $0, $1, $2) }, as: UTF8.self)
            model = try decoder.decode(Model.self, from: Data(try fetch(UInt8(0)) { book_chapter_model(handle, $0, $1, $2) }))
        } catch {
            book_text_close(pointer)
            throw error
        }
    }

    deinit { book_text_close(pointer) }

    var length: Int { text.utf8.count }

    /// Runs several calls with no layout by another thread between them.
    func together<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    func layOut(_ settings: Data, size: CGSize) throws {
        try together {
            var info = book_cabi_LayoutInfo()
            let code = settings.withUnsafeBytes {
                book_text_layout(pointer, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, Float(size.width), Float(size.height), &info)
            }
            guard code == ok else { throw EngineError(code) }
            pages = Int(info.pages)
            height = CGFloat(info.height)
        }
    }

    func page(of offset: Int) -> Int {
        together {
            var page: UInt64 = 0
            _ = book_page_of(handle, UInt32(clamping: offset), &page)
            return min(Int(page), max(pages - 1, 0))
        }
    }

    func start(ofPage page: Int) -> Int {
        together {
            var offset: UInt32 = 0
            return book_page_start(handle, UInt64(max(page, 0)), &offset) == ok ? Int(offset) : length
        }
    }

    func range(ofPage page: Int) -> Range<Int> {
        together {
            let from = start(ofPage: page), to = page + 1 < pages ? start(ofPage: page + 1) : length
            return from..<max(from, to)
        }
    }

    /// The offset nearest to a point on a page.
    func offset(at point: CGPoint, page: Int) -> Int {
        together {
            var offset: UInt32 = 0
            _ = book_offset_at(handle, UInt64(page), Float(point.x), Float(point.y), &offset)
            return Int(offset)
        }
    }

    /// One box for each line of a page that shows part of a range.
    func boxes(_ range: Range<Int>, page: Int) -> [CGRect] {
        together {
            let boxes = try? fetch(book_Box()) { book_range_boxes(handle, UInt64(page), UInt32(clamping: range.lowerBound), UInt32(clamping: range.upperBound), $0, $1, $2) }
            return (boxes ?? []).map { CGRect(x: CGFloat($0.x), y: CGFloat($0.y), width: CGFloat($0.width), height: CGFloat($0.height)) }
        }
    }

    /// The place of an element that a link names.
    func offset(ofID id: String) -> Int? {
        together {
            var offset: UInt32 = 0
            let name = Array(id.utf8)
            return book_chapter_anchor(handle, name, name.count, &offset) == ok ? Int(offset) : nil
        }
    }

    func note(_ id: String) -> Range<Int>? {
        together {
            var start: UInt32 = 0, end: UInt32 = 0
            let name = Array(id.utf8)
            return book_chapter_note(handle, name, name.count, &start, &end) == ok && end > start ? Int(start)..<Int(end) : nil
        }
    }

    func anchor(_ range: Range<Int>) -> Anchor? {
        together {
            let json = try? fetch(UInt8(0)) { book_anchor_make(handle, UInt32(clamping: range.lowerBound), UInt32(clamping: range.upperBound), $0, $1, $2) }
            return json.flatMap { try? JSONDecoder().decode(Anchor.self, from: Data($0)) }
        }
    }

    func find(_ anchor: Anchor) -> Range<Int>? {
        guard let json = try? JSONEncoder().encode(anchor) else { return nil }
        return together {
            var place = book_cabi_FoundPlace()
            let code = json.withUnsafeBytes { book_anchor_find(handle, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &place) }
            return code == ok ? Int(place.start)..<Int(max(place.start, place.end)) : nil
        }
    }

    /// The text of a range, which is moved to whole characters.
    func string(_ range: Range<Int>) -> String {
        let utf8 = text.utf8
        let from = utf8.index(utf8.startIndex, offsetBy: min(max(range.lowerBound, 0), utf8.count))
        let to = utf8.index(utf8.startIndex, offsetBy: min(max(range.upperBound, range.lowerBound), utf8.count))
        return String(decoding: utf8[from..<to], as: UTF8.self)
    }

    /// Draws a page, or the part of it from `top` down that a picture of `size` shows.
    func image(page: Int, marks: [Mark], size: CGSize, top: CGFloat = 0, scale: CGFloat) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.translateBy(x: 0, y: (size.height * scale).rounded())
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: 0, y: -top)
        let raw = marks.map { BookMark(start: UInt32(clamping: $0.range.lowerBound), end: UInt32(clamping: $0.range.upperBound), color: Int32($0.color)) }
        let code = together { book_text_draw(pointer, UInt64(page), raw, raw.count, context) }
        return code == ok ? context.makeImage() : nil
    }
}

struct Palette: Equatable {
    var dark = false
    var background: UInt32 = 0xffff_ffff, text: UInt32 = 0xff1a_1a1a, secondary: UInt32 = 0xff6b_6b6b
    var highlights: [UInt32] = []

    init(_ settings: Data) {
        var p = book_cabi_Palette()
        let code = settings.withUnsafeBytes { book_settings_palette($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &p) }
        guard code == ok else { return }
        dark = p.dark != 0
        background = p.background
        text = p.text
        secondary = p.secondary
        let h = p.highlights
        highlights = Array([h.0, h.1, h.2, h.3, h.4, h.5, h.6, h.7].prefix(Int(p.highlight_count)))
    }
}
