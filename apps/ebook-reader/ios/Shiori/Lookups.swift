import Foundation

/// How a book was looked up and why that did or didn't find it.
/// It never holds a title, an author, an ISBN, a file's name or hash, or an address, so it can be sent to someone.
struct Lookup: Codable, Equatable {
    /// Names the book in a report. It is random and means nothing elsewhere.
    var code: String
    var at: Date
    var build: String
    var outcome = Outcome.nothing
    var question = Question()
    var steps: [Step] = []
    var cover: String?

    enum Outcome: String, Codable {
        case found
        /// The file names no author, or no title that could be asked about.
        case unnamed
        /// Open Library knows nothing like it.
        case nothing
        /// It has books like it, but none that is surely this one.
        case unsure
        /// It answered with an error, or with something that can't be read.
        case refused
        case unreachable

        /// Whether the book should be asked about again without being told to.
        var passing: Bool { self == .refused || self == .unreachable }
    }

    /// The shape of what the file says, without the words.
    struct Question: Codable, Equatable {
        var titleWords = 0
        var titleForms = 0
        var brackets = false
        var underscores = false
        var authorWords = 0
        var severalAuthors = false
        var isbn = false
        var language = ""
    }

    struct Step: Codable, Equatable {
        /// "isbn", or "title 1" for the likeliest form of the title.
        var by: String
        /// "answered", "http 500", "network -1009" or "unreadable".
        var result: String
        var milliseconds = 0
        var candidates: [Candidate] = []
    }

    struct Candidate: Codable, Equatable {
        /// The share of words in common with the nearest form of the title.
        var title: Double
        var sameTitle: Bool
        var author: Author
        var chosen = false
    }

    enum Author: String, Codable { case same, sameSurnameOnly, different, missing }

    static func newCode() -> String { String((0..<5).map { _ in "ABCDEFGHJKMNPQRSTUVWXYZ23456789".randomElement()! }) }

    static let build: String = {
        let info = Bundle.main.infoDictionary
        let commit = info?["ShioriCommit"] as? String ?? ""
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") \(commit.isEmpty ? "local" : commit)"
    }()
}

extension Lookup {
    /// For the reader, in a sentence or two.
    var explanation: String {
        switch outcome {
        case .found: "Open Library has this book."
        case .unnamed: question.authorWords == 0 ? "This file doesn’t name an author, so Shiori can’t be sure which book it is." : "This file has no title that Shiori can look up."
        case .nothing: "Open Library has no book under this title and author."
        case .unsure:
            if steps.flatMap(\.candidates).contains(where: { $0.sameTitle }) {
                "Open Library has a book with this title, but its author isn’t the same."
            } else if steps.flatMap(\.candidates).contains(where: { $0.author == .same }) {
                "Open Library has books by this author, but none with quite this title."
            } else {
                "Open Library has similar books, but none is surely this one."
            }
        case .refused: "Open Library had a problem answering. Shiori will ask again later."
        case .unreachable: "Shiori couldn’t reach Open Library. It will ask again when there’s a connection."
        }
    }
}

/// The latest lookups, in one small file that can be copied from the iPhone or shared.
enum LookupReport {
    static let file = URL.applicationSupportDirectory.appending(path: "Diagnostics/lookups.json")
    static let most = 60

    private struct Report: Codable { var version = 1; var lookups: [Lookup] }

    static func keep(_ lookup: Lookup, in file: URL = file) {
        var all = read(file).filter { $0.code != lookup.code }
        all.insert(lookup, at: 0)
        // Those that found their book make room first.
        while all.count > most { all.remove(at: all.lastIndex { $0.outcome == .found } ?? all.count - 1) }
        write(all, to: file)
    }

    static func forget(_ code: String, in file: URL = file) {
        let all = read(file)
        if all.contains(where: { $0.code == code }) { write(all.filter { $0.code != code }, to: file) }
    }

    static func read(_ file: URL = file) -> [Lookup] {
        (try? Data(contentsOf: file)).flatMap { try? decoder.decode(Report.self, from: $0) }?.lookups ?? []
    }

    private static func write(_ all: [Lookup], to file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(Report(lookups: all)).write(to: file, options: .atomic)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
