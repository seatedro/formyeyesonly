import Observation
import SwiftUI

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

/// The shelves, in the reader's order, in a file of their own. Records of books know nothing of them.
@MainActor @Observable
final class Bookshelves {
    private struct File: Codable { var version = 1; var shelves: [Bookshelf] = [] }

    private(set) var all: [Bookshelf] = []
    var shown: [Bookshelf] { all.filter { !$0.deleted } }

    @ObservationIgnored private let url: URL
    /// False if a newer version of the app wrote the file.
    @ObservationIgnored private(set) var mayWrite = true

    init(url: URL = .applicationSupportDirectory.appending(path: "shelves.json")) {
        self.url = url
        reload()
    }

    func reload() {
        guard let data = try? Data(contentsOf: url) else { return }
        let version = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] as? Int
        if let version, version > 1 {
            mayWrite = false
        } else if let file = try? JSONDecoder().decode(File.self, from: data) {
            all = file.shelves
        } else {
            // Set aside rather than written over.
            try? FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appending(path: "shelves-damaged-\(milliseconds()).json"))
        }
    }

    func add(_ name: String, books: [String] = []) -> String? {
        guard mayWrite, let name = Self.tidy(name) else { return nil }
        let now = milliseconds(), new = Bookshelf(id: UUID().uuidString, name: name, books: books, created: now, updated: now)
        all.insert(new, at: shown.count)
        save()
        return new.id
    }

    func rename(_ id: String, to name: String) {
        guard let name = Self.tidy(name) else { return }
        change(id) { $0.name = name }
    }

    func put(_ books: [String], on id: String, _ on: Bool) {
        change(id) { shelf in
            if on { shelf.books += books.filter { !shelf.books.contains($0) } } else { shelf.books.removeAll { books.contains($0) } }
        }
    }

    func delete(_ id: String) {
        change(id) { $0.deleted = true }
        all = shown + all.filter(\.deleted)
        save()
    }

    func move(from: IndexSet, to: Int) {
        guard mayWrite else { return }
        var order = shown
        order.move(fromOffsets: from, toOffset: to)
        all = order + all.filter(\.deleted)
        save()
    }

    /// Takes a book that left the library off every shelf.
    func forget(_ book: String) {
        for shelf in shown where shelf.books.contains(book) { put([book], on: shelf.id, false) }
    }

    private func change(_ id: String, _ body: (inout Bookshelf) -> Void) {
        guard mayWrite, let i = all.firstIndex(where: { $0.id == id }) else { return }
        var shelf = all[i]
        body(&shelf)
        guard shelf != all[i] else { return }
        shelf.updated = milliseconds()
        all[i] = shelf
        save()
    }

    private func save() { try? JSONEncoder().encode(File(shelves: all)).write(to: url, options: .atomic) }

    private static func tidy(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : String(name.prefix(80))
    }
}

/// The names of the shelves, above the books.
struct ShelfBar: View {
    @Binding var chosen: String
    var onNew: () -> Void
    @Environment(Bookshelves.self) private var shelves

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("All", id: "")
                    ForEach(shelves.shown) { chip($0.name, id: $0.id) }
                    Button(action: onNew) {
                        Label("New Shelf", systemImage: "plus").labelStyle(.titleAndIcon).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 14).frame(minHeight: 44).contentShape(.capsule)
                    }
                    .buttonStyle(Pressed())
                }
                .padding(.horizontal, 26)
            }
            .onChange(of: chosen) { withAnimation(.smooth) { scroll.scrollTo(chosen, anchor: .center) } }
        }
        .sensoryFeedback(.selection, trigger: chosen)
    }

    private func chip(_ name: String, id: String) -> some View {
        let on = chosen == id
        return Button { withAnimation(.smooth(duration: 0.3)) { chosen = id } } label: {
            Text(name).font(.subheadline.weight(.medium)).lineLimit(1).frame(maxWidth: 220).fixedSize().padding(.horizontal, 18).frame(minHeight: 44)
                .foregroundStyle(on ? Color("Shelf") : .primary)
                .background(.primary.opacity(on ? 0.9 : 0.07), in: .capsule)
        }
        .buttonStyle(Pressed()).id(id)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Every shelf, with a tick if the books are on it.
struct ShelfMenu: View {
    var books: [String]
    var onNew: (() -> Void)?
    @Environment(Bookshelves.self) private var shelves

    var body: some View {
        if onNew != nil || !shelves.shown.isEmpty {
            Menu("Shelves", systemImage: "books.vertical") {
                ForEach(shelves.shown) { shelf in
                    Toggle(shelf.name, isOn: Binding { Set(books).isSubset(of: shelf.books) } set: { on in withAnimation(.smooth) { shelves.put(books, on: shelf.id, on) } })
                }
                if let onNew { Button("New Shelf", systemImage: "plus", action: onNew) }
            }
        }
    }
}

/// Which books stand on a shelf.
struct ShelfPicker: View {
    let id: String
    @Environment(Library.self) private var library
    @Environment(Bookshelves.self) private var shelves
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    var body: some View {
        let shelf = shelves.shown.first { $0.id == id }, on = Set(shelf?.books ?? [])
        let books = library.items.sorted { $0.shortTitle.localizedStandardCompare($1.shortTitle) == .orderedAscending }
            .filter { filter.isEmpty || $0.shortTitle.localizedStandardContains(filter) || $0.byline.localizedStandardContains(filter) || $0.series?.localizedStandardContains(filter) == true }
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(shelf?.name ?? "").font(.system(.title2, design: .serif, weight: .medium)).lineLimit(2)
                Spacer(minLength: 16)
                Button("Done") { dismiss() }.font(.body.weight(.semibold)).frame(minHeight: 44).buttonStyle(Pressed())
            }
            .padding(.horizontal, 26).padding(.top, 28)
            if library.items.count > 12 {
                TextField("Find a book", text: $filter).autocorrectionDisabled().submitLabel(.done).padding(.horizontal, 16).frame(minHeight: 44)
                    .background(.primary.opacity(0.07), in: .capsule).padding(.horizontal, 26).padding(.top, 10)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(books) { book in
                        let chosen = on.contains(book.id)
                        Button { shelves.put([book.id], on: id, !chosen) } label: {
                            HStack(spacing: 16) {
                                Cover(item: book).frame(width: 44)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(book.shortTitle).font(.system(.body, design: .serif, weight: .medium)).lineLimit(2)
                                    Text(book.byline).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.system(size: 23, weight: .light)).opacity(chosen ? 1 : 0.3).contentTransition(.symbolEffect(.replace))
                            }
                            .padding(.horizontal, 26).padding(.vertical, 9).contentShape(.rect)
                        }
                        .buttonStyle(Pressed())
                        .accessibilityElement(children: .combine).accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
                .padding(.top, 14).padding(.bottom, 40)
            }
        }
        .sensoryFeedback(.selection, trigger: on)
        .presentationBackground(Color("Shelf"))
        .presentationDragIndicator(.visible)
    }
}

/// Reorders, renames and deletes shelves.
struct ShelvesEditor: View {
    @Environment(Bookshelves.self) private var shelves
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Shelves").font(.system(.title2, design: .serif, weight: .medium))
                Spacer()
                Button("Done") { dismiss() }.font(.body.weight(.semibold)).frame(minHeight: 44).buttonStyle(Pressed())
            }
            .padding(.horizontal, 26).padding(.top, 28)
            List {
                ForEach(shelves.shown) { shelf in
                    ShelfName(shelf: shelf).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 6, leading: 26, bottom: 6, trailing: 20))
                }
                .onMove { shelves.move(from: $0, to: $1) }
                .onDelete { gone in
                    let ids = gone.map { shelves.shown[$0].id }
                    ids.forEach(shelves.delete)
                }
                Text("Deleting a shelf leaves its books in your library.").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 12, leading: 26, bottom: 12, trailing: 20))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
        }
        .presentationBackground(Color("Shelf"))
        .presentationDragIndicator(.visible)
    }
}

private struct ShelfName: View {
    let shelf: Bookshelf
    @Environment(Bookshelves.self) private var shelves
    @State private var name = ""
    @FocusState private var writing: Bool

    var body: some View {
        TextField("Name", text: $name).font(.system(.body, design: .serif, weight: .medium)).submitLabel(.done).focused($writing).frame(minHeight: 44)
            .onAppear { name = shelf.name }
            .onChange(of: writing) { if !writing { keep() } }
            .onDisappear(perform: keep)
    }

    private func keep() {
        shelves.rename(shelf.id, to: name)
        name = shelves.shown.first { $0.id == shelf.id }?.name ?? name
    }
}
