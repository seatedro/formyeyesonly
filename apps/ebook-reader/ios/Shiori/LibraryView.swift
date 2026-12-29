import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(Library.self) private var library
    @State private var choosing = false
    @State private var reading: LibraryItem?
    @State private var removing: LibraryItem?
    @State private var detailing: LibraryItem?
    @State private var opened: Series?

    var body: some View {
        @Bindable var library = library
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if let current = library.items.first {
                    Button { reading = current } label: { CurrentBook(item: current).id(current.id) }
                        .buttonStyle(Pressed())
                        .contextMenu { menu(current) }
                        .padding(.top, 20)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 26, alignment: .top)], alignment: .leading, spacing: 34) {
                    ForEach(Shelf.arranged(library.items)) { thing in
                        switch thing {
                        case .book(let item):
                            Button { reading = item } label: { ShelfBook(item: item) }
                                .buttonStyle(Pressed())
                                .contextMenu { menu(item) }
                        case .series(let series):
                            Button { opened = series } label: { SeriesStack(series: series) }.buttonStyle(Pressed())
                        }
                    }
                }
                .padding(.top, 52)
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 56)
            .background(alignment: .top) { if let current = library.items.first { Glow(item: current).id(current.id) } }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color("Shelf"))
        .overlay { if library.items.isEmpty && !library.importing { empty } }
        .fileImporter(isPresented: $choosing, allowedContentTypes: Library.types, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await library.add(urls) } }
        }
        .fullScreenCover(item: $reading) { ReaderView(item: $0) }
        .sheet(item: $detailing) { DetailsView(id: $0.id) }
        .sheet(item: $opened) { series in
            SeriesView(name: series.name) { item in
                opened = nil
                // The reader can only come up once the sheet has gone.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { reading = item }
            }
        }
        .confirmationDialog("Remove this book?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { item in
            Button("Remove Book", role: .destructive) { library.remove(item) }
        } message: { Text("“\($0.title)”, your place and your highlights will be deleted from this iPhone.") }
        .alert("Couldn’t Add Book", isPresented: Binding { library.problem != nil } set: { if !$0 { library.problem = nil } }) {} message: { Text(library.problem ?? "") }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text("Shiori").font(.system(.title2, design: .serif, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if library.importing { ProgressView().padding(.trailing, 8) }
            Button { choosing = true } label: {
                Image(systemName: "plus").font(.system(size: 18, weight: .medium)).frame(width: 44, height: 44).background(.primary.opacity(0.06), in: .circle)
            }
            .buttonStyle(Pressed())
            .accessibilityLabel("Add books")
        }
        .padding(.top, 6)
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

    @ViewBuilder private func menu(_ item: LibraryItem) -> some View {
        Button("Details", systemImage: "info.circle") { detailing = item }
        Button("Remove", systemImage: "trash", role: .destructive) { removing = item }
    }
}

/// The book being read, or the one to start with.
private struct CurrentBook: View {
    var item: LibraryItem

    var body: some View {
        VStack(spacing: 0) {
            Cover(item: item).frame(width: 196).shadow(color: .black.opacity(0.22), radius: 26, y: 18)
            Text(item.shortTitle).font(.system(.title, design: .serif, weight: .medium)).lineLimit(3).minimumScaleFactor(0.75).padding(.top, 30)
            Text(item.byline).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).padding(.top, 5)
            if item.opened != nil {
                HStack(spacing: 12) {
                    ProgressLine(value: item.progress).frame(width: 120)
                    Text(readingLabel(item.progress)).font(.footnote.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.top, 18)
            } else {
                Text("Start reading").font(.subheadline.weight(.semibold)).padding(.horizontal, 22).frame(height: 44).background(.primary.opacity(0.08), in: .capsule).padding(.top, 18)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// The colours of the current book's cover, spread softly behind it.
private struct Glow: View {
    var item: LibraryItem
    /// With the book it belongs to, so that one book never shows another's.
    @State private var loaded: (id: String, image: UIImage?)?

    private var image: UIImage? { loaded?.id == item.cover.path ? loaded?.image : nil }

    var body: some View {
        Color.clear.frame(height: 620).overlay {
            if let image { Image(uiImage: image).resizable().scaledToFill().blur(radius: 70, opaque: true).saturation(1.3).opacity(0.42).transition(.opacity) }
        }
        .clipped()
        .mask { LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.75), location: 0.45), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
        .ignoresSafeArea()
        .offset(y: -120)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: item.cover.path) {
            guard item.showsCover else { return }
            let id = item.cover.path
            let small = await UIImage(contentsOfFile: item.cover.path)?.byPreparingThumbnail(ofSize: CGSize(width: 60, height: 90))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.4)) { loaded = (id, small) } }
        }
    }
}

private struct ShelfBook: View {
    var item: LibraryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Cover(item: item)
            Text(item.shortTitle).font(.system(.callout, design: .serif, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading).padding(.top, 14)
            HStack(spacing: 6) {
                Text(item.byline.isEmpty ? "Unknown author" : item.byline).lineLimit(1)
                Spacer(minLength: 0)
                if item.progress > 0 { Text(item.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
            }
            .font(.footnote).foregroundStyle(.secondary).padding(.top, 3)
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
    /// With the book it belongs to, so that one book never shows another's.
    @State private var loaded: (id: String, image: UIImage?)?

    private var image: UIImage? { loaded?.id == item.cover.path ? loaded?.image : nil }

    var body: some View {
        Group {
            if item.showsCover {
                // Every cover gets the same shape, so that they stand level. Most lose only a sliver.
                Color.primary.opacity(0.06).aspectRatio(2 / 3, contentMode: .fit).overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            } else {
                ClothCover(title: item.shortTitle, author: item.byline)
            }
        }
        .overlay { LinearGradient(stops: [.init(color: .white.opacity(0.18), location: 0), .init(color: .black.opacity(0.14), location: 0.025), .init(color: .clear, location: 0.06)], startPoint: .leading, endPoint: .trailing) }
        .clipShape(.rect(cornerRadius: 3))
        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
        .task(id: item.cover.path) {
            guard item.showsCover, image == nil else { return }
            let id = item.cover.path, ready = await UIImage(contentsOfFile: item.cover.path)?.byPreparingForDisplay()
            if !Task.isCancelled { loaded = (id, ready) }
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
            .multilineTextAlignment(.leading)
            .foregroundStyle(Color(argb: 0xfff2efe8))
            .padding(EdgeInsets(top: 14 * unit, leading: 13 * unit, bottom: 12 * unit, trailing: 20 * unit))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlay { Rectangle().strokeBorder(Color(argb: 0xfff2efe8).opacity(0.22), lineWidth: 0.5).padding(5 * unit) }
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
