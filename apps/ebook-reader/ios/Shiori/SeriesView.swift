import SwiftUI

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

/// The current book of a series, with the ones after it behind.
struct SeriesStack: View {
    var series: Series

    var body: some View {
        let books = behind
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(2 / 3, contentMode: .fit).overlay {
                GeometryReader { g in
                    ForEach(Array(books.enumerated().reversed()), id: \.element.id) { i, item in
                        // The front one stands at the bottom left, and the others show behind it up to the top right.
                        let step = 0.06, scale = 1 - step * Double(books.count - 1)
                        Cover(item: item)
                            .frame(width: g.size.width * scale)
                            .brightness(-0.06 * Double(i))
                            .position(x: g.size.width * (scale / 2 + step * Double(i)), y: g.size.height * (1 - scale / 2 - step * Double(i)))
                    }
                }
            }
            Text(series.name).font(.system(.callout, design: .serif, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading).padding(.top, 14)
            Text(series.status).lineLimit(1).font(.footnote).foregroundStyle(.secondary).padding(.top, 3)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(series.name), series, \(series.status)")
    }

    private var behind: [LibraryItem] {
        let i = series.books.firstIndex { $0.id == series.current.id } ?? 0
        return Array((series.books[i...] + series.books[..<i]).prefix(3))
    }
}

struct SeriesView: View {
    let name: String
    var onRead: (LibraryItem) -> Void
    @Environment(Library.self) private var library
    @Environment(Bookshelves.self) private var shelves
    @State private var detailing: LibraryItem?
    @State private var removing: LibraryItem?

    var body: some View {
        let books = library.items.filter { $0.series.map(Series.key) == Series.key(name) }
        ScrollView {
            if !books.isEmpty {
                let series = Series(name: name, books: books), current = series.current, next = series.next
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(.system(.title, design: .serif, weight: .medium))
                    Text(current.byline).font(.subheadline).foregroundStyle(.secondary).padding(.top, 4)
                    VStack(alignment: .leading, spacing: 26) {
                        ForEach(series.books) { item in
                            HStack(spacing: 0) {
                                Button { onRead(item) } label: { row(item, note: item.finished ? "Finished" : item.id == current.id ? (item.opened == nil ? "Start here" : "\(Int((item.progress * 100).rounded()))% read") : item.id == next?.id ? "Next" : item.progress > 0.005 ? "\(Int((item.progress * 100).rounded()))% read" : nil, strong: item.id == current.id) }
                                    .buttonStyle(Pressed())
                                Button { detailing = item } label: { Image(systemName: "info.circle").font(.system(size: 20)).frame(width: 44, height: 44).contentShape(.rect) }
                                    .buttonStyle(Pressed())
                                    .accessibilityLabel("Details of \(item.shortTitle)")
                            }
                            .contentShape(.rect)
                            .contextMenu { menu(item) }
                        }
                    }
                    .padding(.top, 32)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 26).padding(.top, 40).padding(.bottom, 48)
            }
        }
        .presentationBackground(Color("Shelf"))
        .presentationDragIndicator(.visible)
        .sheet(item: $detailing) { DetailsView(id: $0.id) }
        .confirmationDialog("Remove this book?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { item in
            Button("Remove Book", role: .destructive) {
                library.remove(item)
                shelves.forget(item.id)
            }
        } message: { Text("“\($0.title)”, your place and your highlights will be deleted from this iPhone.") }
    }

    @ViewBuilder private func menu(_ item: LibraryItem) -> some View {
        Button("Details", systemImage: "info.circle") { detailing = item }
        ShelfMenu(books: [item.id])
        Button("Remove", systemImage: "trash", role: .destructive) { removing = item }
    }

    private func row(_ item: LibraryItem, note: String?, strong: Bool) -> some View {
        HStack(alignment: .center, spacing: 20) {
            Cover(item: item).frame(width: 84)
            VStack(alignment: .leading, spacing: 4) {
                if let n = item.number { Text("Book \(numeral(n))").font(.footnote).foregroundStyle(.secondary) }
                Text(item.shortTitle).font(.system(.title3, design: .serif, weight: .medium)).lineLimit(3).multilineTextAlignment(.leading)
                if let note { Text(note).font(.footnote.weight(strong ? .semibold : .regular)).foregroundStyle(strong ? .primary : .secondary).padding(.top, 2) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct DetailsView: View {
    let id: String
    @Environment(Library.self) private var library
    @State private var explaining = false

    var body: some View {
        ScrollView {
            if let item = library.items.first(where: { $0.id == id }) {
                let lookup = library.lookup(of: item)
                VStack(spacing: 0) {
                    Cover(item: item).frame(width: 150)
                    Text(item.shortTitle).font(.system(.title2, design: .serif, weight: .medium)).padding(.top, 26)
                    Text(item.byline).font(.subheadline).foregroundStyle(.secondary).padding(.top, 5)
                    if let series = item.series { Text(item.number.map { "\(series), book \(numeral($0))" } ?? series).font(.subheadline).foregroundStyle(.secondary).padding(.top, 3) }
                    if let about = item.shown?.about {
                        Text(about).font(.system(.body, design: .serif)).lineSpacing(5).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 28)
                    }
                    if item.found != nil {
                        Text(item.shown == nil ? "Showing the details in the book’s own file." : "Details from Open Library. The book’s file is unchanged.").font(.footnote).foregroundStyle(.secondary).padding(.top, 32)
                        Button(item.shown == nil ? "Use Open Library’s Details" : "Go Back to the Original Details") {
                            withAnimation(.smooth) { library.update(id) { $0.prefersOwn = $0.prefersOwn != true } }
                        }
                        .font(.subheadline.weight(.semibold)).padding(.horizontal, 22).frame(height: 44).background(.primary.opacity(0.08), in: .capsule).buttonStyle(Pressed()).padding(.top, 14)
                    } else {
                        Text(lookup?.explanation ?? (item.checked == nil ? "Shiori will look for more details when there’s a connection." : "No sure match was found.")).font(.footnote).foregroundStyle(.secondary).padding(.top, 32)
                        let looking = library.wanted.contains(id)
                        Button { library.lookAgain(item) } label: {
                            Text(looking ? "Looking…" : "Look Again").contentTransition(.opacity).font(.subheadline.weight(.semibold)).padding(.horizontal, 22).frame(height: 44).background(.primary.opacity(0.08), in: .capsule)
                        }
                        .buttonStyle(Pressed()).disabled(looking).padding(.top, 14)
                    }
                    if lookup != nil {
                        Button { explaining = true } label: { Text("How It Was Looked Up").font(.footnote.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 16).frame(minHeight: 44).contentShape(.rect) }
                            .buttonStyle(Pressed()).padding(.top, 6)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28).padding(.top, 44).padding(.bottom, 48)
            }
        }
        .sheet(isPresented: $explaining) { if let item = library.items.first(where: { $0.id == id }), let lookup = library.lookup(of: item) { LookupView(lookup: lookup) } }
        .presentationBackground(Color("Shelf"))
        .presentationDragIndicator(.visible)
    }
}

/// What was asked, what came back and why it was or wasn't this book.
private struct LookupView: View {
    let lookup: Lookup

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("How It Was Looked Up").font(.system(.title2, design: .serif, weight: .medium))
                Text(lookup.explanation).foregroundStyle(.secondary).padding(.top, 8)
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(Array(lookup.steps.enumerated()), id: \.offset) { _, step in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(asked(step)).font(.system(.body, design: .serif, weight: .medium))
                            Text(answer(step)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 30)
                HStack {
                    Text("Code \(lookup.code)").monospaced()
                    Spacer()
                    Text(lookup.at, format: .dateTime.day().month().hour().minute())
                }
                .font(.footnote).foregroundStyle(.secondary).padding(.top, 34)
                ShareLink(item: LookupReport.file) { Text("Share Lookup Report").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 48).background(.primary.opacity(0.08), in: .capsule) }
                    .buttonStyle(Pressed()).padding(.top, 18)
                Text("The report covers recent lookups. It holds codes and reasons, and no titles, authors or text from your books. Nothing is sent unless you share it.").font(.footnote).foregroundStyle(.secondary).padding(.top, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28).padding(.top, 44).padding(.bottom, 48)
        }
        .presentationBackground(Color("Shelf"))
        .presentationDragIndicator(.visible)
    }

    private func asked(_ step: Lookup.Step) -> String {
        step.by == "isbn" ? "By its ISBN" : step.by == "title 1" ? "By title and author" : "By part of its title, and author"
    }

    private func answer(_ step: Lookup.Step) -> String {
        if step.result.hasPrefix("network") { return "No answer came (\(step.result.dropFirst(8)))." }
        if step.result.hasPrefix("http") { return "Open Library answered with error \(step.result.dropFirst(5))." }
        if step.result != "answered" { return "The answer couldn’t be read." }
        if step.candidates.contains(where: \.chosen) { return "Found the same title and author." }
        guard let nearest = step.candidates.max(by: { ($0.sameTitle ? 1 : 0, $0.title) < ($1.sameTitle ? 1 : 0, $1.title) }) else { return "Nothing came back." }
        let title = nearest.sameTitle ? "the same title" : "\(Int((nearest.title * 100).rounded()))% of the title’s words"
        let author = switch nearest.author {
        case .same: "the same author"
        case .sameSurnameOnly: "an author with only the same surname"
        case .different: "a different author"
        case .missing: "no author to compare"
        }
        return "\(step.candidates.count == 1 ? "One book" : "\(step.candidates.count) books") came back. The nearest has \(title) and \(author)."
    }
}
