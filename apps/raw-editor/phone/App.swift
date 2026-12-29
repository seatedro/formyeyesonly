import SwiftUI

@main struct RawEditorApp: App {
    @Environment(\.scenePhase) private var phase
    private let library = Library.shared

    var body: some Scene {
        WindowGroup {
            Group {
                if library.works { GridScreen() } else { ContentUnavailableView("Can't start", systemImage: "exclamationmark.triangle", description: Text("The RAW engine needs Metal.")) }
            }
            .preferredColorScheme(.dark)
            .tint(.white)
            .task { library.openLast() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in library.trim() }
        }
        .onChange(of: phase) { _, now in
            if now == .background { library.saveEverything(); library.trim() }
        }
    }
}

/// Greys without a hue, so that nothing beside a photo changes how its colours seem.
enum Ink {
    static let raised = Color(white: 0.17)
    static let faint = Color(white: 0.45)
    static let muted = Color(white: 0.62)
}

/// A short notice at the bottom, which goes by itself.
struct Notice: ViewModifier {
    @Bindable var library = Library.shared

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let message = library.message {
                Text(message).font(.subheadline).multilineTextAlignment(.center).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color(white: 0.2), in: .rect(cornerRadius: 12)).padding(.top, 8).padding(.horizontal, 24)
                    .transition(.opacity)
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(3))
                        if library.message == message { withAnimation { library.message = nil } }
                    }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: urls, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
