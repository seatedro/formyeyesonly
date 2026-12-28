import SwiftUI

@main
struct ShioriApp: App {
    @State private var library = Library()
    @State private var settings = SettingsStore()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(library)
                .environment(settings)
                .task {
                    await library.addSamples()
                    library.watchNetwork()
                }
                .onOpenURL { url in Task { await library.add([url]) } }
        }
    }
}
