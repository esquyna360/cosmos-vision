import AppKit
import QuartzCore

enum IconEdge: String {
    case left, right, bottom
}

enum IconMood: Equatable {
    case off, listening, hearing, thinking, acting

    var symbol: String {
        switch self {
        case .off: return "mic.slash"
        case .listening, .hearing: return "waveform"
        case .thinking: return "ellipsis"
        case .acting: return "cursorarrow.rays"
        }
    }

    var color: NSColor {
        switch self {
        case .off: return NSColor.white.withAlphaComponent(0.55)
        case .listening: return Palette.cyan
        case .hearing, .acting: return Palette.magenta
        case .thinking: return NSColor(calibratedRed: 0.74, green: 0.64, blue: 1.0, alpha: 1)
        }
    }

    var spins: Bool { self == .thinking || self == .acting }
}

final class FloatingIcon {
    static let shared = FloatingIcon()
    static let diameter: CGFloat = 38
    static let margin: CGFloat = 12
    static let shortestBubbleSeconds = 3.5
    static let longestBubbleSeconds = 14.0
    static let readingSecondsPerCharacter = 0.055

    var onClick: () -> Void = {}
    var menu: () -> NSMenu? = { nil }

    private let icon = IconPanel()
    private let bubble = BubblePanel()
    private var mood = IconMood.off
    private var hearingUntil = 0.0
    private var acting = false
    private var busy = false
    private var text = ""
    private var isCaption = false
    private var history: [String] = []
    private var hovering = false
    private var hide: DispatchWorkItem?
    private var meter: Timer?

    private init() {
        icon.button.onClick = { [weak self] in self?.onClick() }
        icon.button.onMenu = { [weak self] event, view in
            guard let menu = self?.menu() else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }
        icon.button.onHover = { [weak self] inside in self?.hover(inside) }
        icon.button.onDragBegan = { [weak self] in self?.bubble.dismiss() }
        icon.button.onDragEnded = { [weak self] in self?.settle() }
    }

    func setVisible(_ visible: Bool) {
        guard visible else {
            meter?.invalidate()
            meter = nil
            bubble.dismiss()
            icon.orderOut(nil)
            return
        }
        icon.setFrameOrigin(restoredOrigin())
        icon.orderFrontRegardless()
        refresh()
    }

    func reposition() {
        guard icon.isVisible else { return }
        icon.setFrameOrigin(restoredOrigin())
    }

    func setBusy(_ on: Bool) {
        busy = on
        refresh()
    }

    func setActing(_ on: Bool) {
        guard acting != on else { return }
        acting = on
        icon.ignoresMouseEvents = on
        refresh()
    }

    func heardSpeech() {
        hearingUntil = now() + 900
        refresh()
    }

    func show(_ newText: String, isCaption caption: Bool, history newHistory: [String]) {
        guard icon.isVisible else { return }
        let changed = newText != text
        text = newText
        isCaption = caption
        history = newHistory
        guard changed else { return }
        guard !newText.isEmpty else { dismissUnlessHovering(); return }
        presentBubble()
        scheduleHide()
    }

    private func presentBubble() {
        let lines = hovering ? history : []
        guard !text.isEmpty || !lines.isEmpty else { return }
        bubble.present(text: text, limit: isCaption ? 130 : 600, history: lines, beside: icon.frame, edge: savedEdge)
    }

    private func scheduleHide() {
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismissUnlessHovering() }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + bubbleSeconds, execute: work)
    }

    private var bubbleSeconds: Double {
        guard !isCaption else { return FloatingIcon.shortestBubbleSeconds }
        let reading = Double(text.count) * FloatingIcon.readingSecondsPerCharacter
        return min(FloatingIcon.longestBubbleSeconds, max(FloatingIcon.shortestBubbleSeconds, reading))
    }

    private func dismissUnlessHovering() {
        if !hovering { bubble.dismiss() }
    }

    private func hover(_ inside: Bool) {
        hovering = inside
        icon.button.setHovering(inside)
        if inside { presentBubble() } else { scheduleHide() }
    }

    func refresh() {
        let listening = Voice.shared.listening
        let next: IconMood = acting ? .acting : busy ? .thinking : !listening ? .off : now() < hearingUntil ? .hearing : .listening
        if next != mood {
            mood = next
            icon.button.apply(next)
        }
        updateMeter(running: listening && icon.isVisible)
    }

    private func updateMeter(running: Bool) {
        if !running {
            meter?.invalidate()
            meter = nil
            icon.button.setLevel(0)
        } else if meter == nil {
            meter = Timer.scheduledTimer(withTimeInterval: 1.0 / 12, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.icon.button.setLevel(CGFloat(min(1, Voice.shared.level * 14)))
                self.refresh()
            }
        }
    }

    private var savedEdge: IconEdge {
        IconEdge(rawValue: UserDefaults.standard.string(forKey: "iconEdge") ?? "") ?? .right
    }

    private var savedPosition: CGFloat {
        CGFloat(UserDefaults.standard.object(forKey: "iconPosition") as? Double ?? 0.5)
    }

    private var savedScreen: NSScreen? {
        let name = UserDefaults.standard.string(forKey: "iconScreen")
        return NSScreen.screens.first { $0.localizedName == name } ?? NSScreen.screens.first
    }

    private func restoredOrigin() -> CGPoint {
        guard let area = savedScreen?.visibleFrame else { return .zero }
        return FloatingIcon.origin(edge: savedEdge, position: savedPosition, in: area)
    }

    static func origin(edge: IconEdge, position: CGFloat, in area: CGRect) -> CGPoint {
        let size = IconPanel.side
        let slack = (size - diameter) / 2
        let inset = margin - slack
        let free = CGSize(width: area.width - inset * 2 - size, height: area.height - inset * 2 - size)
        let along = min(1, max(0, position))
        switch edge {
        case .left: return CGPoint(x: area.minX + inset, y: area.minY + inset + free.height * along)
        case .right: return CGPoint(x: area.maxX - inset - size, y: area.minY + inset + free.height * along)
        case .bottom: return CGPoint(x: area.minX + inset + free.width * along, y: area.minY + inset)
        }
    }

    static func nearestEdge(to point: CGPoint, in area: CGRect) -> (edge: IconEdge, position: CGFloat) {
        let distances: [(IconEdge, CGFloat)] = [(.left, point.x - area.minX), (.right, area.maxX - point.x), (.bottom, point.y - area.minY)]
        let edge = distances.min { $0.1 < $1.1 }!.0
        let position = edge == .bottom ? (point.x - area.minX) / area.width : (point.y - area.minY) / area.height
        return (edge, min(1, max(0, position)))
    }

    private func settle() {
        let center = CGPoint(x: icon.frame.midX, y: icon.frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? savedScreen else { return }
        let place = FloatingIcon.nearestEdge(to: center, in: screen.visibleFrame)
        let store = UserDefaults.standard
        store.set(place.edge.rawValue, forKey: "iconEdge")
        store.set(Double(place.position), forKey: "iconPosition")
        store.set(screen.localizedName, forKey: "iconScreen")
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            icon.animator().setFrame(CGRect(origin: restoredOrigin(), size: icon.frame.size), display: true)
        }
    }
}

private func configureFloating(_ panel: NSPanel) {
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .statusBar
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    panel.appearance = NSAppearance(named: .darkAqua)
}

private final class IconPanel: NSPanel {
    static let side: CGFloat = 58
    let button = IconButton(frame: CGRect(x: 0, y: 0, width: side, height: side))

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: IconPanel.side, height: IconPanel.side), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        configureFloating(self)
        contentView = button
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class IconButton: NSView {
    var onClick: () -> Void = {}
    var onMenu: (NSEvent, NSView) -> Void = { _, _ in }
    var onHover: (Bool) -> Void = { _ in }
    var onDragBegan: () -> Void = {}
    var onDragEnded: () -> Void = {}

    private let disc = CALayer()
    private let ring = CAShapeLayer()
    private let arc = CAShapeLayer()
    private let image = NSImageView()
    private var pressedAt = CGPoint.zero
    private var pressedOrigin = CGPoint.zero
    private var dragging = false
    private var mood = IconMood.off
    private var hovering = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let circle = bounds.insetBy(dx: (bounds.width - FloatingIcon.diameter) / 2, dy: (bounds.height - FloatingIcon.diameter) / 2)
        for shape in [ring, arc] {
            shape.frame = bounds
            shape.fillColor = nil
            shape.path = CGPath(ellipseIn: circle, transform: nil)
        }
        ring.lineWidth = 2
        ring.opacity = 0
        disc.frame = circle
        disc.cornerRadius = FloatingIcon.diameter / 2
        disc.backgroundColor = Palette.glass.withAlphaComponent(0.88).cgColor
        disc.borderWidth = 1
        disc.shadowColor = NSColor.black.cgColor
        disc.shadowOpacity = 0.35
        disc.shadowRadius = 5
        disc.shadowOffset = CGSize(width: 0, height: -1)
        arc.lineWidth = 2
        arc.lineCap = .round
        arc.strokeStart = 0
        arc.strokeEnd = 0.28
        arc.opacity = 0
        [ring, disc, arc].forEach { layer?.addSublayer($0) }
        image.frame = circle
        image.imageScaling = .scaleNone
        image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        addSubview(image)
        addTrackingArea(NSTrackingArea(rect: circle, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
        apply(.off)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return hypot(local.x - bounds.midX, local.y - bounds.midY) <= FloatingIcon.diameter / 2 ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func apply(_ next: IconMood) {
        mood = next
        if let symbol = NSImage(systemSymbolName: next.symbol, accessibilityDescription: "Cosmos Vision") {
            if image.image == nil { image.image = symbol } else { image.setSymbolImage(symbol, contentTransition: .replace) }
        }
        image.contentTintColor = next.color
        disc.borderColor = next.color.withAlphaComponent(0.6).cgColor
        ring.strokeColor = next.color.cgColor
        arc.strokeColor = next.color.cgColor
        arc.opacity = next.spins ? 1 : 0
        if next.spins, arc.animation(forKey: "spin") == nil {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -Double.pi * 2
            spin.duration = 1
            spin.repeatCount = .infinity
            arc.add(spin, forKey: "spin")
        } else if !next.spins {
            arc.removeAnimation(forKey: "spin")
        }
        updateOpacity()
    }

    func setHovering(_ inside: Bool) {
        hovering = inside
        updateOpacity()
    }

    private func updateOpacity() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            animator().alphaValue = mood == .off && !hovering ? 0.5 : 1
        }
    }

    func setLevel(_ level: CGFloat) {
        ring.opacity = level < 0.05 ? 0 : Float(0.25 + level * 0.5)
        ring.transform = CATransform3DMakeScale(1 + level * 0.4, 1 + level * 0.4, 1)
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
    override func rightMouseDown(with event: NSEvent) { onMenu(event, self) }

    override func mouseDown(with event: NSEvent) {
        pressedAt = NSEvent.mouseLocation
        pressedOrigin = window?.frame.origin ?? .zero
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        let mouse = NSEvent.mouseLocation
        let offset = CGPoint(x: mouse.x - pressedAt.x, y: mouse.y - pressedAt.y)
        if !dragging {
            guard hypot(offset.x, offset.y) > 4 else { return }
            dragging = true
            onDragBegan()
        }
        window?.setFrameOrigin(CGPoint(x: pressedOrigin.x + offset.x, y: pressedOrigin.y + offset.y))
    }

    override func mouseUp(with event: NSEvent) {
        if dragging { onDragEnded() } else { onClick() }
        dragging = false
    }
}

private final class BubblePanel: NSPanel {
    private static let maxTextWidth: CGFloat = 300
    private static let padding = CGSize(width: 12, height: 8)
    private let label = NSTextField(wrappingLabelWithString: "")
    private let card = NSView()
    private var shown = false

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        configureFloating(self)
        ignoresMouseEvents = true
        alphaValue = 0
        card.wantsLayer = true
        card.layer?.backgroundColor = Palette.glass.withAlphaComponent(0.92).cgColor
        card.layer?.cornerRadius = 12
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        card.addSubview(label)
        contentView = card
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private static func lastWords(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let tail = text.suffix(limit)
        return "…" + (tail.firstIndex(of: " ").map { String(tail[$0...]).trimmingCharacters(in: .whitespaces) } ?? String(tail))
    }

    func present(text: String, limit: Int, history: [String], beside anchor: CGRect, edge: IconEdge) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.paragraphSpacing = 3
        let content = NSMutableAttributedString()
        for line in history {
            content.append(NSAttributedString(string: BubblePanel.lastWords(line, limit: 160) + "\n", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white.withAlphaComponent(0.55), .paragraphStyle: style]))
        }
        content.append(NSAttributedString(string: BubblePanel.lastWords(text, limit: limit), attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white, .paragraphStyle: style]))
        label.attributedStringValue = content
        let measured = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: BubblePanel.maxTextWidth, height: 10_000)) ?? .zero
        let textSize = CGSize(width: min(BubblePanel.maxTextWidth, ceil(measured.width)), height: ceil(measured.height))
        let size = CGSize(width: textSize.width + BubblePanel.padding.width * 2, height: textSize.height + BubblePanel.padding.height * 2)
        let target = BubblePanel.frame(size: size, beside: anchor, edge: edge)
        label.frame = CGRect(origin: CGPoint(x: BubblePanel.padding.width, y: BubblePanel.padding.height), size: textSize)
        if !shown {
            let start = BubblePanel.towardIcon(target, edge: edge)
            setFrame(start, display: true)
            orderFrontRegardless()
        }
        shown = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(target, display: true)
            animator().alphaValue = 1
        }
    }

    func dismiss() {
        guard shown else { return }
        shown = false
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.shown else { return }
            self.orderOut(nil)
        })
    }

    private static func towardIcon(_ frame: CGRect, edge: IconEdge) -> CGRect {
        switch edge {
        case .left: return frame.offsetBy(dx: -10, dy: 0)
        case .right: return frame.offsetBy(dx: 10, dy: 0)
        case .bottom: return frame.offsetBy(dx: 0, dy: -10)
        }
    }

    private static func frame(size: CGSize, beside anchor: CGRect, edge: IconEdge) -> CGRect {
        var origin: CGPoint
        switch edge {
        case .left: origin = CGPoint(x: anchor.maxX, y: anchor.midY - size.height / 2)
        case .right: origin = CGPoint(x: anchor.minX - size.width, y: anchor.midY - size.height / 2)
        case .bottom: origin = CGPoint(x: anchor.midX - size.width / 2, y: anchor.maxY)
        }
        if let area = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) })?.visibleFrame {
            origin.x = min(max(origin.x, area.minX + 8), area.maxX - size.width - 8)
            origin.y = min(max(origin.y, area.minY + 8), area.maxY - size.height - 8)
        }
        return CGRect(origin: origin, size: size)
    }
}
