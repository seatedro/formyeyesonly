import NaturalLanguage
import SwiftUI
import UIKit

struct Pager: UIViewRepresentable {
    var model: ReaderModel
    var onTap: () -> Bool
    /// Called when the reader goes back to the text, by turning a page or selecting.
    var onRead: () -> Void

    func makeUIView(context: Context) -> PagerView { PagerView(model: model) }
    func updateUIView(_ view: PagerView, context: Context) {
        view.onTap = onTap
        view.onRead = onRead
        view.backgroundColor = UIColor(Color(argb: model.palette.background))
    }
}

/// Three pages, of which the one on top follows the finger.
final class PagerView: UIView, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
    /// Called for a tap in the middle. For taps at the sides it is asked first whether they are its own.
    var onTap: () -> Bool = { false }
    var onRead: () -> Void = {}

    private let model: ReaderModel
    private var previousView = PageLayer(), currentView = PageLayer(), nextView = PageLayer()
    private var current: Page?, preceding: Page?, following: Page?
    private var animator: UIViewPropertyAnimator?
    private var landing: (() -> Void)?
    private lazy var menu = UIEditMenuInteraction(delegate: self)
    private var selection: Range<Int>?
    private var firstWord: Range<Int>?
    private var chosenHighlight: String?
    private let voiceMark = UIView()
    private let selectionTick = UISelectionFeedbackGenerator()

    init(model: ReaderModel) {
        self.model = model
        super.init(frame: .zero)
        clipsToBounds = true
        for v in [nextView, currentView, previousView] { addSubview(v) }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
        press.minimumPressDuration = 0.35
        for g in [pan, tap, press] { addGestureRecognizer(g) }
        addInteraction(menu)
        model.pager = self
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, let window else { return }
        if currentView.bounds.size != bounds.size {
            settle()
            for v in [previousView, currentView, nextView] { v.bounds = bounds }
            place(0)
        }
        model.resize(bounds.size, insets: window.safeAreaInsets, scale: window.screen.scale)
    }

    // Pages

    func show(_ page: Page, fade: Bool) {
        settle()
        clearSelection()
        current = page
        preceding = nil
        following = nil
        if fade, currentView.layer.contents != nil {
            UIView.transition(with: currentView, duration: 0.22, options: [.transitionCrossDissolve, .allowUserInteraction]) { self.currentView.show(page.image) }
        } else {
            currentView.show(page.image)
        }
        accessibilityLabel = page.chapter.string(page.range)
        markVoice()
    }

    func markVoice() {
        voiceMark.removeFromSuperview()
        voiceMark.subviews.forEach { $0.removeFromSuperview() }
        let voice = model.voice
        guard voice.following, let passage = voice.passage, let current, passage.section == current.section else { return }
        voiceMark.isUserInteractionEnabled = false
        voiceMark.frame = currentView.bounds
        currentView.addSubview(voiceMark)
        let ink = UIColor(Color(argb: model.palette.text))
        func tint(_ range: Range<Int>, _ opacity: CGFloat) {
            for rect in current.chapter.boxes(range, page: current.index) {
                let box = UIView(frame: rect.insetBy(dx: -1, dy: 0))
                box.layer.cornerRadius = 4
                box.backgroundColor = ink.withAlphaComponent(opacity)
                voiceMark.addSubview(box)
            }
        }
        tint(passage.sentence, voice.playing ? 0.10 : 0.06)
        if voice.showWord && passage.confident { tint(passage.word, voice.playing ? 0.21 : 0.12) }
    }

    func setNeighbours(preceding: Page?, following: Page?) {
        self.preceding = preceding
        self.following = following
        if let preceding { previousView.show(preceding.image) }
        if let following { nextView.show(following.image) }
    }

    /// Puts the pages where they are at `t`: 1 is one page further, -1 one page back.
    private func place(_ t: CGFloat) {
        let w = bounds.width, middle = CGPoint(x: bounds.midX, y: bounds.midY)
        currentView.center = CGPoint(x: middle.x + (t > 0 ? -w * t : -w * 0.25 * t), y: middle.y)
        nextView.center = CGPoint(x: middle.x + w * 0.25 * (1 - max(t, 0)), y: middle.y)
        previousView.center = CGPoint(x: middle.x - w * (1 + min(t, 0)) - (t < 0 ? 0 : 24), y: middle.y)
        nextView.isHidden = t <= 0
        previousView.isHidden = t >= 0
    }

    /// Ends a running turn at once.
    private func settle() {
        guard let animator else { return }
        animator.stopAnimation(true)
        let land = landing
        self.animator = nil
        landing = nil
        land?()
    }

    private func ready(_ step: Int) -> Page? {
        if step > 0 {
            if following == nil, let p = model.neighbour(1) { following = p; nextView.show(p.image) }
            return following
        }
        if preceding == nil, let p = model.neighbour(-1) { preceding = p; previousView.show(p.image) }
        return preceding
    }

    private func finish(_ step: Int, from t: CGFloat, velocity: CGFloat = 0) {
        place(t == 0 && step != 0 ? CGFloat(step) * 0.0001 : t)
        let distance = abs(CGFloat(step) - t) * bounds.width
        let calm = UIAccessibility.isReduceMotionEnabled
        let spring = UISpringTimingParameters(mass: 1, stiffness: 320, damping: 36, initialVelocity: CGVector(dx: distance > 1 ? min(abs(velocity) / distance, 30) : 0, dy: 0))
        let a = UIViewPropertyAnimator(duration: 0, timingParameters: spring)
        let forward = t != 0 ? t > 0 : step > 0
        a.addAnimations {
            let w = self.bounds.width, mid = self.bounds.midX
            if forward {
                self.currentView.center.x = step > 0 ? mid - w : mid
                self.nextView.center.x = step > 0 ? mid : mid + w * 0.25
            } else {
                self.previousView.center.x = step < 0 ? mid : mid - w
                self.currentView.center.x = step < 0 ? mid + w * 0.25 : mid
            }
        }
        landing = { [weak self] in self?.land(step) }
        a.addCompletion { [weak self] _ in
            guard let self, self.animator === a else { return }
            let land = self.landing
            self.animator = nil
            self.landing = nil
            land?()
        }
        animator = a
        if calm { settle() } else { a.startAnimation() }
    }

    private func land(_ step: Int) {
        if step > 0, let page = following {
            (previousView, currentView, nextView) = (currentView, nextView, previousView)
            (preceding, current, following) = (current, page, nil)
        } else if step < 0, let page = preceding {
            (previousView, currentView, nextView) = (nextView, previousView, currentView)
            (preceding, current, following) = (nil, page, current)
        }
        bringSubviewToFront(currentView)
        bringSubviewToFront(previousView)
        place(0)
        if step != 0, let current {
            accessibilityLabel = current.chapter.string(current.range)
            model.turned(to: current)
        }
    }

    func turn(_ step: Int) {
        settle()
        clearSelection()
        if ready(step) != nil { finish(step, from: 0) } else { UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6) }
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let x = g.translation(in: self).x, w = bounds.width
        switch g.state {
        case .began:
            settle()
            clearSelection()
            onRead()
        case .changed:
            var t = min(max(-x / w, -1), 1)
            // At either end of the book the page gives a little.
            if t != 0, ready(t > 0 ? 1 : -1) == nil { t = 0 }
            place(t)
        case .ended, .cancelled:
            let t = min(max(-x / w, -1), 1), v = -g.velocity(in: self).x
            guard t != 0, ready(t > 0 ? 1 : -1) != nil else { return place(0) }
            let on = g.state == .ended && (t > 0 ? v > 250 || (t > 0.35 && v > -150) : v < -250 || (t < -0.35 && v < 150))
            finish(on ? (t > 0 ? 1 : -1) : 0, from: t, velocity: v)
        default: break
        }
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: self)
        return abs(v.x) > abs(v.y)
    }

    // Taps

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let point = g.location(in: self)
        if selection != nil { return clearSelection() }
        guard let current else { return }
        let offset = current.chapter.offset(at: point, page: current.index)
        func hit(_ range: Range<Int>) -> Bool { current.chapter.boxes(range, page: current.index).contains { $0.insetBy(dx: -6, dy: -6).contains(point) } }
        if let link = current.chapter.model.links.first(where: { $0.start - 1 <= offset && offset <= $0.end + 1 && hit($0.start..<$0.end) }) { return model.follow(link) }
        if model.voice.open, model.voice.matched, let word = word(at: point, in: current), hit(word), model.voice.seekWord(word.lowerBound) { return }
        if let h = model.highlight(at: offset) ?? model.highlight(at: offset - 1), hit(h.anchor.start..<h.anchor.end) {
            chosenHighlight = h.id
            return showMenu(h.anchor.start..<h.anchor.end)
        }
        if onTapAtSide(point) { return }
        _ = onTap()
    }

    private func onTapAtSide(_ point: CGPoint) -> Bool {
        let side = bounds.width * 0.28
        guard point.x < side || point.x > bounds.width - side, !controlsShown else { return false }
        turn(point.x < side ? -1 : 1)
        return true
    }

    var controlsShown = false

    // Selecting

    @objc private func pressed(_ g: UILongPressGestureRecognizer) {
        guard let current else { return }
        let point = g.location(in: self)
        switch g.state {
        case .began:
            settle()
            chosenHighlight = nil
            guard let word = word(at: point, in: current) else { return }
            firstWord = word
            select(word)
            onRead()
        case .changed:
            guard let firstWord, let word = word(at: point, in: current) else { return }
            select(min(firstWord.lowerBound, word.lowerBound)..<max(firstWord.upperBound, word.upperBound))
        case .ended:
            if let selection { showMenu(selection) }
        default: clearSelection()
        }
    }

    private func word(at point: CGPoint, in page: Page) -> Range<Int>? {
        let from = page.range.lowerBound, text = page.chapter.string(page.range)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        let offset = page.chapter.offset(at: point, page: page.index) - from
        for at in [offset, offset - 1] where at >= 0 && at < text.utf8.count {
            let r = tokenizer.tokenRange(at: text.utf8.index(text.startIndex, offsetBy: at))
            guard !r.isEmpty, text[r].contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            return from + text.utf8.distance(from: text.startIndex, to: r.lowerBound)..<from + text.utf8.distance(from: text.startIndex, to: r.upperBound)
        }
        return nil
    }

    private func select(_ range: Range<Int>?) {
        guard range != selection, let current else { return }
        if range != nil { selectionTick.selectionChanged() }
        selection = range
        var marks = model.typesetter.queue.sync { model.typesetter.marks[current.section] ?? [] }
        if let range { marks.append(Mark(range: range, color: -1)) }
        if let image = current.chapter.image(page: current.index, marks: marks, size: bounds.size, scale: window?.screen.scale ?? 3) { currentView.show(image) }
    }

    private func clearSelection() {
        chosenHighlight = nil
        firstWord = nil
        if selection != nil { menu.dismissMenu(); select(nil) }
    }

    // The menu

    override var canBecomeFirstResponder: Bool { true }

    private var menuRange: Range<Int>?

    private func showMenu(_ range: Range<Int>) {
        guard let current, let box = current.chapter.boxes(range, page: current.index).first else { return }
        menuRange = range
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: box.midX, y: box.minY)))
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        guard let current, let menuRange else { return .null }
        return current.chapter.boxes(menuRange, page: current.index).reduce(CGRect.null) { $0.union($1) }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let current, let range = menuRange else { return nil }
        let text = current.chapter.string(range)
        let copy = UIAction(title: "Copy") { [weak self] _ in UIPasteboard.general.string = text; self?.clearSelection() }
        if let id = chosenHighlight {
            let colors = model.palette.highlights.enumerated().map { i, color in
                let dot = UIImage(systemName: "circle.fill")?.withTintColor(UIColor(Color(argb: color)), renderingMode: .alwaysOriginal)
                return UIAction(title: "", image: dot) { [weak self] _ in
                    UserDefaults.standard.set(i, forKey: "highlightColor")
                    self?.model.changeHighlight(id) { $0.color = i }
                }
            }
            let remove = UIAction(title: "", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.model.changeHighlight(id) { $0.deleted = true } }
            let note = UIAction(title: "Note") { [weak self] _ in self?.model.noting = self?.model.marks.highlights.first { $0.id == id } }
            return UIMenu(children: colors + [note, copy, remove])
        }
        let define = UIAction(title: "Define") { [weak self] _ in self?.define(text) }
        let highlight = UIAction(title: "Highlight") { [weak self] _ in
            self?.model.addHighlight(range)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        let note = UIAction(title: "Note") { [weak self] _ in
            guard let self else { return }
            model.noting = model.addHighlight(range)
        }
        var actions = [define, highlight, note, copy]
        if model.voice.matched {
            actions.append(UIAction(title: "Play from Here") { [weak self] _ in
                self?.clearSelection()
                if self?.model.voice.seekWord(range.lowerBound) == false { self?.model.voice.message = "This page has no matching audio yet." }
            })
        }
        return UIMenu(children: actions)
    }

    private func define(_ text: String) {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        clearSelection()
        var top = window?.rootViewController
        while let shown = top?.presentedViewController { top = shown }
        let definition = UIReferenceLibraryViewController(term: term)
        definition.overrideUserInterfaceStyle = model.palette.dark ? .dark : .light
        definition.sheetPresentationController?.detents = [.medium(), .large()]
        definition.sheetPresentationController?.prefersGrabberVisible = true
        top?.present(definition, animated: true)
    }

    // VoiceOver

    override var isAccessibilityElement: Bool { get { true } set {} }
    override var accessibilityTraits: UIAccessibilityTraits { get { [.staticText, .causesPageTurn] } set {} }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let step = direction == .left || direction == .next ? 1 : direction == .right || direction == .previous ? -1 : 0
        guard step != 0, ready(step) != nil else { return false }
        settle()
        land(step)
        UIAccessibility.post(notification: .pageScrolled, argument: nil)
        return true
    }

    override func accessibilityActivate() -> Bool { onTap() }
}

private final class PageLayer: UIView {
    init() {
        super.init(frame: .zero)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 10
        layer.shadowOffset = .zero
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(rect: bounds).cgPath
    }

    func show(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image
        CATransaction.commit()
    }
}
