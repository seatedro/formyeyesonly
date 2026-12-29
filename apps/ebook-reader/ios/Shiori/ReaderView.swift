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
                if !adjusting {
                    VoiceBar(model: model, voice: model.voice, controls: $controls)
                }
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
        .onChange(of: phase) {
            if phase != .active {
                model?.voice.save()
                leave()
                publish()
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(45))
                if !Task.isCancelled && phase == .active { publish() }
            }
        }
        .onDisappear { model?.voice.close(); leave() }
        .sheet(isPresented: $contents) { if let model { ContentsView(model: model) { controls = false } } }
        .sheet(item: Binding { model?.noting } set: { model?.noting = $0 }) { highlight in if let model { NoteEditor(model: model, highlight: highlight) } }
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
            let opened = try ReaderModel(item: item, settings: settings.reader)
            opened.onSave = { [library, item] progress in library.update(item.id) { $0.progress = progress } }
            model = opened
            library.update(item.id) { $0.opened = .now }
        } catch { failure = error.localizedDescription }
    }

    private func leave() { model?.write() }

    private func publish() {
        library.sync.run(defaults: ReaderSettings().json, canApply: { false }, reload: {})
    }

    private func toggle() {
        withAnimation(.smooth(duration: 0.25)) {
            if adjusting { adjusting = false } else { controls.toggle() }
        }
    }

    // The controls float in the page's margins, above and below the text

    private func bars(_ model: ReaderModel) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                BarButton(name: "Library", symbol: "chevron.left") { dismiss() }.floating(in: .circle)
                Spacer(minLength: 8)
                if let place = model.returnPlace {
                    Button { model.go(to: place) } label: { Label("Go back", systemImage: "arrow.uturn.backward").font(.footnote.weight(.semibold)).padding(.horizontal, 16).frame(height: 44).contentShape(.rect) }
                        .buttonStyle(Pressed()).floating(in: .capsule)
                    Spacer(minLength: 8)
                }
                HStack(spacing: 0) {
                    BarButton(name: "Audiobook", symbol: "headphones") {
                        model.voice.open = true
                        controls = false
                    }
                    BarButton(name: "Contents", symbol: "list.bullet") { contents = true }
                    BarButton(name: "Text and theme", symbol: "textformat.size") {
                        withAnimation(.spring(duration: 0.38, bounce: 0.12)) { adjusting = true; controls = false }
                    }
                }
                .padding(.horizontal, 4)
                .floating(in: .capsule)
            }
            .padding(.horizontal, 16)
            Spacer()
            if let scrubbing {
                VStack(spacing: 3) {
                    Text(model.title(at: scrubbing)).font(.system(.subheadline, design: .serif, weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
                }
                .padding(.horizontal, 20).padding(.vertical, 12).floating(in: .rect(cornerRadius: 20)).padding(.bottom, 10).padding(.horizontal, 40)
                .transition(.opacity)
            }
            HStack(spacing: 14) {
                Scrubber(value: scrubbing ?? model.progress, onChange: { v in withAnimation(.smooth(duration: 0.15)) { scrubbing = v } }, onEnd: { model.go(toProgress: $0); scrubbing = nil })
                Text(scrubbing ?? model.progress, format: .percent.precision(.fractionLength(0))).font(.footnote.weight(.medium)).monospacedDigit().frame(minWidth: 36, alignment: .trailing)
            }
            .padding(.leading, 22).padding(.trailing, 18)
            .frame(height: 46)
            .floating(in: .capsule)
            .padding(.horizontal, 16)
        }
        .opacity(controls ? 1 : 0)
        .allowsHitTesting(controls)
        .accessibilityHidden(!controls)
    }

    /// The running title above the text and the reader's progress below it, on the text's own margins.
    private func footer(_ model: ReaderModel) -> some View {
        VStack(spacing: 0) {
            Text(model.chapterTitle).italic().lineLimit(1).frame(maxWidth: 260).padding(.top, 8).opacity(model.opensChapter ? 0 : 1)
            Spacer()
            HStack {
                if model.minutesLeft > 0 { Text(model.minutesLeft == 1 ? "1 min left in chapter" : "\(model.minutesLeft) min left in chapter") }
                Spacer()
                Text(model.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            .padding(.bottom, 10).opacity(model.voice.open ? 0 : 1)
        }
        .font(.system(size: 12.5, design: .serif)).foregroundStyle(Color(argb: model.palette.secondary))
        .padding(.horizontal, settings.reader.marginLeft)
        .opacity(controls || adjusting || model.page == nil ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Soft glass above the page.
    @ViewBuilder func floating(in shape: some Shape) -> some View {
        if #available(iOS 26, *) { glassEffect(.regular, in: shape) } else { background(.regularMaterial, in: shape).shadow(color: .black.opacity(0.1), radius: 14, y: 4) }
    }
}

struct BarButton: View {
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
    @State private var showsNotes = false

    var body: some View {
        let entries = Array(model.book.info.contents.enumerated()), current = model.currentEntry, notes = model.notes
        let ink = Color(argb: model.palette.text)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.item.shortTitle).font(.system(.title2, design: .serif, weight: .medium))
                    Text(model.item.byline).font(.subheadline).opacity(0.6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28).padding(.top, 36).padding(.bottom, 20)
                if !notes.isEmpty {
                    HStack(spacing: 24) {
                        tab("Contents", on: !showsNotes) { showsNotes = false }
                        tab("Highlights", on: showsNotes) { showsNotes = true }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 28).padding(.bottom, 12)
                }
                if showsNotes, !notes.isEmpty {
                    NotesList(model: model, notes: notes) { onOpen(); dismiss() }
                } else { LazyVStack(alignment: .leading, spacing: 0) {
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
                .padding(.bottom, 32) }
            }
            .onAppear { if let current, current > 6 { scroll.scrollTo(current, anchor: .center) } }
        }
        .overlay { if entries.isEmpty, !showsNotes { Text("This book has no table of contents.").font(.subheadline).opacity(0.6) } }
        .foregroundStyle(ink)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(argb: model.palette.background))
        .environment(\.colorScheme, model.palette.dark ? .dark : .light)
    }
}

extension ContentsView {
    fileprivate func tab(_ name: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(name).font(.subheadline.weight(.semibold)).opacity(on ? 1 : 0.45).frame(minHeight: 44).contentShape(.rect) }
            .buttonStyle(Pressed()).accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct NotesList: View {
    let model: ReaderModel
    var notes: [Highlight]
    var onOpen: () -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 28) {
            ForEach(notes) { h in
                Button {
                    model.go(to: .init(section: h.anchor.section, offset: h.anchor.start), from: model.place)
                    onOpen()
                } label: {
                    HStack(alignment: .top, spacing: 14) {
                        Capsule().fill(color(h)).frame(width: 4)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(h.anchor.text).font(.system(.body, design: .serif)).lineLimit(6)
                            if !h.note.isEmpty { Text(h.note).font(.subheadline).opacity(0.85) }
                            Text(model.chapterTitle(of: h)).font(.caption).opacity(0.55).lineLimit(1)
                        }
                        .multilineTextAlignment(.leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(Pressed())
                .accessibilityElement(children: .combine)
                .contextMenu {
                    Button("Delete Highlight", systemImage: "trash", role: .destructive) { model.changeHighlight(h.id) { $0.deleted = true } }
                }
            }
        }
        .padding(.horizontal, 28).padding(.vertical, 12).padding(.bottom, 32)
    }

    private func color(_ h: Highlight) -> Color {
        let all = model.palette.highlights
        return all.isEmpty ? .gray : Color(argb: all[min(max(h.color, 0), all.count - 1)])
    }
}

private struct NoteEditor: View {
    let model: ReaderModel
    let highlight: Highlight
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var writing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(highlight.anchor.text).font(.system(.subheadline, design: .serif)).opacity(0.6).lineLimit(2)
                Spacer(minLength: 16)
                Button("Done") { dismiss() }.font(.body.weight(.semibold)).buttonStyle(Pressed())
            }
            TextField("Write a note", text: $text, axis: .vertical).font(.body).focused($writing).frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(24)
        .foregroundStyle(Color(argb: model.palette.text))
        .environment(\.colorScheme, model.palette.dark ? .dark : .light)
        .presentationDetents([.height(240), .large])
        .presentationBackground(Color(argb: model.palette.background))
        .onAppear { text = highlight.note; writing = true }
        .onDisappear {
            let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if note != highlight.note { model.changeHighlight(highlight.id) { $0.note = note } }
        }
    }
}
