import SwiftUI
import UniformTypeIdentifiers

struct SyncSheet: View {
    let controller: SyncController
    let run: (URL?) -> Void
    @State private var choosing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(controller.status, systemImage: controller.failed ? "exclamationmark.icloud" : "icloud")
                    if controller.enabled {
                        Button("Sync Now") { run(nil) }
                        Button("Download All Books") { controller.queue(); run(nil) }
                    }
                } footer: {
                    Text(controller.enabled ? "Changes are saved here first. Sync runs while Shiori is open. New reading positions appear when you return to the library." : SyncController.explanation)
                }
                Section {
                    if controller.enabled {
                        Button("Stop Syncing", role: .destructive) { controller.disconnect() }
                    } else {
                        Button("Choose Folder and Start Syncing") { choosing = true }
                    }
                } footer: {
                    if controller.enabled { Text("Stopping leaves the folder and your downloaded books intact.") }
                }
            }
            .disabled(controller.running)
            .scrollContentBackground(.hidden)
            .background(Color("Shelf"))
            .navigationTitle("Library Sync")
            .toolbar { Button("Done") { dismiss() } }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { run(url) }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

func removalMessage(_ item: LibraryItem, sync: Bool) -> String {
    sync ? "Remove only the download, or remove “\(item.title)” from every synced library on the next sync. Copies in the folder are retained for recovery." :
        "“\(item.title)”, your place and your highlights will be deleted from this iPhone."
}

struct RemovalActions: View {
    @Environment(Library.self) private var library
    @Environment(Bookshelves.self) private var shelves
    let item: LibraryItem
    let run: () -> Void

    var body: some View {
        if library.sync.enabled {
            Button("Remove Download") { library.sync.queue(item.id); run() }
            Button("Remove from All Libraries", role: .destructive) {
                library.sync.queue(item.id, everywhere: true)
                run()
            }
        } else {
            Button("Remove Book", role: .destructive) {
                library.remove(item)
                shelves.forget(item.id)
            }
        }
    }
}
