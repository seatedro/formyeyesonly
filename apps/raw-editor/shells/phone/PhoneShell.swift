import SwiftUI

@main
struct PhoneShell: App {
    @State private var editor = Editor()
    @State private var opening = false
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            VStack {
                PhotoView(editor: editor, edits: editor.edits, photo: editor.photo)
                Text(editor.message).font(.caption)
                Controls(editor: editor)
                Button("Open...") { opening = true }
            }
            .padding(.horizontal)
            .opensPhotos($opening, editor: editor)
            .onChange(of: phase) { if phase != .active { editor.saveNow() } }
        }
    }
}
