import SwiftUI

struct DevelopScreen: View {
    enum Mode: String, CaseIterable {
        case adjust = "Adjust", curve = "Curve", crop = "Crop", presets = "Presets", rate = "Rate"
        var symbol: String {
            switch self {
            case .adjust: "slider.horizontal.3"
            case .curve: "point.topleft.down.to.point.bottomright.curvepath"
            case .crop: "crop.rotate"
            case .presets: "camera.filters"
            case .rate: "star"
            }
        }
    }

    @Bindable private var library = Library.shared
    @State private var mode = Mode.adjust
    @State private var field = Field.exposure
    @State private var exporting = false
    @State private var beforeCrop: rawcore_Edits?

    var body: some View {
        VStack(spacing: 0) {
            PhotoView(cropping: mode == .crop, redraws: library.redraws, photo: library.open)
                .clipped()
                .overlay(alignment: .topTrailing) { if mode == .adjust || mode == .curve { HistogramView(histogram: library.histogram).frame(width: 104, height: 44).padding(8) } }
                .overlay(alignment: .bottom) { trouble }
            if library.exporting { exports }
            controls.frame(height: mode == .curve ? 210 : 128).frame(maxWidth: .infinity).disabled(library.state.problem != 0)
            modes
        }
        .background(.black)
        .navigationTitle(library.open.map { library.tiles[Int($0)].name } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .onAppear { library.wantPreviews() }
        .onDisappear { library.act(.Settle) }
        .onChange(of: library.open) { if mode == .crop { mode = .adjust } }
        .sheet(isPresented: $exporting) { ExportSheet(many: false) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Undo", systemImage: "arrow.uturn.backward") { library.act(.Undo) }.disabled(library.summary.can_undo == 0)
            Button("Redo", systemImage: "arrow.uturn.forward") { library.act(.Redo) }.disabled(library.summary.can_redo == 0)
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Export", systemImage: "square.and.arrow.up") { exporting = true }
                Button("Copy edits", systemImage: "doc.on.doc") { library.act(.Copy, Int(Groups.look)); library.message = "Edits copied" }
                Button("Copy edits and crop", systemImage: "crop") { library.act(.Copy, Int(Groups.all)); library.message = "Edits copied" }
                Button("Paste edits", systemImage: "doc.on.clipboard") { library.act(.Paste) }.disabled(library.summary.has_copied == 0)
                Divider()
                Button("Reset", systemImage: "arrow.counterclockwise", role: .destructive) { library.act(.Reset) }
            }
        }
    }

    @ViewBuilder private var trouble: some View {
        let words = library.state.problem == 1 ? "Its edits file is damaged, so it's left alone." : library.state.problem == 2 ? "Edited in a newer version, so it can't be changed here."
            : library.open.map { library.tiles[Int($0)].failed } == true ? "Can't read this photo." : nil
        if let words { Text(words).font(.footnote).padding(10).background(.black.opacity(0.75), in: .rect(cornerRadius: 8)).padding(12) }
    }

    private var exports: some View {
        HStack {
            Text("Exporting \(library.exportsDone + 1) of \(library.exportsTotal)").foregroundStyle(Ink.muted)
            Spacer()
            Button("Stop") { library.stopExports() }
        }
        .font(.footnote).padding(.horizontal, 16).padding(.vertical, 8)
    }

    @ViewBuilder private var controls: some View {
        switch mode {
        case .adjust:
            VStack(spacing: 4) {
                Dial(field: field)
                ScrollView(.horizontal) {
                    HStack(spacing: 4) { ForEach(Field.adjustments) { f in FieldButton(field: f, on: f == field) { field = f } } }.padding(.horizontal, 12)
                }
                .scrollIndicators(.hidden)
            }
        case .curve: CurveEditor().padding(.horizontal, 16).padding(.vertical, 6)
        case .crop: CropControls { finished in
            if !finished, let beforeCrop { library.setEdits(beforeCrop) }
            mode = .adjust
        }
        case .presets: PresetControls()
        case .rate: RateControls()
        }
    }

    private var modes: some View {
        HStack(spacing: 0) {
            ForEach(Mode.allCases, id: \.self) { m in
                Button {
                    if m == .crop { beforeCrop = library.state.edits }
                    mode = m
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: m.symbol).font(.system(size: 17)).frame(height: 20)
                        Text(m.rawValue).font(.caption2)
                    }
                    .foregroundStyle(m == mode ? .white : Ink.muted).frame(maxWidth: .infinity, minHeight: 48).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(m == mode ? .isSelected : [])
            }
        }
        .padding(.top, 2)
    }
}

enum Groups {
    static let look: UInt32 = 31, all: UInt32 = 63
    static let names: [(String, UInt32)] = [("White balance", 1), ("Exposure", 2), ("Contrast and curve", 4), ("Highlights and shadows", 8), ("Saturation", 16), ("Crop and straightening", 32)]
}

struct FieldButton: View {
    let field: Field
    let on: Bool
    let choose: () -> Void
    private let library = Library.shared

    var body: some View {
        let value = library.value(field), changed = field.show(value) != field.show(rest)
        Button(action: choose) {
            VStack(spacing: 4) {
                Image(systemName: field.symbol).font(.system(size: 17)).frame(height: 20)
                Text(field.name).font(.caption2)
                Circle().frame(width: 4, height: 4).opacity(changed ? 1 : 0)
            }
            .foregroundStyle(on ? .white : Ink.muted).frame(width: 74, height: 56).background(on ? Ink.raised : .clear, in: .rect(cornerRadius: 10)).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(field.name).accessibilityValue(field.show(value)).accessibilityAddTraits(on ? .isSelected : [])
    }

    private var rest: Float {
        switch field {
        case .temperature: library.state.edits.custom_white_balance != 0 ? .infinity : library.value(field)
        case .tint: library.state.edits.custom_white_balance != 0 ? .infinity : library.value(field)
        default: 0
        }
    }
}

/// A ruler that slides under a mark. Tap twice to put the value back.
struct Dial: View {
    let field: Field
    private let library = Library.shared
    @State private var dragging = false
    @State private var lastTick = 0

    var body: some View {
        let value = library.value(field), range = field.range
        VStack(spacing: 2) {
            Text(field.show(value)).font(.callout.weight(.medium).monospacedDigit()).accessibilityHidden(true)
            Canvas { context, size in
                let step = field.perPoint * 10, middle = size.width / 2
                let first = Int(((value - Float(middle) * field.perPoint) / step).rounded(.down)), last = Int(((value + Float(middle) * field.perPoint) / step).rounded(.up))
                for tick in first...max(first, last) {
                    let at = Float(tick) * step
                    if at < range.lowerBound - step * 0.01 || at > range.upperBound + step * 0.01 { continue }
                    let x = middle + CGFloat((at - value) / field.perPoint), tall = tick % 5 == 0
                    let fade = 1 - abs(x - middle) / middle
                    context.fill(Path(CGRect(x: x - 0.5, y: tall ? 6 : 10, width: 1, height: tall ? 16 : 8)), with: .color(.white.opacity(max(fade, 0) * (tall ? 0.8 : 0.4))))
                }
                context.fill(Path(CGRect(x: middle - 1, y: 0, width: 2, height: 28)), with: .color(.white))
            }
            .frame(height: 28)
        }
        .padding(.top, 6).contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 1).onChanged { g in
            if !dragging { dragging = true; library.act(.Hold) }
            library.act(.DragField, Int(field.rawValue), -Float(g.translation.width) * field.perPoint)
            let tick = Int((library.value(field) / (field.perPoint * 50)).rounded(.down))
            if tick != lastTick { lastTick = tick; UISelectionFeedbackGenerator().selectionChanged() }
        }.onEnded { _ in dragging = false; library.act(.Settle) })
        .simultaneousGesture(TapGesture(count: 2).onEnded { library.act(.ResetField, Int(field.rawValue)) })
        .accessibilityElement().accessibilityIdentifier("dial").accessibilityLabel(field.name).accessibilityValue(field.show(value))
        .accessibilityAdjustableAction { direction in
            library.act(.Hold)
            library.act(.DragField, Int(field.rawValue), field.perPoint * (direction == .increment ? 10 : -10))
            library.act(.Settle)
        }
    }
}

struct HistogramView: View {
    let histogram: Histogram

    var body: some View {
        Canvas { context, size in
            func line(_ v: [Float], closed: Bool) -> Path {
                var path = Path()
                guard v.count > 1 else { return path }
                if closed { path.move(to: CGPoint(x: 0, y: size.height)) }
                for (i, h) in v.enumerated() {
                    let p = CGPoint(x: size.width * CGFloat(i) / CGFloat(v.count - 1), y: size.height - CGFloat(h) * (size.height - 2))
                    if i == 0 && !closed { path.move(to: p) } else { path.addLine(to: p) }
                }
                if closed { path.addLine(to: CGPoint(x: size.width, y: size.height)); path.closeSubpath() }
                return path
            }
            context.fill(line(histogram.luma, closed: true), with: .color(.white.opacity(0.35)))
            for (v, color) in [(histogram.red, Color(red: 0.85, green: 0.4, blue: 0.37)), (histogram.green, Color(red: 0.4, green: 0.7, blue: 0.42)), (histogram.blue, Color(red: 0.38, green: 0.54, blue: 0.84))] {
                context.stroke(line(v, closed: false), with: .color(color), lineWidth: 1)
            }
        }
        .background(.black.opacity(0.55), in: .rect(cornerRadius: 6)).clipShape(.rect(cornerRadius: 6)).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Drag a point, or tap the line to add one. Tap a point twice to take it away.
struct CurveEditor: View {
    private let library = Library.shared
    @State private var point: UInt32?
    @State private var missed = false

    var body: some View {
        let edits = library.state.edits
        GeometryReader { box in
            let pad: CGFloat = 10, w = box.size.width - pad * 2, h = box.size.height - pad * 2
            Canvas { context, _ in
                for i in 0...4 {
                    let t = CGFloat(i) / 4
                    context.stroke(Path { $0.move(to: CGPoint(x: pad + t * w, y: pad)); $0.addLine(to: CGPoint(x: pad + t * w, y: pad + h)) }, with: .color(Color(white: 0.2)))
                    context.stroke(Path { $0.move(to: CGPoint(x: pad, y: pad + t * h)); $0.addLine(to: CGPoint(x: pad + w, y: pad + t * h)) }, with: .color(Color(white: 0.2)))
                }
                var table = [Float](repeating: 0, count: 65), e = edits
                rawcore_curve(&e, &table, table.count)
                context.stroke(Path { path in
                    for (i, y) in table.enumerated() {
                        let p = CGPoint(x: pad + CGFloat(i) / 64 * w, y: pad + (1 - CGFloat(min(max(y, 0), 1))) * h)
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                }, with: .color(.white), lineWidth: 1.5)
                for p in points(edits) { context.fill(Path(ellipseIn: CGRect(x: pad + p.x * w - 5, y: pad + (1 - p.y) * h - 5, width: 10, height: 10)), with: .color(.white)) }
            }
            .background(Color(white: 0.09), in: .rect(cornerRadius: 8)).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let x = (g.location.x - pad) / w, y = 1 - (g.location.y - pad) / h
                if point == nil, !missed { point = library.pressCurve(x: (g.startLocation.x - pad) / w, y: 1 - (g.startLocation.y - pad) / h); missed = point == nil }
                if let point { library.moveCurve(point, x: x, y: y) }
            }.onEnded { _ in point = nil; missed = false; library.act(.Settle) })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { g in
                let x = (g.location.x - pad) / w, y = 1 - (g.location.y - pad) / h
                if let at = points(library.state.edits).firstIndex(where: { hypot($0.x - x, $0.y - y) < 0.09 }) { library.act(.RemovePoint, at) }
            })
        }
        .overlay(alignment: .topLeading) { if edits.curve_count > 0 { Button("Clear") { library.act(.ResetCurve) }.font(.footnote).padding(18) } }
        .accessibilityElement(children: .contain).accessibilityIdentifier("curve")
    }

    private func points(_ e: rawcore_Edits) -> [CGPoint] {
        let xs = withUnsafeBytes(of: e.curve_x) { Array($0.bindMemory(to: Float.self)) }, ys = withUnsafeBytes(of: e.curve_y) { Array($0.bindMemory(to: Float.self)) }
        return (0..<Int(e.curve_count)).map { CGPoint(x: CGFloat(xs[$0]), y: CGFloat(ys[$0])) }
    }
}

struct CropControls: View {
    let finish: (Bool) -> Void
    private let library = Library.shared

    var body: some View {
        VStack(spacing: 8) {
            Dial(field: .angle)
            HStack(spacing: 18) {
                Button("Cancel") { finish(false) }
                Spacer()
                Button("Turn left", systemImage: "rotate.left") { library.act(.Turn, 0) }.labelStyle(.iconOnly)
                Menu("Shape", systemImage: "aspectratio") {
                    ForEach([("Original", Float(0)), ("Square", 1), ("5:4", 1.25), ("4:3", 4 / 3), ("3:2", 1.5), ("16:9", 16 / 9)], id: \.0) { name, ratio in
                        Button(name) { library.act(.Ratio, 0, ratio > 0 && standing ? 1 / ratio : ratio) }
                    }
                    Divider()
                    Button("Swap sides", systemImage: "rectangle.portrait.rotate") { library.act(.FlipRatio) }
                }.labelStyle(.iconOnly)
                Button("Reset crop", systemImage: "arrow.counterclockwise") { library.act(.ResetCrop) }.labelStyle(.iconOnly)
                Spacer()
                Button("Done") { finish(true) }.fontWeight(.semibold)
            }
            .font(.body).padding(.horizontal, 20).frame(height: 44)
        }
    }

    /// Whether the crop is taller than wide now.
    private var standing: Bool {
        var state = library.state, w: Float = 1, h: Float = 1
        rawcore_picture_size(&state.edits, &state.shot, &w, &h)
        return h > w
    }
}

struct PresetControls: View {
    private let library = Library.shared
    @State private var naming = false

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Button { naming = true } label: { Label("Save preset", systemImage: "plus").padding(.horizontal, 14).frame(height: 40).background(Ink.raised, in: .capsule) }
                ForEach(Array(library.presets.enumerated()), id: \.element) { i, name in
                    Button { library.act(.ApplyPreset, i) } label: { Text(name).padding(.horizontal, 14).frame(height: 40).background(Ink.raised, in: .capsule) }
                        .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { library.deletePreset(i) } }
                }
                if library.presets.isEmpty { Text("Save a photo's edits as a preset to use them on others.").font(.footnote).foregroundStyle(Ink.muted) }
            }
            .buttonStyle(.plain).font(.subheadline).padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden).frame(maxHeight: .infinity)
        .sheet(isPresented: $naming) { PresetSheet() }
    }
}

struct PresetSheet: View {
    private let library = Library.shared
    @State private var name = ""
    @State private var groups = Groups.look
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name).focused($typing)
                Section("Keep from this photo") {
                    ForEach(Groups.names, id: \.1) { title, bit in
                        Toggle(title, isOn: Binding(get: { groups & bit != 0 }, set: { groups = $0 ? groups | bit : groups & ~bit })).tint(.green)
                    }
                }
            }
            .navigationTitle("Save preset").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { library.savePreset(name.trimmingCharacters(in: .whitespaces), groups: groups); dismiss() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || groups == 0)
                }
            }
            .onAppear { typing = true }
        }
    }
}

struct RateControls: View {
    private let library = Library.shared

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...5, id: \.self) { n in
                Button { library.act(.Rate, n) } label: { Image(systemName: n <= Int(library.state.rating) ? "star.fill" : "star").font(.system(size: 24)).frame(width: 46, height: 52).contentShape(.rect) }
                    .accessibilityLabel(n == 1 ? "1 star" : "\(n) stars").accessibilityAddTraits(n == Int(library.state.rating) ? .isSelected : [])
            }
            Spacer().frame(width: 12)
            Button { library.act(.Reject) } label: { Image(systemName: library.state.rejected != 0 ? "xmark.circle.fill" : "xmark.circle").font(.system(size: 24)).frame(width: 46, height: 52).contentShape(.rect) }.accessibilityLabel("Reject")
        }
        .buttonStyle(.plain)
    }
}
