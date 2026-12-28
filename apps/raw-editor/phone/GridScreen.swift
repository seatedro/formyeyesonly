import SwiftUI

struct GridScreen: View {
    @Bindable private var library = Library.shared
    @State private var choosing = false
    @State private var selecting = false
    @State private var exporting = false
    @State private var path: [UInt32] = []
    @State private var width: CGFloat = 390
    @Environment(\.displayScale) private var scale

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle(selecting ? "\(library.summary.selected) selected" : library.folderName ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .navigationDestination(for: UInt32.self) { _ in DevelopScreen() }
        }
        .modifier(Notice())
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { path = []; selecting = false; library.openFolder(url) }
        }
        .sheet(isPresented: $exporting) { ExportSheet(many: true) }
        .sheet(item: $library.exported, onDismiss: library.clearExports) { ShareSheet(urls: $0.urls).presentationDetents([.medium, .large]) }
    }

    @ViewBuilder private var content: some View {
        if library.folderName == nil {
            VStack(spacing: 12) {
                Text("Open a folder of RAW photos").font(.title2.weight(.medium))
                Text("Photos stay where they are. Edits are saved in small files beside them.").foregroundStyle(Ink.muted).multilineTextAlignment(.center)
                Button("Choose a folder") { choosing = true }.buttonStyle(.borderedProminent).foregroundStyle(.black).padding(.top, 8)
            }
            .padding(32)
        } else if library.tiles.isEmpty {
            ContentUnavailableView { Text("No RAW photos here") } actions: { Button("Choose another folder") { choosing = true } }
        } else if library.shown.isEmpty {
            ContentUnavailableView { Text("No photo passes the filter") } actions: { Button("Show all") { library.act(.FilterStars, 0); library.act(.FilterFlag, 0) } }
        } else { grid }
    }

    private var grid: some View {
        let columns = width > 600 ? 5 : 3, gap: CGFloat = 2
        let side = (width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: gap), count: columns), spacing: gap) {
                ForEach(library.shown, id: \.self) { photo in
                    if Int(photo) < library.tiles.count {
                        let tile = library.tiles[Int(photo)]
                        TileView(tile: tile, side: side, selecting: selecting)
                            .onTapGesture { tapped(photo) }
                            .onAppear { library.appeared(photo) }
                            .onDisappear { library.disappeared(photo) }
                    }
                }
            }
            if library.summary.kept_apart != 0 {
                Text("This folder can't be written to, so its edits are kept in the app.").font(.footnote).foregroundStyle(Ink.muted).padding()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: side, initial: true) { library.tilePixels = CGSize(width: side * scale, height: side * scale) }
    }

    private func tapped(_ photo: UInt32) {
        if selecting { library.act(.Toggle, Int(photo)) } else { library.openPhoto(photo); path = [photo] }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if library.folderName != nil {
            ToolbarItem(placement: .topBarLeading) {
                if selecting { Button("All") { library.act(.SelectAll) } } else { Button("Folder", systemImage: "folder") { choosing = true } }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !selecting { filter }
                Button(selecting ? "Done" : "Select") { selecting.toggle(); library.act(.SelectNone) }
            }
        }
        if selecting {
            ToolbarItemGroup(placement: .bottomBar) {
                let none = library.summary.selected == 0
                Menu("Rate", systemImage: "star") {
                    ForEach((0...5).reversed(), id: \.self) { n in Button(n == 0 ? "No stars" : String(repeating: "★", count: n)) { library.act(.Rate, many: true, n) } }
                }.disabled(none)
                Spacer()
                Button("Reject", systemImage: "xmark.circle") { library.act(.Reject, many: true) }.disabled(none)
                Spacer()
                Button("Paste edits", systemImage: "doc.on.clipboard") {
                    library.act(.Paste, many: true)
                    library.message = "Pasted on \(photos(library.summary.selected))"
                }.disabled(none || library.summary.has_copied == 0)
                Spacer()
                Menu("Presets", systemImage: "camera.filters") {
                    if library.presets.isEmpty { Text("No presets yet") }
                    ForEach(Array(library.presets.enumerated()), id: \.offset) { i, name in Button(name) { library.act(.ApplyPreset, many: true, i) } }
                    Divider()
                    Button("Reset edits", role: .destructive) { library.act(.Reset, many: true) }
                }.disabled(none)
                Spacer()
                Button("Undo", systemImage: "arrow.uturn.backward") { library.act(.Undo) }.disabled(library.summary.can_undo == 0)
                Spacer()
                Button("Export", systemImage: "square.and.arrow.up") { exporting = true }.disabled(none)
            }
        }
    }

    private var filter: some View {
        let on = library.summary.filter_stars > 0 || library.summary.filter_flag > 0
        return Menu("Filter", systemImage: on ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
            Picker("Stars", selection: Binding(get: { Int(library.summary.filter_stars) }, set: { library.act(.FilterStars, $0) })) {
                Text("Any stars").tag(0)
                ForEach(1...5, id: \.self) { Text(String(repeating: "★", count: $0) + ($0 < 5 ? " or more" : "")).tag($0) }
            }
            Picker("Rejected", selection: Binding(get: { Int(library.summary.filter_flag) }, set: { library.act(.FilterFlag, $0) })) {
                Text("All photos").tag(0)
                Text("Not rejected").tag(1)
                Text("Only rejected").tag(2)
            }
        }
    }
}

func photos(_ n: some BinaryInteger) -> String { n == 1 ? "1 photo" : "\(n) photos" }

struct TileView: View {
    let tile: Tile
    let side: CGFloat
    let selecting: Bool

    var body: some View {
        ZStack {
            Color(white: 0.09)
            if let image = tile.image { Image(decorative: image, scale: 3).resizable().aspectRatio(contentMode: .fit).opacity(tile.rejected ? 0.3 : 1) }
            if tile.failed { Image(systemName: "exclamationmark.triangle").foregroundStyle(Ink.muted) }
        }
        .frame(width: side, height: side)
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 3) {
                if tile.rejected { Image(systemName: "xmark.circle.fill") }
                if tile.rating > 0 { Text(String(repeating: "★", count: tile.rating)) }
                if tile.edited { Image(systemName: "slider.horizontal.3") }
            }
            .font(.system(size: 9)).foregroundStyle(.white).shadow(color: .black, radius: 2).padding(5)
        }
        .overlay(alignment: .bottomTrailing) {
            if selecting {
                Image(systemName: tile.selected ? "checkmark.circle.fill" : "circle").font(.system(size: 20))
                    .foregroundStyle(tile.selected ? AnyShapeStyle(.black) : AnyShapeStyle(.white), .white).shadow(radius: 2).padding(6)
            }
        }
        .overlay { if selecting && tile.selected { Rectangle().strokeBorder(.white, lineWidth: 2) } }
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel(tile.name + (tile.rating > 0 ? ", \(tile.rating) stars" : "") + (tile.rejected ? ", rejected" : ""))
        .accessibilityAddTraits(tile.selected && selecting ? [.isButton, .isSelected] : .isButton)
    }
}

struct ExportSheet: View {
    let many: Bool
    private let library = Library.shared
    @AppStorage("export-longest") private var longest = 0
    @AppStorage("export-quality") private var quality = 0.9
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("Longest side", selection: $longest) {
                    Text("Full").tag(0)
                    ForEach([4096, 2560, 1600], id: \.self) { Text("\($0) px").tag($0) }
                }
                Picker("Quality", selection: $quality) {
                    Text("Small file").tag(0.7)
                    Text("Good").tag(0.9)
                    Text("Best").tag(0.97)
                }
            }
            .navigationTitle("Export \(photos(many ? library.summary.selected : 1))").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") { dismiss(); library.export(many: many, longest: UInt32(longest), quality: Float(quality)) }
                }
            }
        }
        .presentationDetents([.height(240)])
    }
}
