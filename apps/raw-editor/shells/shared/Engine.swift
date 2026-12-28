import Foundation
import Metal

/// Swift owners for the engine's C handles. The engine locks what its calls share, so a photo can
/// export on one thread while another draws it.
final class Engine: @unchecked Sendable {
    let device: any MTLDevice
    fileprivate let handle: OpaquePointer

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let handle = re_engine_create(Unmanaged.passUnretained(device).toOpaque()) else { return nil }
        self.device = device
        self.handle = handle
    }

    deinit { re_engine_destroy(handle) }
}

struct EngineError: LocalizedError {
    let status: re_status
    var errorDescription: String? {
        switch status {
        case RE_SIDECAR_MALFORMED: "The saved edits can't be read. They were left as they are."
        case RE_SIDECAR_NEWER: "The saved edits are from a newer version. They were left as they are."
        case RE_FILE_ERROR: "The file can't be read or written."
        case RE_UNSUPPORTED_PHOTO: "This isn't a RAW photo the system can decode."
        case RE_GPU_ERROR: "The GPU couldn't finish the work."
        default: "Error \(status.rawValue)."
        }
    }
}

private func check(_ status: re_status) throws {
    if status != RE_OK { throw EngineError(status: status) }
}

final class Photo: @unchecked Sendable {
    let url: URL
    let info: re_photo_info
    private let engine: Engine
    private let handle: OpaquePointer

    init(_ url: URL, engine: Engine) throws {
        var handle: OpaquePointer?
        try check(re_photo_open(engine.handle, url.path, 2560, &handle))
        self.url = url
        self.engine = engine
        self.handle = handle!
        info = re_photo_get_info(handle)
    }

    deinit { re_photo_close(handle) }

    private var sidecar: String {
        var path = [CChar](repeating: 0, count: 4096)
        re_sidecar_path(url.path, &path, UInt32(path.count))
        return path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    func loadEdits() throws -> re_edits {
        var edits = re_edits()
        let status = re_sidecar_load(sidecar, &edits)
        if status != RE_SIDECAR_MISSING { try check(status) }
        return edits
    }

    func save(_ edits: re_edits) throws {
        var edits = edits
        try check(re_sidecar_save(sidecar, &edits))
    }

    func exportJPEG(_ edits: re_edits, to url: URL) throws {
        var edits = edits
        try check(re_photo_export_jpeg(handle, &edits, url.path, 0.9))
    }

    /// `histogram` runs on another thread once the GPU is done.
    func render(_ edits: re_edits, commands: any MTLCommandBuffer, texture: any MTLTexture,
                histogram: @escaping @Sendable (re_histogram) -> Void) throws {
        var edits = edits
        let context = Unmanaged.passRetained(Callback(histogram))
        let status = re_photo_render(
            handle, &edits, RE_OUTPUT_DISPLAY_P3,
            Unmanaged.passUnretained(commands).toOpaque(), Unmanaged.passUnretained(texture).toOpaque(),
            { context, histogram in
                Unmanaged<Callback>.fromOpaque(context!).takeRetainedValue().run(histogram!.pointee)
            }, context.toOpaque())
        if status != RE_OK { context.release() }
        try check(status)
    }
}

private final class Callback {
    let run: @Sendable (re_histogram) -> Void
    init(_ run: @escaping @Sendable (re_histogram) -> Void) { self.run = run }
}
