@preconcurrency import AppKit
import ImageIO
import Metal
import UniformTypeIdentifiers

struct Native {
    func pick() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.epub]
        panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls : []
    }

    func define(_ text: String) {
        guard !text.isEmpty, let window = NSApp.keyWindow, let view = window.contentView else { return }
        view.showDefinition(for: NSAttributedString(string: text), at: view.convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func link(_ text: String) {
        guard let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
        let alert = NSAlert()
        alert.messageText = "Open this link in your browser?"
        alert.informativeText = text
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
    }

    func edit(_ text: String) -> String? {
        let alert = NSAlert()
        alert.messageText = "Note"
        let box = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 170))
        box.hasVerticalScroller = true
        box.borderType = .bezelBorder
        let editor = NSTextView(frame: box.contentView.bounds)
        editor.isRichText = false
        editor.font = .systemFont(ofSize: 15)
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.string = text
        box.documentView = editor
        alert.accessoryView = box
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = editor
        return alert.runModal() == .alertFirstButtonReturn ? editor.string : nil
    }
}

func thumbnail(_ data: Data, edge: Int) -> CGImage? {
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: edge,
                   kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
    guard let image = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(image, 0, options)
}

func jpeg(_ data: Data) -> Data? {
    guard let image = thumbnail(data, edge: 1200) else { return nil }
    let bytes = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
    return CGImageDestinationFinalize(dest) ? bytes as Data : nil
}

func width(_ data: Data?) -> Int {
    guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return 0 }
    return (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? Int ?? 0
}

final class Canvas {
    private let device = MTLCreateSystemDefaultDevice()
    private var textures: [UInt32: MTLTexture] = [:]
    private let images = NSCache<NSString, NSImage>()

    init() { images.countLimit = 100 }

    func draw(_ slot: UInt32, params: UnsafeBufferPointer<Float>, desk: Desk) -> UInt64 {
        guard params.count == 4, let device else { return 0 }
        let w = CGFloat(params[0]), h = CGFloat(params[1])
        let scale = min(CGFloat(params[2]), 8192 / max(w, h))
        let x = Int(ceil(w * scale)), y = Int(ceil(h * scale))
        let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard x > 0, y > 0, let c = CGContext(data: nil, width: x, height: y, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: format) else { return 0 }
        c.translateBy(x: 0, y: CGFloat(y))
        c.scaleBy(x: scale, y: -scale)
        if slot == 1 {
            guard let reader = desk.reader, book_reader_draw(reader.handle, 0, c) == 1 else { return 0 }
        } else {
            let i = Int(params[3])
            guard desk.cards.indices.contains(i) else { return 0 }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
            let ids = desk.cards[i].covers
            let ratio = 1 - CGFloat(ids.count - 1) * 0.06
            for (j, id) in ids.enumerated().reversed() {
                guard let book = desk.store.items.first(where: { $0.id == id }) else { continue }
                let step = CGFloat(j) * 0.06
                let rect = CGRect(x: w * step, y: h * (1 - ratio - step), width: w * ratio, height: h * ratio)
                cover(book, in: rect, store: desk.store)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: x, height: y, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: desc), let bytes = c.data else { return 0 }
        t.replace(region: MTLRegionMake2D(0, 0, x, y), mipmapLevel: 0, withBytes: bytes, bytesPerRow: c.bytesPerRow)
        textures[slot] = t
        return UInt64(UInt(bitPattern: Unmanaged.passUnretained(t as AnyObject).toOpaque()))
    }

    func invalidate() { images.removeAllObjects() }

    private func cover(_ book: LibraryItem, in rect: CGRect, store: Store) {
        let file = store.path(book.id, book.shown?.cover == true ? "cover-found.jpg" : "cover.jpg")
        let key = file.path as NSString
        if images.object(forKey: key) == nil, let data = try? Data(contentsOf: file), let cg = thumbnail(data, edge: 700) {
            images.setObject(NSImage(cgImage: cg, size: .zero), forKey: key)
        }
        if let image = images.object(forKey: key) {
            let size = image.size
            let scale = max(rect.width / size.width, rect.height / size.height)
            let crop = NSRect(x: (size.width - rect.width / scale) / 2, y: (size.height - rect.height / scale) / 2,
                              width: rect.width / scale, height: rect.height / scale)
            image.draw(in: rect, from: crop, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            NSColor(calibratedRed: 0.88, green: 0.82, blue: 0.71, alpha: 1).setFill()
            NSBezierPath(rect: rect).fill()
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let font = NSFont(name: "Iowan Old Style", size: rect.width / 9) ?? .systemFont(ofSize: rect.width / 9)
            (book.shortTitle as NSString).draw(in: rect.insetBy(dx: rect.width * 0.1, dy: rect.height * 0.2),
                withAttributes: [.font: font, .paragraphStyle: style, .foregroundColor: NSColor.black])
        }
        NSColor.black.withAlphaComponent(0.16).setStroke()
        NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
}
