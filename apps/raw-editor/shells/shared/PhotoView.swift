import MetalKit
import SwiftUI

/// Draws the photo when its edits change.
@MainActor
final class PhotoRenderer: NSObject, MTKViewDelegate {
    private let editor: Editor
    private let queue: (any MTLCommandQueue)?

    init(_ editor: Editor) {
        self.editor = editor
        queue = editor.engine?.device.makeCommandQueue()
    }

    func makeView() -> MTKView {
        let view = MTKView(frame: .zero, device: editor.engine?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        view.delegate = self
        return view
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let photo = editor.photo, let drawable = view.currentDrawable, let commands = queue?.makeCommandBuffer() else { return }
        let editor = editor
        do {
            try photo.render(editor.edits, commands: commands, texture: drawable.texture) { histogram in
                Task { @MainActor in editor.show(histogram) }
            }
        } catch { return }
        if let changed = editor.takeChange() {
            let timing = editor.timing
            // The simulator can't say when a frame was shown, only when the GPU finished it.
            #if targetEnvironment(simulator)
            commands.addCompletedHandler { @Sendable _ in timing.add((CACurrentMediaTime() - changed) * 1000) }
            #else
            drawable.addPresentedHandler { @Sendable shown in
                if shown.presentedTime > 0 { timing.add((shown.presentedTime - changed) * 1000) }
            }
            #endif
        }
        commands.present(drawable)
        commands.commit()
    }
}

#if os(macOS)
struct PhotoView: NSViewRepresentable {
    let editor: Editor
    let edits: re_edits
    let photo: Photo?

    func makeCoordinator() -> PhotoRenderer { PhotoRenderer(editor) }
    func makeNSView(context: Context) -> MTKView { context.coordinator.makeView() }
    func updateNSView(_ view: MTKView, context: Context) { view.needsDisplay = true }
}
#else
struct PhotoView: UIViewRepresentable {
    let editor: Editor
    let edits: re_edits
    let photo: Photo?

    func makeCoordinator() -> PhotoRenderer { PhotoRenderer(editor) }
    func makeUIView(context: Context) -> MTKView { context.coordinator.makeView() }
    func updateUIView(_ view: MTKView, context: Context) { view.setNeedsDisplay() }
}
#endif
