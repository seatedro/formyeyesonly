import SwiftUI

/// The open photo, drawn by the engine. Pinch to zoom, drag to look around or to the next photo, hold to
/// see it before its edits. While cropping, the same fingers move and size the crop.
struct PhotoView: UIViewRepresentable {
    var cropping: Bool
    var redraws: Int
    var photo: UInt32?

    func makeUIView(context: Context) -> PhotoSurface { PhotoSurface(frame: .zero) }

    func updateUIView(_ view: PhotoSurface, context: Context) {
        view.show(photo: photo, cropping: cropping)
        view.needsDrawing = true
    }

    static func dismantleUIView(_ view: PhotoSurface, coordinator: ()) { view.stop() }
}

final class PhotoSurface: UIView, UIGestureRecognizerDelegate {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metal: CAMetalLayer { layer as! CAMetalLayer }
    private let library = Library.shared
    private var link: CADisplayLink?
    private var photo: UInt32?
    private var cropping = false
    /// How much larger than fitted, and the part of the picture in the middle.
    private var zoom: CGFloat = 1
    private var middle = CGPoint(x: 0.5, y: 0.5)
    /// How far the photo is pushed aside on the way to another one.
    private var push: CGFloat = 0
    private var before = false
    private var from: (zoom: CGFloat, middle: CGPoint) = (1, .zero)
    private var crop = (dx: CGFloat(0), dy: CGFloat(0), factor: CGFloat(1))
    private var fingers = 0
    private var detail: UInt32?
    var needsDrawing = true { didSet { if needsDrawing { link?.isPaused = false } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        metal.device = library.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.isOpaque = true
        accessibilityIdentifier = "photo"
        isAccessibilityElement = true
        accessibilityLabel = "Photo"
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        twice.numberOfTapsRequired = 2
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.25
        for g in [pan, pinch, twice, hold] { g.delegate = self; addGestureRecognizer(g) }
    }

    required init?(coder: NSCoder) { fatalError("made in code") }

    /// The display link holds on to the view until then.
    func stop() {
        link?.invalidate()
        link = nil
        wantDetail(nil)
    }

    func show(photo: UInt32?, cropping: Bool) {
        if photo != self.photo || cropping != self.cropping { zoom = 1; middle = CGPoint(x: 0.5, y: 0.5); wantDetail(nil) }
        self.photo = photo
        self.cropping = cropping
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        metal.contentsScale = traitCollection.displayScale
        metal.drawableSize = CGSize(width: bounds.width * metal.contentsScale, height: bounds.height * metal.contentsScale)
        needsDrawing = true
    }

    private var pictureSize: CGSize {
        var state = library.state, width: Float = 1, height: Float = 1
        rawcore_picture_size(&state.edits, &state.shot, &width, &height)
        return CGSize(width: CGFloat(width), height: CGFloat(height))
    }

    /// The picture's place in points when it is fitted.
    private var fitted: CGRect {
        let size = pictureSize, margin: CGFloat = cropping ? 36 : 0
        let scale = max(min((bounds.width - margin * 2) / size.width, (bounds.height - margin * 2) / size.height), 0.00001)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    private var frameNow: CGRect {
        let fit = fitted
        if zoom <= 1 { return fit.offsetBy(dx: push, dy: 0) }
        let w = fit.width * zoom, h = fit.height * zoom
        return CGRect(x: bounds.midX - middle.x * w, y: bounds.midY - middle.y * h, width: w, height: h)
    }

    /// The zoom at which one pixel of the photo is one of the screen.
    private var fullSize: CGFloat { max(pictureSize.width / metal.contentsScale / fitted.width, 1.5) }

    private func limit(_ p: CGPoint) -> CGPoint {
        let fit = fitted, x = min(bounds.width / (fit.width * zoom * 2), 0.5), y = min(bounds.height / (fit.height * zoom * 2), 0.5)
        return CGPoint(x: min(max(p.x, x), 1 - x), y: min(max(p.y, y), 1 - y))
    }

    private func wantDetail(_ photo: UInt32?) {
        guard photo != detail else { return }
        if let detail { re_store_want_detail(library.store, detail, false) }
        if let photo { re_store_want_detail(library.store, photo, true) }
        detail = photo
    }

    @objc private func tick() {
        guard needsDrawing else { link?.isPaused = true; return }
        needsDrawing = false
        draw()
    }

    private func draw() {
        guard let photo, bounds.width > 0, let drawable = metal.nextDrawable(), let work = library.queue?.makeCommandBuffer() else { return }
        let k = metal.contentsScale, f = frameNow
        var edits = library.state.edits
        if before { rawcore_only_crop(&edits, &edits2); edits = edits2 }
        var develop = phone_solve(edits, library.state.shot)
        var frame = re_frame()
        frame.x = Float((f.minX * k).rounded())
        frame.y = Float((f.minY * k).rounded())
        frame.width = Float((f.width * k).rounded())
        frame.height = Float((f.height * k).rounded())
        frame.background = (0, 0, 0, 1)
        frame.around = cropping ? 0.3 : 0
        frame.guides = cropping ? Float(k) * 0.7 : 0
        _ = re_store_render(library.store, photo, &develop, &frame, pointer(work), pointer(drawable.texture), Library.histogramReady, nil)
        work.present(drawable)
        work.commit()
    }
    private var edits2 = rawcore_Edits()

    // MARK: Fingers

    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
        (a is UIPanGestureRecognizer && b is UIPinchGestureRecognizer) || (a is UIPinchGestureRecognizer && b is UIPanGestureRecognizer)
    }

    private func beginFinger() {
        fingers += 1
        guard fingers == 1 else { return }
        from = (zoom, middle)
        crop = (0, 0, 1)
        if cropping { library.act(.Hold) }
    }

    private func endFinger() {
        fingers = max(fingers - 1, 0)
        if fingers == 0, cropping { library.act(.Settle) }
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        switch g.state {
        case .began: beginFinger()
        case .changed:
            if cropping {
                let f = fitted
                crop.dx = t.x / f.width
                crop.dy = t.y / f.height
                library.dragCrop(dx: crop.dx, dy: crop.dy, factor: crop.factor)
            } else if zoom > 1 {
                let f = fitted
                middle = limit(CGPoint(x: middle.x - t.x / (f.width * zoom), y: middle.y - t.y / (f.height * zoom)))
                g.setTranslation(.zero, in: self)
            } else { push = t.x }
            needsDrawing = true
        case .ended, .cancelled, .failed:
            if !cropping, zoom <= 1 { letGo(at: t.x, speed: g.velocity(in: self).x, turned: g.state == .ended) }
            endFinger()
        default: break
        }
    }

    private func letGo(at x: CGFloat, speed: CGFloat, turned: Bool) {
        push = 0
        needsDrawing = true
        guard turned, abs(x) > bounds.width * 0.25 || (abs(speed) > 500 && speed * x > 0) else { return }
        if library.step(x < 0 ? 1 : -1) { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began: beginFinger()
        case .changed:
            if cropping {
                crop.factor = g.scale
                library.dragCrop(dx: crop.dx, dy: crop.dy, factor: crop.factor)
            } else {
                push = 0
                zoomTo(min(max(zoom * g.scale, 1), fullSize * 3), around: g.location(in: self))
                g.scale = 1
            }
            needsDrawing = true
        case .ended, .cancelled, .failed: endFinger()
        default: break
        }
    }

    /// Zooms so that what is at `p` stays there.
    private func zoomTo(_ to: CGFloat, around p: CGPoint) {
        let f = frameNow, fit = fitted
        let u = (p.x - f.minX) / f.width, v = (p.y - f.minY) / f.height
        zoom = to
        middle = to <= 1 ? CGPoint(x: 0.5, y: 0.5) : limit(CGPoint(x: u + (bounds.midX - p.x) / (fit.width * to), y: v + (bounds.midY - p.y) / (fit.height * to)))
        wantDetail(to > 1.2 ? photo : nil)
        needsDrawing = true
    }

    @objc private func tappedTwice(_ g: UITapGestureRecognizer) {
        if !cropping { zoomTo(zoom > 1 ? 1 : fullSize, around: g.location(in: self)) }
    }

    @objc private func held(_ g: UILongPressGestureRecognizer) {
        guard !cropping else { return }
        if g.state == .began { before = true } else if g.state != .changed { before = false }
        needsDrawing = true
    }
}
