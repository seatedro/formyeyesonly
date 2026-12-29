import Foundation

/// What Open Library knows about a book. It is kept beside the book's own details and never replaces them.
struct FoundDetails: Codable, Hashable {
    var title: String
    var author: String
    var series: String?
    var number: Double?
    var about: String?
    /// Whether it brought a better cover, in `cover-found.jpg`.
    var cover = false
    /// Its page on openlibrary.org, such as "/works/OL27513W".
    var source: String
}

/// Asks Open Library, which needs no account. Only the ISBN, or the title and author, are sent.
enum OpenLibrary {
    /// `cover` is a picture's number there.
    struct Match { var details: FoundDetails; var cover: Int? }

    private struct Answer: Decodable { var docs: [Doc] }
    private struct Doc: Decodable {
        var key: String
        var title: String
        var author_name: [String]?
        var series_name: [String]?
        var series_position: [String]?
        var cover_i: Int?
        var edition_count: Int?
        /// The edition nearest to the language asked for.
        var editions: Editions?

        struct Editions: Decodable { var docs: [Edition] }
        struct Edition: Decodable { var cover_i: Int? }
    }

    /// The match if there is a sure one. Throws only if the question couldn't be asked, so that it can be asked again.
    static func look(title: String, author: String, isbn: String?, language: String) async throws -> Match? {
        var found: Doc?
        if let isbn { found = best(try await search(["isbn": isbn, "lang": language]), title: title, author: author) }
        let names = titles(in: title)
        if found == nil, !author.isEmpty {
            for name in names.prefix(3) where found == nil {
                found = best(try await search(["title": name, "author": plainAuthor(author), "lang": language]), title: title, author: author)
            }
        }
        guard let doc = found else { return nil }
        // The book's own spelling, if it was only buried among other things.
        let spelled = names.first { key($0) == key(clean(doc.title)) && $0 != $0.uppercased() && $0 != $0.lowercased() } ?? clean(doc.title)
        var details = FoundDetails(title: spelled, author: doc.author_name?.first ?? author, source: doc.key)
        if let series = doc.series_name?.first, !series.isEmpty {
            details.series = series
            details.number = doc.series_position?.first.flatMap { Double($0) }
        }
        details.about = try? await about(doc.key)
        return Match(details: details, cover: doc.editions?.docs.first?.cover_i ?? doc.cover_i)
    }

    static func cover(_ number: Int) async throws -> Data {
        try await get(URL(string: "https://covers.openlibrary.org/b/id/\(number)-L.jpg?default=false")!)
    }

    // Matching

    /// Sure means the same author and the same title, give or take a subtitle.
    private static func best(_ docs: [Doc], title: String, author: String) -> Doc? {
        let own = titles(in: title).map(key)
        func rank(_ d: Doc) -> Int? {
            guard sameAuthor(author, d.author_name ?? []), let i = own.firstIndex(of: key(clean(d.title))), !own[i].isEmpty else { return nil }
            return i
        }
        return docs.compactMap { d in rank(d).map { (d, $0) } }.min { ($0.1, -($0.0.edition_count ?? 0)) < ($1.1, -($1.0.edition_count ?? 0)) }?.0
    }

    /// A title and its parts, as files often put the author, series or year into it. The likeliest is first.
    static func titles(in title: String) -> [String] {
        let bare = clean(title.replacingOccurrences(of: "_", with: " "))
        var all = [bare]
        // A set of several books is not its first one.
        if bare.range(of: "\\b(box(ed)? set|omnibus|collection|complete|trilogy|books \\d)", options: [.regularExpression, .caseInsensitive]) != nil { return all }
        for mark in [" - ", " – ", " — ", ": ", "; ", " / ", " by "] {
            for part in all where part.contains(mark) { all += part.components(separatedBy: mark) }
        }
        var seen = Set<String>()
        return all.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { key($0).count > 1 && seen.insert(key($0)).inserted }
    }

    /// Without anything in brackets.
    private static func clean(_ s: String) -> String {
        let bare = s.replacingOccurrences(of: "\\s*[\\(\\[\\{][^\\)\\]\\}]*[\\)\\]\\}]", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return bare.isEmpty ? s : bare
    }

    private static func words(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en"))
            .replacingOccurrences(of: "[’'`]", with: "", options: .regularExpression)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// The same for titles that differ only in case, accents, punctuation or a leading article.
    private static func key(_ s: String) -> String {
        var w = words(s)
        if w.count > 1, ["the", "a", "an"].contains(w[0]) { w.removeFirst() }
        return w.joined(separator: " ")
    }

    private static func sameAuthor(_ own: String, _ found: [String]) -> Bool {
        let mine = Set(words(own))
        return found.contains { name in
            let theirs = words(name)
            // The surname, and the initial of another name if both have one.
            guard let last = theirs.last(where: { !["jr", "sr", "ii", "iii"].contains($0) }), last.count > 1, mine.contains(last) else { return false }
            let others = mine.subtracting([last]).compactMap(\.first), given = theirs.filter { $0 != last }.compactMap(\.first)
            return others.isEmpty || given.isEmpty || !Set(others).isDisjoint(with: given)
        }
    }

    /// "Corey, James S. A." the other way round, and only the first of several people.
    private static func plainAuthor(_ s: String) -> String {
        let parts = s.components(separatedBy: ", ")
        if parts.count == 2, !parts[0].contains(" ") { return parts[1] + " " + parts[0] }
        return parts[0]
    }

    // Asking

    private static func search(_ query: [String: String]) async throws -> [Doc] {
        var url = URLComponents(string: "https://openlibrary.org/search.json")!
        url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "fields", value: "key,title,author_name,series_name,series_position,cover_i,edition_count,editions,editions.cover_i"), URLQueryItem(name: "limit", value: "5")]
        return try JSONDecoder().decode(Answer.self, from: try await get(url.url!)).docs
    }

    private static func about(_ key: String) async throws -> String? {
        guard key.hasPrefix("/works/"), let url = URL(string: "https://openlibrary.org\(key).json"),
              let work = try JSONSerialization.jsonObject(with: try await get(url)) as? [String: Any] else { return nil }
        let text = work["description"] as? String ?? (work["description"] as? [String: Any])?["value"] as? String
        // What follows a line or "([source]" is notes for librarians.
        let kept = text?.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n---").first?.components(separatedBy: "([").first?.trimmingCharacters(in: .whitespacesAndNewlines)
        return kept?.isEmpty == false ? kept : nil
    }

    private static func get(_ url: URL) async throws -> Data {
        // They ask for a name and allow three questions a second.
        try await Task.sleep(for: .milliseconds(400))
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Shiori/0.1 (https://github.com/seatedro/formyeyesonly)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
