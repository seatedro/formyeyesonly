import SwiftUI

/// Type and theme, over the page they change.
struct SettingsPanel: View {
    var palette: Palette
    @Environment(SettingsStore.self) private var store

    private var ink: Color { Color(argb: palette.text) }

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 12) {
            HStack(spacing: 8) { ForEach(builtInThemes, id: \.self, content: swatch) }
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { ForEach(ReaderFont.all, content: font) }.padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)
                .onAppear { scroll.scrollTo(store.reader.fontFamily, anchor: .center) }
            }
            ValueSlider(name: "Size", value: $store.reader.fontSize, range: 12...40, step: 0.5, ink: ink) { $0.formatted(.number.precision(.fractionLength(0...1))) }
            HStack(spacing: 8) {
                ValueSlider(name: "Spacing", value: $store.reader.lineHeight, range: 1...2.2, step: 0.05, ink: ink) { $0.formatted(.number.precision(.fractionLength(2))) }
                ValueSlider(name: "Margins", value: Binding { store.reader.marginLeft } set: { store.reader.marginLeft = $0; store.reader.marginRight = $0 }, range: 8...72, step: 2, ink: ink) { $0.formatted(.number.precision(.fractionLength(0))) }
            }
            HStack(spacing: 8) {
                choice("Justified", "text.justify", on: store.reader.align == "justify") { store.reader.align = "justify" }
                choice("Left", "text.alignleft", on: store.reader.align == "start") { store.reader.align = "start" }
                choice("Hyphens", "minus", on: store.reader.hyphenation) { store.reader.hyphenation.toggle() }
            }
        }
        .padding(16)
        .foregroundStyle(ink)
        .background {
            RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Color(argb: palette.background))
                .overlay { RoundedRectangle(cornerRadius: 30, style: .continuous).fill(ink.opacity(palette.dark ? 0.09 : 0.035)) }
                .overlay { RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(ink.opacity(0.08), lineWidth: 0.5) }
                .shadow(color: .black.opacity(palette.dark ? 0.5 : 0.16), radius: 30, y: 10)
        }
        .sensoryFeedback(.selection, trigger: store.reader.theme)
        .sensoryFeedback(.selection, trigger: store.reader.fontFamily)
        .sensoryFeedback(.selection, trigger: store.reader.align)
        .sensoryFeedback(.selection, trigger: store.reader.hyphenation)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    /// A small page in the theme's own colours.
    private func swatch(_ name: String) -> some View {
        var s = ReaderSettings()
        s.theme = name
        let p = Palette(s.json), chosen = store.reader.theme == name
        return Button { store.reader.theme = name } label: {
            VStack(spacing: 7) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Aa").font(.custom(ReaderFont.all.first { $0.family == store.reader.fontFamily }?.preview ?? "Iowan Old Style", fixedSize: 21))
                    ForEach([1.0, 0.94, 0.6], id: \.self) { w in
                        Capsule().frame(height: 2).opacity(0.35).scaleEffect(x: w, anchor: .leading)
                    }
                }
                .padding(.horizontal, 11).padding(.vertical, 10)
                .foregroundStyle(Color(argb: p.text))
                .background(Color(argb: p.background), in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(ink.opacity(chosen ? 0.9 : 0.14), lineWidth: chosen ? 2 : 0.5) }
                Text(name).font(.caption2.weight(chosen ? .semibold : .regular)).opacity(chosen ? 1 : 0.6)
            }
        }
        .buttonStyle(Pressed())
        .accessibilityLabel("\(name) theme").accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func font(_ f: ReaderFont) -> some View {
        let chosen = store.reader.fontFamily == f.family
        return Button { store.reader.fontFamily = f.family } label: {
            Text(f.name).font(.custom(f.preview, fixedSize: 17)).padding(.horizontal, 16).frame(height: 44)
                .foregroundStyle(chosen ? Color(argb: palette.background) : ink)
                .background(ink.opacity(chosen ? 1 : 0.07), in: .capsule)
        }
        .buttonStyle(Pressed()).id(f.family)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func choice(_ name: String, _ symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(name, systemImage: symbol).font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity).frame(height: 44)
                .foregroundStyle(on ? Color(argb: palette.background) : ink)
                .background(ink.opacity(on ? 0.88 : 0.07), in: .rect(cornerRadius: 14))
        }
        .buttonStyle(Pressed())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A slider that is its own label: the filled part is the value, and it can be dragged from anywhere on it.
struct ValueSlider: View {
    var name: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var ink: Color
    var label: (Double) -> String
    @State private var start: Double?

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, part = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .leading) {
                Rectangle().fill(ink.opacity(0.07))
                Rectangle().fill(ink.opacity(0.15)).frame(width: w * min(max(part, 0), 1))
                HStack { Text(name); Spacer(); Text(label(value)).monospacedDigit().opacity(0.7) }.font(.footnote.weight(.medium)).lineLimit(1).padding(.horizontal, 14)
            }
            .clipShape(.rect(cornerRadius: 14))
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
                let from = start ?? value
                start = from
                set(from + drag.translation.width / w * (range.upperBound - range.lowerBound))
            }.onEnded { _ in start = nil })
        }
        .frame(height: 48)
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityElement()
        .accessibilityLabel(name).accessibilityValue(label(value))
        .accessibilityAdjustableAction { set(value + ($0 == .increment ? step : -step) * 2) }
    }

    private func set(_ new: Double) {
        let stepped = (new / step).rounded() * step
        let v = min(max(stepped, range.lowerBound), range.upperBound)
        if v != value { value = v }
    }
}
