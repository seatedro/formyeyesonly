import SwiftUI

struct ReaderView: View {
    let item: LibraryItem
    @Environment(SettingsStore.self) private var settings
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var model: ReaderModel?
    @State private var failure: String?
    @State private var controls = false
    @State private var adjusting = false
    @State private var contents = false
    @State private var scrubbing: Double?

    var body: some View {
        ZStack {
            Color(argb: model?.palette.background ?? 0xffffffff).ignoresSafeArea()
            if let model {
                Pager(model: model, onTap: { toggle(); return true }, onRead: { withAnimation(.smooth(duration: 0.2)) { controls = false } }).ignoresSafeArea()
                    .onChange(of: controls || adjusting, initial: true) { model.pager?.controlsShown = controls || adjusting }
                footer(model)
                bars(model)
                if adjusting {
                    SettingsPanel(palette: model.palette).padding(.horizontal, 10).frame(maxHeight: .infinity, alignment: .bottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            } else if let failure {
                ContentUnavailableView { Text("Can’t Open This Book") } description: { Text(failure) } actions: { Button("Close") { dismiss() } }
            }
        }
        .foregroundStyle(ink)
        .tint(ink)
        .environment(\.colorScheme, model?.palette.dark == true ? .dark : .light)
        .statusBarHidden()
        .persistentSystemOverlays(controls || adjusting ? .automatic : .hidden)
        .onAppear(perform: open)
        .onChange(of: settings.reader) { model?.use(settings.reader) }
        .onChange(of: phase) { if phase != .active { leave() } }
        .onDisappear(perform: leave)
        .sheet(isPresented: $contents) { if let model { ContentsView(model: model) { controls = false } } }
        .sheet(item: Binding { model?.footnote } set: { model?.footnote = $0 }) { note in
            ScrollView { Text(note.text).font(.custom("Iowan Old Style", size: 18, relativeTo: .body)).lineSpacing(5).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(28).padding(.top, 8) }
                .foregroundStyle(ink)
                .presentationDetents([.fraction(0.35), .large]).presentationDragIndicator(.visible)
                .presentationBackground(Color(argb: model?.palette.background ?? 0xffffffff))
        }
    }

    private var ink: Color { Color(argb: model?.palette.text ?? 0xff1a1a1a) }
    private var paper: Color { Color(argb: model?.palette.background ?? 0xffffffff) }

    private func open() {
        guard model == nil, failure == nil else { return }
        do {
            model = try ReaderModel(item: item, settings: settings.reader)
            library.update(item.id) { $0.opened = .now }
        } catch { failure = error.localizedDescription }
    }

    private func leave() {
        guard let model else { return }
        model.write()
        library.update(item.id) { $0.progress = model.progress }
    }

    private func toggle() {
        withAnimation(.smooth(duration: 0.25)) {
            if adjusting { adjusting = false } else { controls.toggle() }
        }
    }

    // In the page's margins, so nothing covers the text

    private func bars(_ model: ReaderModel) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                BarButton(name: "Library", symbol: "chevron.left") { dismiss() }
                Spacer(minLength: 8)
                Text(item.title).font(.system(.footnote, design: .serif, weight: .medium)).lineLimit(1).opacity(0.7)
                Spacer(minLength: 8)
                BarButton(name: "Contents", symbol: "list.bullet") { contents = true }
                BarButton(name: "Text and theme", symbol: "textformat.size") {
                    withAnimation(.spring(duration: 0.38, bounce: 0.12)) { adjusting = true; controls = false }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(paper.ignoresSafeArea())
            Spacer()
            VStack(spacing: 6) {
                if let place = model.returnPlace {
                    Button { model.go(to: place) } label: { Label("Go back", systemImage: "arrow.uturn.backward").font(.footnote.weight(.medium)).padding(.horizontal, 16).frame(height: 36).background(ink.opacity(0.08), in: .capsule) }.buttonStyle(Pressed())
                }
                Text(scrubbing.map(model.title(at:)) ?? model.chapterTitle).font(.system(.footnote, design: .serif)).lineLimit(1)
                Scrubber(value: scrubbing ?? model.progress, onChange: { scrubbing = $0 }, onEnd: { model.go(toProgress: $0); scrubbing = nil })
                Text(scrubbing ?? model.progress, format: .percent.precision(.fractionLength(0))).font(.caption).monospacedDigit().opacity(0.6)
            }
            .padding(.horizontal, 28)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity)
            .background(paper.shadow(.drop(color: .black.opacity(0.06), radius: 12, y: -2)), ignoresSafeAreaEdges: .all)
        }
        .opacity(controls ? 1 : 0)
        .allowsHitTesting(controls)
        .accessibilityHidden(!controls)
    }

    private func footer(_ model: ReaderModel) -> some View {
        Group {
            if let page = model.page, !controls, !adjusting { Text("\(page.index + 1) of \(page.count)") }
        }
        .font(.system(size: 11)).monospacedDigit().foregroundStyle(Color(argb: model.palette.secondary))
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 6)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct BarButton: View {
    var name: String
    var symbol: String
    var action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 18, weight: .regular)).frame(width: 44, height: 44).contentShape(.rect) }
            .buttonStyle(Pressed()).accessibilityLabel(name)
    }
}

/// A thin line through the whole book.
private struct Scrubber: View {
    var value: Double
    var onChange: (Double) -> Void
    var onEnd: (Double) -> Void

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.14)).frame(height: 3)
                Capsule().fill(.foreground).frame(width: max(3, w * value), height: 3)
                Circle().fill(.foreground).frame(width: 14, height: 14).offset(x: w * value - 7)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { onChange(min(max($0.location.x / w, 0), 1)) }.onEnded { onEnd(min(max($0.location.x / w, 0), 1)) })
        }
        .frame(height: 32)
        .accessibilityElement()
        .accessibilityLabel("Place in the book")
        .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { onEnd(min(max(value + ($0 == .increment ? 0.02 : -0.02), 0), 1)) }
    }
}

private struct ContentsView: View {
    let model: ReaderModel
    var onOpen: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let entries = Array(model.book.info.contents.enumerated()), current = model.currentEntry
        let ink = Color(argb: model.palette.text)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.item.title).font(.system(.title2, design: .serif, weight: .medium))
                    Text(model.item.author).font(.subheadline).opacity(0.6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28).padding(.top, 36).padding(.bottom, 20)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries, id: \.offset) { i, entry in
                        Button { model.open(entry); onOpen(); dismiss() } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 0) {
                                Text(entry.title).font(.system(.body, design: .serif, weight: entry.depth == 0 ? .medium : .regular)).multilineTextAlignment(.leading)
                                    .opacity(entry.section < 0 ? 0.5 : 1)
                                Spacer(minLength: 16)
                                if i == current { Ribbon().frame(width: 9, height: 20).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }.accessibilityLabel("You are here") }
                            }
                            .padding(.leading, 28 + CGFloat(min(entry.depth, 4)) * 20).padding(.trailing, 28).padding(.vertical, 13)
                            .contentShape(.rect)
                        }
                        .buttonStyle(Pressed())
                        .disabled(entry.section < 0)
                        .id(i)
                    }
                }
                .padding(.bottom, 32)
            }
            .onAppear { if let current, current > 6 { scroll.scrollTo(current, anchor: .center) } }
        }
        .overlay { if entries.isEmpty { Text("This book has no table of contents.").font(.subheadline).opacity(0.6) } }
        .foregroundStyle(ink)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(argb: model.palette.background))
        .environment(\.colorScheme, model.palette.dark ? .dark : .light)
    }
}
