@preconcurrency import Metal
import Observation
import SwiftUI
import os

/// Everything the grid shows about one photo.
@MainActor @Observable final class Tile: Identifiable {
    let id: UInt32
    let name: String
    var image: CGImage?
    var rating = 0
    var rejected = false
    var selected = false
    var edited = false
    var failed = false
    @ObservationIgnored var stamp: UInt64 = .max
    @ObservationIgnored var drawnStamp: UInt64 = .max
    @ObservationIgnored var ready: re_ready = RE_READY_NOTHING

    init(id: UInt32, name: String) {
        self.id = id
        self.name = name
    }
}

struct Histogram: Equatable {
    var luma: [Float] = [], red: [Float] = [], green: [Float] = [], blue: [Float] = []
}

struct ExportedFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// The open folder. The shared core decides what every action does; this passes it on, keeps the engine
/// fed, and holds what SwiftUI draws.
@MainActor @Observable final class Library {
    static let shared = Library()

    private(set) var tiles: [Tile] = []
    private(set) var shown: [UInt32] = []
    private(set) var summary = rawcore_Summary()
    private(set) var folderName: String?
    private(set) var presets: [String] = []
    private(set) var state = rawcore_PhotoState()
    /// Goes up when the open photo must be drawn again.
    private(set) var redraws = 0
    fileprivate(set) var histogram = Histogram()
    private(set) var exporting = false
    private(set) var exportsDone = 0
    private(set) var exportsTotal = 0
    var exported: ExportedFiles?
    var message: String?
    var tilePixels = CGSize(width: 390, height: 390)

    @ObservationIgnored let engine: OpaquePointer?
    @ObservationIgnored let store: OpaquePointer?
    @ObservationIgnored let device = MTLCreateSystemDefaultDevice()
    @ObservationIgnored let queue: MTLCommandQueue?
    @ObservationIgnored private var handle: UInt64 = 0
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var visible: Set<UInt32> = []
    @ObservationIgnored private var exportURLs: [URL] = []
    @ObservationIgnored private var saving = false
    @ObservationIgnored private var holding = false
    /// Raised by the engine's threads, and lowered when the news is read.
    nonisolated static let news = OSAllocatedUnfairLock(initialState: false)

    private init() {
        queue = device?.makeCommandQueue()
        engine = device.flatMap { re_engine_create(Unmanaged.passUnretained($0).toOpaque()) }
        guard let engine else { store = nil; return }
        let cache = URL.cachesDirectory.appending(path: "thumbnails")
        store = cache.withUnsafeFileSystemRepresentation { path in
            var options = re_store_options()
            options.cache_folder = path
            options.cache_bytes = 512 << 20
            options.preview_edge = 2622
            // Half floats take 8 bytes a pixel, so a larger one could use up a phone's memory.
            options.detail_edge = 6048
            options.thumbs = 160
            options.workers = 2
            options.fill_cache = false
            options.changed = { _ in
                let first = Library.news.withLock { raised in defer { raised = true }; return !raised }
                if first { DispatchQueue.main.async { Library.shared.takeNews() } }
            }
            return re_store_create(engine, &options)
        }
    }

    var works: Bool { store != nil }
    var open: UInt32? { summary.open < 0 ? nil : UInt32(summary.open) }

    // MARK: Folders

    private static let bookmarkKey = "folder"
    private static var support: URL { URL.applicationSupportDirectory }

    /// Opens the folder from last time, if it can still be reached.
    func openLast() {
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "open-folder") { return openFolder(URL(filePath: path), remember: false) }
        #endif
        guard folder == nil, let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale) else { return }
        openFolder(url, remember: stale)
    }

    func openFolder(_ url: URL, remember: Bool = true) {
        let access = url.startAccessingSecurityScopedResource()
        let apart = Self.support.appending(path: "sidecars").path, presets = Self.support.appending(path: "presets").path
        saveEverything()
        let opened = bytes(url.path) { a, an in bytes(apart) { b, bn in bytes(presets) { c, cn in rawcore_library_open(a, an, b, bn, c, cn) } } }
        guard opened != 0 else {
            if access { url.stopAccessingSecurityScopedResource() }
            message = "Couldn't open \(url.lastPathComponent). Choose the folder again."
            return
        }
        if handle != 0 { rawcore_library_close(handle) }
        folder?.stopAccessingSecurityScopedResource()
        handle = opened
        folder = url
        folderName = url.lastPathComponent
        visible = []
        histogram = Histogram()
        re_store_clear(store)
        act(.SelectNone)
        tiles = (0..<summary.photos).map { i in
            let name = text { rawcore_library_name(handle, i, $0, $1) }
            url.appending(path: name).withUnsafeFileSystemRepresentation { re_store_add(store, i, $0) }
            return Tile(id: i, name: name)
        }
        refresh()
        if remember, let bookmark = try? url.bookmarkData() { UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey) }
    }

    // MARK: Actions

    enum Act: UInt32 {
        case Open, Toggle, SelectAll, Step, Rate, Reject, Undo, Redo, Copy, Paste, Reset, ResetField, Turn, Ratio, FlipRatio, ResetCrop, ResetCurve
        case RemovePoint, ApplyPreset, Hold, DragField, DragAngle, Settle, LetGo, FilterStars, FilterFlag, Retry, SelectNone
    }

    /// `many` changes every selected photo instead of the open one.
    func act(_ action: Act, many: Bool = false, _ n: Int = 0, _ x: Float = 0) {
        guard handle != 0 else { return }
        if [.Paste, .ApplyPreset].contains(action) { readMissingShots(many: many) }
        if action == .Hold { holding = true }
        if action == .Settle || action == .LetGo { holding = false }
        rawcore_library_act(handle, rawcore_Action(action.rawValue), many ? 1 : 0, Int32(n), x)
        refresh()
    }

    func openPhoto(_ photo: UInt32) {
        act(.Open, Int(photo))
        rawcore_library_reread(handle, photo)
        refresh()
        wantPreviews()
    }

    /// Opens the next photo, or the one before. Returns false at the ends.
    func step(_ by: Int) -> Bool {
        let next = rawcore_library_neighbour(handle, Int32(by))
        guard next >= 0, next != summary.open else { return false }
        openPhoto(UInt32(next))
        return true
    }

    func dragCrop(dx: CGFloat, dy: CGFloat, factor: CGFloat) {
        rawcore_library_drag_crop(handle, Float(dx), Float(dy), Float(factor))
        refresh()
    }

    func pressCurve(x: CGFloat, y: CGFloat) -> UInt32? {
        let point = rawcore_library_press_curve(handle, Float(x), Float(y), 0.09)
        holding = point >= 0
        refresh()
        return point >= 0 ? UInt32(point) : nil
    }

    func moveCurve(_ point: UInt32, x: CGFloat, y: CGFloat) {
        rawcore_library_move_curve(handle, point, Float(x), Float(y))
        refresh()
    }

    func setEdits(_ edits: rawcore_Edits) {
        var edits = edits
        rawcore_library_set_edits(handle, &edits)
        refresh()
    }

    func value(_ field: Field) -> Float { withUnsafePointer(to: state.edits) { e in withUnsafePointer(to: state.shot) { rawcore_field_value(e, field.core, $0) } } }

    func savePreset(_ name: String, groups: UInt32) {
        let saved = bytes(name) { rawcore_preset_save(handle, $0, $1, groups) }
        message = saved == 1 ? "Saved \(name)" : "The preset couldn't be saved."
        refresh()
    }

    func deletePreset(_ index: Int) {
        if rawcore_preset_delete(handle, UInt32(index)) == 0 { message = "The preset couldn't be deleted." }
        refresh()
    }

    /// Edits depend on what the camera recorded, which the engine may not have come to yet.
    private func readMissingShots(many: Bool) {
        guard let folder else { return }
        for tile in tiles where many ? tile.selected : Int32(tile.id) == summary.open {
            var now = rawcore_PhotoState()
            guard rawcore_library_photo(handle, tile.id, &now) == 1, now.shot_known == 0 else { continue }
            var shot = re_shot()
            let status = folder.appending(path: tile.name).withUnsafeFileSystemRepresentation { re_read_shot($0, &shot) }
            guard status == RE_OK else { continue }
            var known = phone_shot(shot)
            rawcore_library_set_shot(handle, tile.id, &known)
        }
    }

    // MARK: Keeping up

    /// Copies what the core says into what SwiftUI watches, and draws what changed.
    private func refresh() {
        guard handle != 0 else { return }
        var now = rawcore_Summary()
        rawcore_library_summary(handle, &now)
        let lostMore = now.stuck > summary.stuck
        summary = now
        var list = [UInt32](repeating: 0, count: Int(now.shown))
        _ = list.withUnsafeMutableBufferPointer { rawcore_library_shown(handle, $0.baseAddress, $0.count) }
        if list != shown { shown = list }
        for tile in tiles {
            var p = rawcore_PhotoState()
            guard rawcore_library_photo(handle, tile.id, &p) == 1 else { continue }
            if tile.rating != Int(p.rating) { tile.rating = Int(p.rating) }
            if tile.rejected != (p.rejected != 0) { tile.rejected = p.rejected != 0 }
            if tile.selected != (p.selected != 0) { tile.selected = p.selected != 0 }
            if tile.stamp != p.stamp {
                tile.stamp = p.stamp
                let edited = rawcore_is_edited(&p.edits) != 0
                if tile.edited != edited { tile.edited = edited }
                draw(tile)
            }
            if Int32(tile.id) == now.open {
                if state.stamp != p.stamp { redraws += 1 }
                state = p
            }
        }
        let names = (0..<now.presets).map { i in text { rawcore_preset_name(handle, i, $0, $1) } }
        if names != presets { presets = names }
        if lostMore { message = "Some edits couldn't be saved. The folder may be full or no longer there." }
        saveSoon()
    }

    private func saveSoon() {
        guard summary.unsaved != 0, !holding, !saving else { return }
        saving = true
        DispatchQueue.main.async { [self] in
            saving = false
            guard handle != 0, !holding else { return }
            _ = rawcore_library_save(handle, 8)
            refresh()
        }
    }

    /// For when the app is about to stop.
    func saveEverything() {
        guard handle != 0 else { return }
        holding = false
        rawcore_library_act(handle, rawcore_Action(Act.Settle.rawValue), 0, 0, 0)
        _ = rawcore_library_save(handle, .max)
    }

    func trim() { re_store_trim(store) }

    private func takeNews() {
        Library.news.withLock { $0 = false }
        var changed = [UInt32](repeating: 0, count: 256)
        var count = 0
        repeat {
            count = re_store_take_changes(store, &changed, changed.count)
            for photo in changed.prefix(count) where Int(photo) < tiles.count {
                let tile = tiles[Int(photo)]
                tile.ready = re_store_ready(store, photo)
                tile.failed = tile.ready == RE_READY_FAILED
                var shot = re_shot()
                if re_store_shot(store, photo, &shot) {
                    var known = phone_shot(shot)
                    rawcore_library_set_shot(handle, photo, &known)
                }
                tile.drawnStamp = .max
                draw(tile)
                if photo == open { redraws += 1 }
            }
        } while count == changed.count
        refresh()
        takeExports()
    }

    // MARK: Drawing

    func appeared(_ photo: UInt32) { visible.insert(photo); wantThumbs(); if Int(photo) < tiles.count { draw(tiles[Int(photo)]) } }
    func disappeared(_ photo: UInt32) { visible.remove(photo); wantThumbs() }

    @ObservationIgnored private var wanting = false
    private func wantThumbs() {
        guard !wanting else { return }
        wanting = true
        DispatchQueue.main.async { [self] in
            wanting = false
            var list = shown.filter(visible.contains)
            // The next rows too, for scrolling.
            if let last = list.last, let at = shown.firstIndex(of: last) { list += shown[(at + 1)...].prefix(24) }
            re_store_want_thumbs(store, list, list.count)
        }
    }

    func wantPreviews() {
        let near = [0, 1, -1].map { rawcore_library_neighbour(handle, Int32($0)) }
        var list: [UInt32] = []
        for photo in near where photo >= 0 && !list.contains(UInt32(photo)) { list.append(UInt32(photo)) }
        re_store_want_previews(store, list, list.count)
    }

    /// Draws a tile's picture off the screen. Tiles are small, so each one is a texture of its own.
    private func draw(_ tile: Tile) {
        guard visible.contains(tile.id), tile.drawnStamp != tile.stamp, tile.ready != RE_READY_NOTHING, tile.ready != RE_READY_FAILED, let device, let queue else { return }
        var p = rawcore_PhotoState()
        guard rawcore_library_photo(handle, tile.id, &p) == 1 else { return }
        tile.drawnStamp = tile.stamp
        var width: Float = 1, height: Float = 1
        rawcore_picture_size(&p.edits, &p.shot, &width, &height)
        let scale = min(Float(tilePixels.width) / width, Float(tilePixels.height) / height)
        let w = max(Int((width * scale).rounded()), 1), h = max(Int((height * scale).rounded()), 1)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d), let work = queue.makeCommandBuffer() else { return }
        var cell = re_cell(photo: tile.id, x: 0, y: 0, width: Float(w), height: Float(h), develop: phone_solve(p.edits, p.shot))
        let ground: [Float] = [0, 0, 0, 1]
        guard re_store_render_cells(store, &cell, 1, ground, pointer(work), pointer(texture)) == RE_OK else { return }
        let id = tile.id, stamp = tile.stamp, folder = handle
        work.addCompletedHandler { _ in
            let image = picture(of: texture)
            DispatchQueue.main.async {
                let library = Library.shared
                guard library.handle == folder, library.tiles[Int(id)].stamp == stamp else { return }
                library.tiles[Int(id)].image = image
            }
        }
        work.commit()
    }

    // MARK: Exports

    /// Makes JPEGs in a folder of the app's own, to share from there.
    func export(many: Bool, longest: UInt32, quality: Float) {
        guard !exporting else { return }
        readMissingShots(many: many)
        let photos = tiles.filter { many ? $0.selected : Int32($0.id) == summary.open }
        let to = URL.temporaryDirectory.appending(path: "exports/\(UUID().uuidString)")
        guard !photos.isEmpty, (try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)) != nil else { return }
        exportURLs = photos.compactMap { tile in
            var p = rawcore_PhotoState()
            guard rawcore_library_photo(handle, tile.id, &p) == 1 else { return nil }
            // Two photos can differ only in their kind, so each gets a folder of its own.
            let own = to.appending(path: "\(tile.id)")
            try? FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
            let path = bytes(own.path) { f, fn in text { rawcore_library_export_path(handle, tile.id, f, fn, $0, $1) } }
            var develop = phone_solve(p.edits, p.shot)
            re_store_export(store, tile.id, &develop, path, longest, quality)
            return URL(filePath: path)
        }
        exporting = true
        exportsDone = 0
        exportsTotal = exportURLs.count
    }

    func stopExports() {
        re_store_cancel_exports(store)
        exporting = false
        clearExports()
    }

    func clearExports() { try? FileManager.default.removeItem(at: URL.temporaryDirectory.appending(path: "exports")) }

    private func takeExports() {
        guard exporting else { return }
        let e = re_store_exports(store)
        exportsDone = Int(e.done + e.failed)
        guard e.done + e.failed == e.total, e.total > 0 else { return }
        exporting = false
        let made = exportURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if e.failed > 0 { message = "\(e.failed) of \(e.total) couldn't be exported." }
        if !made.isEmpty { exported = ExportedFiles(urls: made) }
    }
}

extension Library {
    /// Counts the photo as drawn. Runs on Metal's thread.
    nonisolated static let histogramReady: re_histogram_ready = { _, h in
        guard let h = h?.pointee else { return }
        func bins(_ counts: UnsafeRawBufferPointer) -> [Float] {
            let all = counts.bindMemory(to: UInt32.self)
            return (0..<64).map { b in Float(all[b * 4] + all[b * 4 + 1] + all[b * 4 + 2] + all[b * 4 + 3]) }
        }
        var made = Histogram(luma: withUnsafeBytes(of: h.luma, bins), red: withUnsafeBytes(of: h.red, bins), green: withUnsafeBytes(of: h.green, bins), blue: withUnsafeBytes(of: h.blue, bins))
        // Clipped ends would flatten everything between them.
        let most = [made.luma, made.red, made.green, made.blue].map { $0[1..<63].max() ?? 1 }.max().map { max($0, 1) } ?? 1
        func height(_ v: Float) -> Float { min((v / most).squareRoot(), 1) }
        made = Histogram(luma: made.luma.map(height), red: made.red.map(height), green: made.green.map(height), blue: made.blue.map(height))
        DispatchQueue.main.async { Library.shared.histogram = made }
    }
}

func pointer(_ object: AnyObject) -> UnsafeMutableRawPointer { Unmanaged.passUnretained(object).toOpaque() }

private func picture(of texture: MTLTexture) -> CGImage? {
    let row = texture.width * 4
    var data = Data(count: row * texture.height)
    data.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: row, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0) }
    guard let provider = CGDataProvider(data: data as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    return CGImage(width: texture.width, height: texture.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
}

private func bytes<T>(_ text: String, _ body: (UnsafePointer<UInt8>?, Int) -> T) -> T {
    let utf8 = Array(text.utf8)
    return utf8.withUnsafeBufferPointer { body($0.baseAddress, $0.count) }
}

private func text(_ fill: (UnsafeMutablePointer<UInt8>?, Int) -> UInt64) -> String {
    var out = [UInt8](repeating: 0, count: 4096)
    let length = out.withUnsafeMutableBufferPointer { fill($0.baseAddress, $0.count) }
    return String(decoding: out.prefix(Int(min(length, 4096))), as: UTF8.self)
}

/// One number a dial changes, in the core's order.
enum Field: UInt32, CaseIterable, Identifiable {
    case exposure, contrast, highlights, shadows, temperature, tint, saturation, angle

    static let adjustments: [Field] = [.exposure, .contrast, .highlights, .shadows, .temperature, .tint, .saturation]

    var id: UInt32 { rawValue }
    var core: rawcore_Field { rawcore_Field(rawValue) }
    var name: String { "\(self)".capitalized }

    var symbol: String {
        switch self {
        case .exposure: "plusminus.circle"
        case .contrast: "circle.lefthalf.filled"
        case .highlights: "sun.max"
        case .shadows: "moon"
        case .temperature: "thermometer.medium"
        case .tint: "drop"
        case .saturation: "paintpalette"
        case .angle: "level"
        }
    }

    /// How far one point of a drag on the dial moves it.
    var perPoint: Float {
        switch self {
        case .exposure: 0.01
        case .temperature: 15
        case .angle: 0.05
        default: 0.4
        }
    }

    var range: ClosedRange<Float> {
        var least: Float = 0, most: Float = 0
        rawcore_field_range(core, &least, &most)
        return least...most
    }

    func show(_ value: Float) -> String {
        switch self {
        case .exposure: signed(value, 2)
        case .temperature: "\(Int(value.rounded())) K"
        case .angle: signed(value, 1) + "°"
        default: signed(value, 0)
        }
    }

    private func signed(_ value: Float, _ places: Int) -> String {
        let text = String(format: "%.\(places)f", abs(value))
        if Float(text) == 0 { return text }
        return (value < 0 ? "−" : "+") + text
    }
}
