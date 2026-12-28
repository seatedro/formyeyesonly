import SwiftUI
import UniformTypeIdentifiers

struct Controls: View {
    @Bindable var editor: Editor

    private var temperature: Binding<Float> {
        balance(\.temperature, shot: editor.photo?.info.shot_temperature ?? 5500)
    }
    private var tint: Binding<Float> {
        balance(\.tint, shot: editor.photo?.info.shot_tint ?? 0)
    }

    /// Shows the camera's white balance until either slider moves, then keeps both.
    private func balance(_ field: WritableKeyPath<re_edits, Float>, shot: Float) -> Binding<Float> {
        Binding {
            editor.edits.custom_white_balance == 1 ? editor.edits[keyPath: field] : shot
        } set: { value in
            var edits = editor.edits
            if edits.custom_white_balance == 0, let info = editor.photo?.info {
                edits.temperature = info.shot_temperature
                edits.tint = info.shot_tint
                edits.custom_white_balance = 1
            }
            edits[keyPath: field] = value
            editor.edits = edits
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            Histogram(bins: editor.bins).frame(height: 70)
            row("Exposure", $editor.edits.exposure, -5...5, digits: 2)
            row("Contrast", $editor.edits.contrast, -100...100)
            row("Highlights", $editor.edits.highlights, -100...100)
            row("Shadows", $editor.edits.shadows, -100...100)
            row("Temperature", temperature, 2000...15000)
            row("Tint", tint, -150...150)
            row("Saturation", $editor.edits.saturation, -100...100)
            HStack {
                Button("Reset") { editor.edits = re_edits(); editor.changed() }
                Button("Export JPEG") { Task { await editor.export() } }
            }
        }
        .disabled(editor.photo == nil)
    }

    private func row(_ name: String, _ value: Binding<Float>, _ range: ClosedRange<Float>, digits: Int = 0) -> some View {
        let saved = Binding { value.wrappedValue } set: { value.wrappedValue = $0; editor.changed() }
        return HStack {
            Text(name).frame(width: 92, alignment: .leading)
            Slider(value: saved, in: range).accessibilityLabel(name)
            Text(value.wrappedValue, format: .number.precision(.fractionLength(digits)).grouping(.never))
                .monospacedDigit().frame(width: 48, alignment: .trailing)
        }
        .font(.callout)
    }
}

struct Histogram: View {
    let bins: [[Float]]

    var body: some View {
        Canvas { context, size in
            for (channel, colour) in zip(bins, [Color.red, .green, .blue, .white]) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (i, bin) in channel.enumerated() {
                    path.addLine(to: CGPoint(x: size.width * CGFloat(i) / 255, y: size.height * CGFloat(1 - bin)))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                context.fill(path, with: .color(colour.opacity(0.4)))
            }
        }
        .background(.black)
    }
}

extension View {
    func opensPhotos(_ shown: Binding<Bool>, editor: Editor) -> some View {
        fileImporter(isPresented: shown, allowedContentTypes: [.rawImage]) { result in
            guard case .success(let url) = result else { return }
            // Held for the life of the app: the photo is read again for every export.
            _ = url.startAccessingSecurityScopedResource()
            Task { await editor.open(url) }
        }
        .task { await editor.runLaunchArguments() }
    }
}
