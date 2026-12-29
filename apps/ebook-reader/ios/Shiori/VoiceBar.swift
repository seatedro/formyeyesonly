import SwiftUI
import UniformTypeIdentifiers

struct VoiceBar: View {
    let model: ReaderModel
    @Bindable var voice: Narration
    @Binding var controls: Bool
    @State private var choosing = false
    @State private var details = false
    @State private var removing = false
    @State private var preview: Double?

    var body: some View {
        VStack {
            Spacer()
            if voice.open && !controls {
                HStack(spacing: 0) {
                    if let recording = voice.recording {
                        play
                        if !voice.following && voice.playing && voice.matched {
                            Button("Back to the voice") { voice.rejoin() }
                                .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity)
                        } else {
                            Button { details = true } label: {
                                HStack(spacing: 10) {
                                    Text(title(recording)).font(.system(.subheadline, design: .serif, weight: .medium)).lineLimit(1)
                                    Spacer(minLength: 0)
                                    Text("−" + clock(voice.duration - voice.elapsed)).font(.caption.monospacedDigit()).opacity(0.65)
                                }
                                .frame(height: 44).contentShape(.rect)
                            }.accessibilityHint("Audiobook controls")
                        }
                        BarButton(name: "Audiobook options", symbol: "ellipsis") { details = true }
                    } else {
                        if voice.copying {
                            ProgressView().padding(.horizontal)
                            Text("Copying audio…").font(.subheadline)
                        } else {
                            Button { choosing = true } label: {
                                Label("Add audiobook", systemImage: "headphones").font(.subheadline.weight(.medium)).padding(.horizontal, 14).frame(height: 44)
                            }
                        }
                        Spacer()
                        BarButton(name: "Close", symbol: "xmark") { voice.open = false }
                    }
                }
                .buttonStyle(Pressed()).padding(.horizontal, 6).frame(height: 48)
                .floating(in: .capsule).padding(.horizontal, 16)
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.audio] + ["m4b", "m4a", "mp3"].compactMap { UTType(filenameExtension: $0) }, allowsMultipleSelection: true) {
            do { voice.attach(try $0.get()) } catch { voice.message = error.localizedDescription }
        }
        .onChange(of: voice.copying) { wasCopying, copying in
            if wasCopying && !copying && voice.recording != nil && voice.open { details = true }
        }
        .alert("Audiobook", isPresented: Binding { voice.message != nil } set: { if !$0 { voice.message = nil } }) {
            Button("OK") { voice.message = nil }
        } message: { Text(voice.message ?? "") }
        .sheet(isPresented: $details) {
            if let recording = voice.recording { panel(recording) }
        }
    }

    private var play: some View {
        BarButton(name: voice.playing ? "Pause" : "Play", symbol: voice.playing ? "pause.fill" : "play.fill") { voice.toggle() }
    }

    private func title(_ recording: Recording) -> String {
        if voice.matched && voice.following && voice.passage != nil { return model.chapterTitle }
        if voice.playing && !voice.matched { return voice.preparing ? "Preparing audio…" : "Audio only" }
        return String(recording.files[recording.track].drop(while: { $0 != "-" }).dropFirst())
    }

    private func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    private func panel(_ recording: Recording) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    Text(model.item.shortTitle).font(.system(.title2, design: .serif, weight: .medium)).lineLimit(2)
                    Spacer()
                    Menu {
                        Toggle("Sentence only", isOn: Binding { recording.sentencesOnly } set: { voice.sentences($0) })
                        Button("Hide player", systemImage: "chevron.down") { details = false; voice.open = false }
                        Button("Remove audiobook", systemImage: "trash", role: .destructive) { removing = true }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                }
                VStack(spacing: 2) {
                    Text(title(recording)).font(.subheadline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Slider(value: Binding { preview ?? voice.elapsed } set: { preview = $0 }, in: 0...max(1, voice.duration)) { editing in
                        if !editing, let preview { voice.seek(track: recording.track, seconds: preview, play: voice.playing); self.preview = nil }
                    }
                    HStack {
                        Text(clock(preview ?? voice.elapsed))
                        Spacer()
                        Text("−" + clock(voice.duration - (preview ?? voice.elapsed)))
                    }.font(.caption.monospacedDigit()).opacity(0.65)
                }
                HStack(spacing: 8) {
                    Menu {
                        ForEach([Float(0.75), 1, 1.25, 1.5, 1.75, 2], id: \.self) { rate in
                            Button("\(rate.formatted())×") { voice.speed(rate) }
                        }
                    } label: { Text("\(recording.speed.formatted())×").font(.subheadline.weight(.medium)).frame(width: 54, height: 44) }
                    Spacer()
                    BarButton(name: "Back 15 seconds", symbol: "gobackward.15") { voice.seek(track: recording.track, seconds: voice.elapsed - 15, play: voice.playing) }
                    play.floating(in: .circle)
                    BarButton(name: "Forward 15 seconds", symbol: "goforward.15") { voice.seek(track: recording.track, seconds: voice.elapsed + 15, play: voice.playing) }
                    Spacer()
                    Menu {
                        ForEach(recording.files.indices, id: \.self) { i in
                            Button(recording.files[i]) { voice.seek(track: i, seconds: 0, play: voice.playing) }
                        }
                    } label: { Image(systemName: "list.bullet").frame(width: 54, height: 44) }.accessibilityLabel("Tracks")
                }
                Divider()
                HStack {
                    if voice.preparing { ProgressView() }
                    Text(voice.status).font(.subheadline).opacity(0.75).frame(maxWidth: .infinity, alignment: .leading)
                    if !voice.preparing && !voice.matched { Button("Retry") { voice.prepare() }.font(.subheadline.weight(.medium)) }
                }
                Button("Return to reading") { voice.pause(); voice.open = false; details = false }
                    .font(.subheadline.weight(.medium)).padding(.vertical, 10)
            }.padding(26)
        }
        .confirmationDialog("Remove the audio and its timings from this iPhone?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove audiobook", role: .destructive) { details = false; voice.remove() }
        }
        .presentationDragIndicator(.visible).presentationDetents([.height(405), .large])
        .presentationBackground(Color(argb: model.palette.background))
        .foregroundStyle(Color(argb: model.palette.text))
    }
}
