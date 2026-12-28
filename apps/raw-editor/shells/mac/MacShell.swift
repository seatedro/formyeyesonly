import SwiftUI

@main
struct MacShell: App {
    @State private var editor = Editor()
    @State private var opening = false

    var body: some Scene {
        Window("RAW engine test", id: "main") {
            HStack(spacing: 0) {
                PhotoView(editor: editor, edits: editor.edits, photo: editor.photo)
                    .frame(minWidth: 480, minHeight: 360)
                VStack {
                    Button("Open...") { opening = true }
                    Controls(editor: editor)
                    Text(editor.message).font(.caption)
                    Spacer()
                }
                .padding()
                .frame(width: 320)
            }
            .opensPhotos($opening, editor: editor)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                editor.saveNow()
            }
        }
        .defaultSize(width: 1100, height: 640)
    }
}
