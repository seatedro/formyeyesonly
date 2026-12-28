import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(Library.self) private var library
    @State private var choosing = false
    @State private var reading: LibraryItem?
    @State private var removing: LibraryItem?

    var body: some View {
        @Bindable var library = library
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if let current = library.items.first, current.opened != nil {
                    Button { reading = current } label: { CurrentBook(item: current) }
                        .buttonStyle(Pressed())
                        .contextMenu { removeButton(current) }
                        .padding(.top, 20)
                        .padding(.bottom, 44)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 24, alignment: .bottom)], alignment: .leading, spacing: 32) {
                    ForEach(shelf) { item in
                        Button { reading = item } label: { ShelfBook(item: item) }
                            .buttonStyle(Pressed())
                            .contextMenu { removeButton(item) }
                    }
                }
                .padding(.top, library.items.first?.opened == nil ? 20 : 0)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 48)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color("Shelf"))
        .overlay { if library.items.isEmpty && !library.importing { empty } }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.epub], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await library.add(urls) } }
        }
        .fullScreenCover(item: $reading) { ReaderView(item: $0) }
        .confirmationDialog("Remove this book?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { item in
            Button("Remove Book", role: .destructive) { library.remove(item) }
        } message: { Text("“\($0.title)”, your place and your highlights will be deleted from this iPhone.") }
        .alert("Couldn’t Add Book", isPresented: Binding { library.problem != nil } set: { if !$0 { library.problem = nil } }) {} message: { Text(library.problem ?? "") }
    }

    private var shelf: [LibraryItem] { library.items.first?.opened == nil ? library.items : Array(library.items.dropFirst()) }

    private var header: some View {
        HStack(alignment: .center) {
            Text("Shiori").font(.system(.largeTitle, design: .serif, weight: .medium)).accessibilityAddTraits(.isHeader)
            Spacer()
            if library.importing { ProgressView().padding(.trailing, 8) }
            Button { choosing = true } label: {
                Image(systemName: "plus").font(.system(size: 19, weight: .medium)).frame(width: 44, height: 44).background(.primary.opacity(0.06), in: .circle)
            }
            .buttonStyle(Pressed())
            .accessibilityLabel("Add books")
        }
        .padding(.top, 12)
    }

    private var empty: some View {
        VStack(spacing: 0) {
            Ribbon().fill(Color.primary.opacity(0.85)).frame(width: 26, height: 64).accessibilityHidden(true)
            Text("Your shelf is empty").font(.system(.title2, design: .serif, weight: .medium)).padding(.top, 28)
            Text("Add EPUB books from Files, or share one to Shiori from another app.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 8)
            Button("Add Books") { choosing = true }
                .font(.body.weight(.semibold)).foregroundStyle(Color("Shelf")).padding(.horizontal, 28).frame(height: 50).background(Color.primary, in: .capsule)
                .buttonStyle(Pressed()).padding(.top, 28)
        }
        .padding(40)
    }

    private func removeButton(_ item: LibraryItem) -> some View {
        Button("Remove", systemImage: "trash", role: .destructive) { removing = item }
    }
}

/// The book being read, at the top of the shelf.
private struct CurrentBook: View {
    var item: LibraryItem

    var body: some View {
        HStack(alignment: .bottom, spacing: 22) {
            Cover(item: item).frame(maxWidth: 150, maxHeight: 230, alignment: .bottomLeading).layoutPriority(1)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.system(.title2, design: .serif, weight: .medium)).lineLimit(4).minimumScaleFactor(0.8)
                Text(item.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                ProgressLine(value: item.progress).padding(.top, 12)
                Text(readingLabel(item.progress)).font(.footnote).monospacedDigit().foregroundStyle(.secondary).padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Continue reading")
    }
}

private struct ShelfBook: View {
    var item: LibraryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Cover(item: item).frame(maxWidth: .infinity, alignment: .bottomLeading)
            // Always as tall as two lines, so that covers in a row stand on the same shelf.
            ZStack(alignment: .topLeading) {
                VStack(spacing: 3) {
                    Text("\n").font(.system(.subheadline, design: .serif, weight: .medium)).lineLimit(2, reservesSpace: true)
                    Text(" ").font(.caption)
                }
                .hidden()
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.system(.subheadline, design: .serif, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        Text(item.author.isEmpty ? "Unknown author" : item.author).lineLimit(1)
                        Spacer(minLength: 0)
                        if item.progress > 0 { Text(item.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 12)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private func readingLabel(_ progress: Double) -> String {
    progress >= 0.995 ? "Finished" : progress < 0.005 ? "Just started" : "\(Int((progress * 100).rounded()))% read"
}

struct ProgressLine: View {
    var value: Double

    var body: some View {
        Capsule().fill(.primary.opacity(0.12)).frame(height: 3).overlay(alignment: .leading) {
            GeometryReader { g in Capsule().fill(.primary).frame(width: max(3, g.size.width * value)) }
        }
        .accessibilityHidden(true)
    }
}

struct Cover: View {
    var item: LibraryItem
    @State private var image: UIImage?

    var body: some View {
        Group {
            if item.hasCover {
                if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit) } else { Color.primary.opacity(0.06).aspectRatio(2 / 3, contentMode: .fit) }
            } else {
                ClothCover(title: item.title, author: item.author)
            }
        }
        .overlay { LinearGradient(stops: [.init(color: .white.opacity(0.18), location: 0), .init(color: .black.opacity(0.14), location: 0.025), .init(color: .clear, location: 0.06)], startPoint: .leading, endPoint: .trailing) }
        .clipShape(.rect(cornerRadius: 3))
        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
        .task(id: item.id) {
            guard item.hasCover, image == nil else { return }
            image = await UIImage(contentsOfFile: item.cover.path)?.byPreparingForDisplay()
        }
        .accessibilityHidden(true)
    }
}

/// For a book without a cover: plain cloth with its title set on it. The same title always gets the same cloth.
private struct ClothCover: View {
    var title: String
    var author: String

    private static let cloths: [UInt32] = [0xff3b4a54, 0xff5b3a37, 0xff3f4f41, 0xff6a5a3e, 0xff46405a, 0xff2f3336]

    var body: some View {
        let cloth = Self.cloths[title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % Self.cloths.count]
        GeometryReader { g in
            let unit = g.size.width / 100
            VStack(alignment: .leading, spacing: 4 * unit) {
                Text(title).font(.system(size: (title.count > 40 ? 9.5 : 13) * unit, weight: .medium, design: .serif)).lineSpacing(0.5 * unit).lineLimit(7).minimumScaleFactor(0.6)
                Spacer(minLength: 0)
                Text(author).font(.system(size: 6.5 * unit, weight: .medium)).opacity(0.75).lineLimit(2)
            }
            .foregroundStyle(Color(argb: 0xfff2efe8))
            .padding(EdgeInsets(top: 14 * unit, leading: 13 * unit, bottom: 12 * unit, trailing: 20 * unit))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) { Ribbon().fill(Color(argb: 0xfff2efe8).opacity(0.8)).frame(width: 7 * unit, height: 20 * unit).padding(.trailing, 9 * unit) }
        }
        .background(Color(argb: cloth))
        .aspectRatio(2 / 3, contentMode: .fit)
    }
}

/// A bookmark: 栞, the app's name.
struct Ribbon: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY - r.width * 0.42))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
        }
    }
}

struct Pressed: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1).scaleEffect(configuration.isPressed ? 0.98 : 1).animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}
