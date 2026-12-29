import SwiftUI

struct SyncSheet: View {
    let controller: SyncController
    let run: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Sync with iCloud", isOn: Binding {
                        controller.enabled || (controller.running && !controller.failed)
                    } set: { on in
                        if on { run(true) } else { controller.disconnect() }
                    })
                } footer: {
                    Text(SyncController.explanation)
                }
                if !controller.enabled && !controller.running {
                    Section {
                        Button("Test iCloud with Random Code") { controller.testDelivery() }
                        if !controller.testStatus.isEmpty { Text(controller.testStatus) }
                    } footer: {
                        Text("Sends only a six-digit test code. Your library stays on this device.")
                    }
                }
                if controller.enabled || controller.failed || controller.running {
                    Section {
                        Label(controller.status, systemImage: controller.failed ? "exclamationmark.icloud" : "icloud")
                        if controller.enabled {
                            Button("Sync Now") { run(false) }
                            Button("Download All Books") { controller.queue(); run(false) }
                        }
                    }
                }
            }
            .disabled(controller.running || controller.testing)
            .scrollContentBackground(.hidden)
            .background(Color("Shelf"))
            .navigationTitle("Library Sync")
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

func removalMessage(_ item: LibraryItem, sync: Bool) -> String {
    sync ? "Remove only the download, or remove “\(item.title)” from every synced library on the next sync. iCloud keeps a recovery copy." :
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
