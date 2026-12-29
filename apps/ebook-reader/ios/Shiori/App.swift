import SwiftUI

@main
struct ShioriApp: App {
    @State private var library = Library()
    @State private var shelves = Bookshelves()
    @State private var settings = SettingsStore()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(library)
                .environment(shelves)
                .environment(settings)
                .task {
                    await library.addSamples()
                    library.watchNetwork()
                }
                .onOpenURL { url in Task { await library.add([url]) } }
        }
    }
}
