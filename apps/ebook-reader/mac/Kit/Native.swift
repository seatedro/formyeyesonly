@preconcurrency import AppKit
import ImageIO
import Metal
import UniformTypeIdentifiers

final class CloudSwitch: NSSwitch {
    @objc func changed() { NSApp.stopModal(withCode: .OK) }
}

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
                cover(book, in: rect, depth: j, store: desk.store)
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

    private func cover(_ book: LibraryItem, in rect: CGRect, depth: Int, store: Store) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).addClip()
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
            cloth(book, in: rect)
        }
        // The rounded fold beside the spine.
        NSGradient(colorsAndLocations: (NSColor(white: 1, alpha: 0.18), 0), (NSColor(white: 0, alpha: 0.14), 0.025),
                   (NSColor(white: 0, alpha: 0), 0.06), (NSColor(white: 0, alpha: 0), 1))?.draw(in: rect, angle: 0)
        NSColor.black.withAlphaComponent(0.05 * CGFloat(depth)).setFill()
        rect.fill(using: .sourceOver)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.14).setStroke()
        NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: 3, yRadius: 3).stroke()
    }

    /// Plain cloth with the title set on it, as on the iPhone. The same title always gets the same cloth.
    private func cloth(_ book: LibraryItem, in rect: CGRect) {
        let cloths: [UInt32] = [0x3b4a54, 0x5b3a37, 0x3f4f41, 0x6a5a3e, 0x46405a, 0x2f3336]
        let title = book.shortTitle, unit = rect.width / 100
        let rgb = cloths[title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % cloths.count]
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1).setFill()
        rect.fill()
        let thread = NSColor(srgbRed: 0.949, green: 0.937, blue: 0.91, alpha: 1)
        func write(_ text: String, _ font: NSFont, _ alpha: CGFloat, _ box: CGRect, atBottom: Bool = false) {
            let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: thread.withAlphaComponent(alpha)])
            var box = box
            if atBottom {
                let used = min(ceil(string.boundingRect(with: box.size, options: .usesLineFragmentOrigin).height), box.height)
                box.origin.y = box.maxY - used
                box.size.height = used
            }
            string.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        let inside = CGRect(x: rect.minX + 13 * unit, y: rect.minY + 14 * unit, width: rect.width - 33 * unit, height: rect.height - 26 * unit)
        func face(_ size: CGFloat) -> NSFont {
            let plain = NSFont.systemFont(ofSize: size, weight: .medium)
            return plain.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
        }
        // Smaller when needed, so that no word is broken across lines.
        let size = (title.count > 40 ? 9.5 : 13) * unit
        let longest = title.split(whereSeparator: \.isWhitespace).map { NSAttributedString(string: String($0), attributes: [.font: face(size)]).size().width }.max() ?? 0
        let serif = face(size * min(1, max(0.55, inside.width * 0.98 / max(longest, 1))))
        write(title, serif, 1, CGRect(x: inside.minX, y: inside.minY, width: inside.width, height: inside.height * 0.72))
        write(book.byline, .systemFont(ofSize: 6.5 * unit, weight: .medium), 0.75,
              CGRect(x: inside.minX, y: inside.maxY - 20 * unit, width: inside.width, height: 20 * unit), atBottom: true)
        thread.withAlphaComponent(0.22).setStroke()
        let line = NSBezierPath(rect: rect.insetBy(dx: 5 * unit, dy: 5 * unit))
        line.lineWidth = 0.5
        line.stroke()
        let left = rect.maxX - 16 * unit, wide = 7 * unit, low = rect.minY + 20 * unit
        let ribbon = NSBezierPath()
        ribbon.move(to: CGPoint(x: left, y: rect.minY))
        for p in [CGPoint(x: left + wide, y: rect.minY), CGPoint(x: left + wide, y: low), CGPoint(x: left + wide / 2, y: low - wide * 0.42), CGPoint(x: left, y: low)] { ribbon.line(to: p) }
        thread.withAlphaComponent(0.8).setFill()
        ribbon.fill()
    }
}
