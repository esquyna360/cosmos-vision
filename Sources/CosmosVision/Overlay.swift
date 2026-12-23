import AppKit
import QuartzCore

enum Palette {
    static let cyan = NSColor(calibratedRed: 0.0, green: 0.9, blue: 1.0, alpha: 1)
    static let violet = NSColor(calibratedRed: 0.49, green: 0.30, blue: 1.0, alpha: 1)
    static let magenta = NSColor(calibratedRed: 1.0, green: 0.17, blue: 0.84, alpha: 1)
    static let glass = NSColor(calibratedRed: 0.03, green: 0.04, blue: 0.09, alpha: 0.78)
}

func cocoaPoint(_ global: CGPoint) -> CGPoint {
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    return CGPoint(x: global.x, y: primaryHeight - global.y)
}

func cocoaRect(_ global: CGRect) -> CGRect {
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    return CGRect(x: global.minX, y: primaryHeight - global.maxY, width: global.width, height: global.height)
}

private let particleImage: CGImage? = {
    let size = 48
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.35), CGColor(gray: 1, alpha: 0)] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.35, 1])!
    let center = CGPoint(x: size / 2, y: size / 2)
    context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: CGFloat(size / 2), options: [])
    return context.makeImage()
}()

final class OverlayWindow: NSWindow {
    let root = CALayer()
    let screenFrame: CGRect
    private let edgeContainer = CALayer()
    private let pill = CALayer()
    private let pillText = CATextLayer()
    private let pillDot = CALayer()
    let cursor = CALayer()
    let trail = CAEmitterLayer()
    let hud: HUDView

    init(screen: NSScreen) {
        screenFrame = screen.frame
        hud = HUDView(frame: .zero)
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)

        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layerUsesCoreImageFilters = true
        view.layer = root
        root.frame = view.bounds
        contentView = view
        buildEdges()
        buildPill(menuBarHeight: screen.frame.maxY - screen.visibleFrame.maxY)
        buildCursor()
        hud.isHidden = true
        view.addSubview(hud)
        root.opacity = 0
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private func buildEdges() {
        let bounds = root.bounds
        edgeContainer.frame = bounds
        root.addSublayer(edgeContainer)

        for (width, blur, alpha) in [(26.0, 22.0, 0.55), (10.0, 6.0, 0.8), (2.5, 0.0, 1.0)] {
            let holder = CALayer()
            holder.frame = bounds
            let side = hypot(bounds.width, bounds.height) * 1.1
            let gradient = CAGradientLayer()
            gradient.type = .conic
            gradient.colors = [Palette.cyan, Palette.violet, Palette.magenta, Palette.cyan.withAlphaComponent(0.2), Palette.cyan].map { $0.cgColor }
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
            gradient.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            gradient.position = CGPoint(x: bounds.midX, y: bounds.midY)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = Double.pi * 2
            spin.duration = 7
            spin.repeatCount = .infinity
            gradient.add(spin, forKey: "spin")
            holder.addSublayer(gradient)

            let mask = CAShapeLayer()
            mask.frame = bounds
            mask.path = CGPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 12, cornerHeight: 12, transform: nil)
            mask.fillColor = nil
            mask.strokeColor = NSColor.white.cgColor
            mask.lineWidth = width
            holder.mask = mask
            holder.opacity = Float(alpha)
            if blur > 0 { holder.filters = [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: blur])!] }
            edgeContainer.addSublayer(holder)
        }

        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 0.65
        breathe.toValue = 1
        breathe.duration = 1.6
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        edgeContainer.add(breathe, forKey: "breathe")

        for edge in 0..<4 {
            let glow = CAGradientLayer()
            let depth: CGFloat = 90
            switch edge {
            case 0: glow.frame = CGRect(x: 0, y: bounds.height - depth, width: bounds.width, height: depth); glow.startPoint = CGPoint(x: 0.5, y: 1); glow.endPoint = CGPoint(x: 0.5, y: 0)
            case 1: glow.frame = CGRect(x: 0, y: 0, width: bounds.width, height: depth); glow.startPoint = CGPoint(x: 0.5, y: 0); glow.endPoint = CGPoint(x: 0.5, y: 1)
            case 2: glow.frame = CGRect(x: 0, y: 0, width: depth, height: bounds.height); glow.startPoint = CGPoint(x: 0, y: 0.5); glow.endPoint = CGPoint(x: 1, y: 0.5)
            default: glow.frame = CGRect(x: bounds.width - depth, y: 0, width: depth, height: bounds.height); glow.startPoint = CGPoint(x: 1, y: 0.5); glow.endPoint = CGPoint(x: 0, y: 0.5)
            }
            let tint = [Palette.violet, Palette.cyan, Palette.magenta, Palette.cyan][edge]
            glow.colors = [tint.withAlphaComponent(0.16).cgColor, NSColor.clear.cgColor]
            edgeContainer.addSublayer(glow)
        }
    }

    private var menuBarHeight: CGFloat = 24

    private func buildPill(menuBarHeight: CGFloat) {
        self.menuBarHeight = menuBarHeight
        pill.backgroundColor = Palette.glass.cgColor
        pill.borderWidth = 1
        pill.borderColor = Palette.cyan.withAlphaComponent(0.55).cgColor
        pill.shadowColor = Palette.cyan.cgColor
        pill.shadowOpacity = 0.7
        pill.shadowRadius = 16
        pill.shadowOffset = .zero
        pillDot.cornerRadius = 4
        pillDot.backgroundColor = Palette.magenta.cgColor
        pillDot.shadowColor = Palette.magenta.cgColor
        pillDot.shadowOpacity = 1
        pillDot.shadowRadius = 6
        pillDot.shadowOffset = .zero
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.35
        pulse.toValue = 1
        pulse.duration = 0.7
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pillDot.add(pulse, forKey: "pulse")
        pillText.contentsScale = 2
        pill.addSublayer(pillDot)
        pill.addSublayer(pillText)
        root.addSublayer(pill)
        layoutPill(localized("agente no controle", "agent in control", "agente en control"))
    }

    func setCompact(_ compact: Bool) {
        edgeContainer.isHidden = compact
        pill.isHidden = compact
        if compact { hud.isHidden = true }
    }

    private func layoutPill(_ text: String) {
        let height: CGFloat = 30
        let label = centeredText(text.uppercased(), font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold), color: .white, kern: 1.6)
        let width = label.size.width + 16 + 8 + 10 + 18
        let bounds = root.bounds
        pill.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: bounds.height - menuBarHeight - height - 10, width: width, height: height)
        pill.cornerRadius = height / 2
        pillDot.frame = CGRect(x: 16, y: (height - 8) / 2, width: 8, height: 8)
        pillText.string = label.string
        pillText.frame = CGRect(x: 34, y: ((height - label.size.height) / 2).rounded(), width: label.size.width, height: label.size.height)
    }

    func setPill(_ text: String) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutPill(text)
        CATransaction.commit()
    }

    private func buildCursor() {
        let size: CGFloat = 96
        cursor.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        cursor.isHidden = true

        let halo = CAGradientLayer()
        halo.type = .radial
        halo.frame = cursor.bounds
        halo.colors = [Palette.cyan.withAlphaComponent(0.45).cgColor, Palette.violet.withAlphaComponent(0.12).cgColor, NSColor.clear.cgColor]
        halo.locations = [0, 0.45, 1]
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1, y: 1)
        cursor.addSublayer(halo)

        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 0.55
        breathe.toValue = 1
        breathe.duration = 1.8
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        halo.add(breathe, forKey: "breathe")

        let tip = CGPoint(x: size / 2, y: size / 2)
        let outline: [CGPoint] = [(0, 0), (0, -23), (5.8, -17.6), (10, -27), (14, -25.3), (9.8, -16.2), (17.2, -16.2)].map { CGPoint(x: tip.x + $0.0, y: tip.y + $0.1) }
        let arrow = CGMutablePath()
        arrow.addLines(between: outline)
        arrow.closeSubpath()

        let glow = CAShapeLayer()
        glow.frame = cursor.bounds
        glow.path = arrow
        glow.fillColor = Palette.cyan.withAlphaComponent(0.9).cgColor
        glow.shadowColor = Palette.cyan.cgColor
        glow.shadowOpacity = 1
        glow.shadowRadius = 12
        glow.shadowOffset = .zero
        cursor.addSublayer(glow)

        let body = CAGradientLayer()
        body.frame = cursor.bounds
        body.colors = [NSColor.white.cgColor, Palette.cyan.cgColor, Palette.violet.cgColor]
        body.locations = [0, 0.45, 1]
        body.startPoint = CGPoint(x: 0.5, y: 0.5)
        body.endPoint = CGPoint(x: 0.68, y: 0.22)
        let bodyMask = CAShapeLayer()
        bodyMask.frame = cursor.bounds
        bodyMask.path = arrow
        body.mask = bodyMask
        cursor.addSublayer(body)

        let shine = CAGradientLayer()
        shine.frame = CGRect(x: 0, y: 0, width: 14, height: size)
        shine.colors = [NSColor.clear.cgColor, NSColor.white.withAlphaComponent(0.85).cgColor, NSColor.clear.cgColor]
        shine.startPoint = CGPoint(x: 0, y: 0.5)
        shine.endPoint = CGPoint(x: 1, y: 0.5)
        shine.transform = CATransform3DMakeRotation(-.pi / 6, 0, 0, 1)
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = tip.x - 14
        sweep.toValue = tip.x + 30
        sweep.duration = 0.9
        let pause = CAAnimationGroup()
        pause.animations = [sweep]
        pause.duration = 2.6
        pause.repeatCount = .infinity
        shine.position = CGPoint(x: tip.x - 30, y: size / 2)
        shine.add(pause, forKey: "shine")
        let shineHolder = CALayer()
        shineHolder.frame = cursor.bounds
        let shineMask = CAShapeLayer()
        shineMask.frame = cursor.bounds
        shineMask.path = arrow
        shineHolder.mask = shineMask
        shineHolder.addSublayer(shine)
        cursor.addSublayer(shineHolder)

        let edge = CAShapeLayer()
        edge.frame = cursor.bounds
        edge.path = arrow
        edge.fillColor = nil
        edge.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor
        edge.lineWidth = 1.4
        edge.lineJoin = .round
        cursor.addSublayer(edge)

        trail.emitterShape = .point
        trail.renderMode = .additive
        trail.birthRate = 0
        trail.emitterCells = [Palette.cyan, Palette.violet, Palette.magenta].map { color in
            let cell = CAEmitterCell()
            cell.contents = particleImage
            cell.birthRate = 70
            cell.lifetime = 0.9
            cell.lifetimeRange = 0.4
            cell.velocity = 18
            cell.velocityRange = 30
            cell.emissionRange = .pi * 2
            cell.scale = 0.22
            cell.scaleRange = 0.12
            cell.scaleSpeed = -0.22
            cell.alphaSpeed = -1.1
            cell.color = color.cgColor
            return cell
        }
        root.addSublayer(trail)
        root.addSublayer(cursor)
    }

    func local(_ global: CGPoint) -> CGPoint {
        let point = cocoaPoint(global)
        return CGPoint(x: point.x - screenFrame.minX, y: point.y - screenFrame.minY)
    }

    func localRect(_ global: CGRect) -> CGRect {
        let rect = cocoaRect(global)
        return rect.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
    }

    func contains(global: CGPoint) -> Bool {
        screenFrame.contains(cocoaPoint(global))
    }
}

func centeredText(_ text: String, font: NSFont, color: NSColor, kern: CGFloat = 0) -> (string: NSAttributedString, size: CGSize) {
    let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .kern: kern])
    let lineHeight = ceil(font.ascender - font.descender + font.leading)
    return (string, CGSize(width: ceil(string.size().width) + 2, height: lineHeight))
}

final class HUDView: NSView {
    private let blur = NSVisualEffectView()
    private let tint = CAGradientLayer()
    private let border = CAGradientLayer()
    private let borderHolder = CALayer()
    private let borderMask = CAShapeLayer()
    private let hairline = CALayer()
    private let orb = CAGradientLayer()
    private let orbRing = CAShapeLayer()
    private let separator = CAGradientLayer()
    private let shimmer = CAGradientLayer()
    private let shimmerHolder = CALayer()
    private let decor = NSView()
    private let name = NSTextField(labelWithString: "")
    private let state = NSTextField(labelWithString: "")
    private let body = NSTextField(wrappingLabelWithString: "")
    private let history = NSTextField(wrappingLabelWithString: "")
    var scale: CGFloat = CGFloat(Settings.hudScale)
    var width: CGFloat { max(380, 660 * scale) }
    private var pad: CGFloat { 24 * scale }
    private var radius: CGFloat { 22 * scale }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        layer?.masksToBounds = false

        blur.appearance = NSAppearance(named: .darkAqua)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = radius
        blur.layer?.masksToBounds = true
        addSubview(blur)

        tint.colors = [NSColor(calibratedRed: 0.10, green: 0.07, blue: 0.22, alpha: 0.88).cgColor, NSColor(calibratedRed: 0.02, green: 0.03, blue: 0.08, alpha: 0.94).cgColor]
        tint.startPoint = CGPoint(x: 0, y: 1)
        tint.endPoint = CGPoint(x: 1, y: 0)
        blur.layer?.addSublayer(tint)

        hairline.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        blur.layer?.addSublayer(hairline)

        decor.layer = CALayer()
        decor.wantsLayer = true
        decor.layer?.masksToBounds = false
        addSubview(decor)

        border.type = .conic
        border.colors = [Palette.cyan, Palette.violet, Palette.magenta, Palette.violet.withAlphaComponent(0.25), Palette.cyan].map { $0.cgColor }
        border.startPoint = CGPoint(x: 0.5, y: 0.5)
        border.endPoint = CGPoint(x: 0.5, y: 0)
        borderMask.fillColor = nil
        borderMask.strokeColor = NSColor.white.cgColor
        borderMask.lineWidth = 1.6
        borderHolder.addSublayer(border)
        borderHolder.mask = borderMask
        decor.layer?.addSublayer(borderHolder)

        orb.type = .radial
        orb.colors = [NSColor.white.cgColor, Palette.cyan.cgColor, Palette.violet.cgColor, NSColor.clear.cgColor]
        orb.locations = [0, 0.25, 0.7, 1]
        orb.startPoint = CGPoint(x: 0.5, y: 0.5)
        orb.endPoint = CGPoint(x: 1, y: 1)
        orb.shadowColor = Palette.cyan.cgColor
        orb.shadowOpacity = 1
        orb.shadowRadius = 10
        orb.shadowOffset = .zero
        let breathe = CABasicAnimation(keyPath: "transform.scale")
        breathe.fromValue = 0.85
        breathe.toValue = 1.1
        breathe.duration = 0.9
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        orb.add(breathe, forKey: "breathe")
        decor.layer?.addSublayer(orb)

        orbRing.fillColor = nil
        orbRing.strokeColor = Palette.magenta.cgColor
        orbRing.lineWidth = 1.5
        orbRing.lineCap = .round
        let glowPulse = CABasicAnimation(keyPath: "opacity")
        glowPulse.fromValue = 0.35
        glowPulse.toValue = 1
        glowPulse.duration = 1.2
        glowPulse.autoreverses = true
        glowPulse.repeatCount = .infinity
        glowPulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        orbRing.add(glowPulse, forKey: "pulse")
        decor.layer?.addSublayer(orbRing)

        separator.colors = [Palette.cyan.withAlphaComponent(0.8).cgColor, Palette.violet.withAlphaComponent(0.5).cgColor, NSColor.clear.cgColor]
        separator.startPoint = CGPoint(x: 0, y: 0.5)
        separator.endPoint = CGPoint(x: 1, y: 0.5)
        decor.layer?.addSublayer(separator)

        shimmer.colors = [NSColor.clear.cgColor, Palette.cyan.cgColor, Palette.magenta.cgColor, NSColor.clear.cgColor]
        shimmer.startPoint = CGPoint(x: 0, y: 0.5)
        shimmer.endPoint = CGPoint(x: 1, y: 0.5)
        shimmerHolder.masksToBounds = true
        shimmerHolder.addSublayer(shimmer)
        decor.layer?.addSublayer(shimmerHolder)

        for label in [name, state, history, body] {
            label.backgroundColor = .clear
            label.isBezeled = false
            label.isEditable = false
            label.isSelectable = false
            addSubview(label)
        }
        body.maximumNumberOfLines = 0
        history.maximumNumberOfLines = 0
        body.lineBreakMode = .byWordWrapping
        history.lineBreakMode = .byWordWrapping
        state.alignment = .right
    }

    private func measure(_ label: NSTextField, width: CGFloat) -> CGFloat {
        guard let cell = label.cell, !label.stringValue.isEmpty else { return 0 }
        return ceil(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height)
    }

    private static func tail(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : "…" + text.suffix(limit)
    }

    required init?(coder: NSCoder) { nil }

    func update(status: String, body bodyText: String, typing: Bool, history historyText: [String], in bounds: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3 * scale
        paragraph.lineBreakMode = .byWordWrapping
        let bodyLimit = Int(420 * scale)
        let text = NSMutableAttributedString(string: HUDView.tail(bodyText, bodyLimit), attributes: [
            .font: NSFont.systemFont(ofSize: 19 * scale, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ])
        if typing {
            text.append(NSAttributedString(string: " ▍", attributes: [.font: NSFont.systemFont(ofSize: 19 * scale, weight: .bold), .foregroundColor: Palette.cyan]))
        }
        body.attributedStringValue = text
        let historyStyle = NSMutableParagraphStyle()
        historyStyle.lineBreakMode = .byWordWrapping
        historyStyle.paragraphSpacing = 4 * scale
        history.attributedStringValue = NSAttributedString(string: historyText.map { "›  " + HUDView.tail($0, Int(900 * scale)) }.joined(separator: "\n"), attributes: [
            .font: NSFont.systemFont(ofSize: 13 * scale, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.5),
            .paragraphStyle: historyStyle
        ])
        name.attributedStringValue = NSAttributedString(string: "COSMOS VISION", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11 * scale, weight: .bold),
            .foregroundColor: Palette.cyan,
            .kern: 2.2 * scale
        ])
        let right = NSMutableParagraphStyle()
        right.alignment = .right
        state.attributedStringValue = NSAttributedString(string: (typing ? "● " : "◦ ") + status.uppercased(), attributes: [
            .paragraphStyle: right,
            .font: NSFont.monospacedSystemFont(ofSize: 10 * scale, weight: .semibold),
            .foregroundColor: typing ? Palette.magenta : NSColor.white.withAlphaComponent(0.5),
            .kern: 1.4
        ])

        let inner = width - pad * 2
        let bodyHeight = max(26 * scale, measure(body, width: inner) + 2)
        let historyHeight: CGFloat = historyText.isEmpty ? 0 : measure(history, width: inner) + 10 * scale
        let header: CGFloat = 30 * scale
        let height = pad + header + 14 * scale + historyHeight + bodyHeight + pad
        frame = CGRect(x: bounds.midX - width / 2, y: 86, width: width, height: height)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blur.frame = self.bounds
        tint.frame = blur.bounds
        decor.frame = self.bounds
        hairline.frame = CGRect(x: radius, y: height - 1, width: width - radius * 2, height: 1)
        let headerY = height - pad - header
        let orbSize = 20 * scale
        orb.frame = CGRect(x: pad, y: headerY + 5 * scale, width: orbSize, height: orbSize)
        orbRing.frame = CGRect(x: pad - 5 * scale, y: headerY, width: 30 * scale, height: 30 * scale)
        let ringPath = CGMutablePath()
        ringPath.addArc(center: CGPoint(x: 15 * scale, y: 15 * scale), radius: 13 * scale, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        orbRing.path = ringPath
        name.frame = CGRect(x: pad + 32 * scale, y: headerY + 7 * scale, width: 180 * scale, height: 16 * scale)
        state.frame = CGRect(x: width - pad - 360 * scale, y: headerY + 8 * scale, width: 360 * scale, height: 14 * scale)
        separator.frame = CGRect(x: pad, y: headerY - 8 * scale, width: inner, height: 1)
        history.frame = CGRect(x: pad, y: pad + bodyHeight + 4 * scale, width: inner, height: max(0, historyHeight - 6 * scale))
        body.frame = CGRect(x: pad, y: pad, width: inner, height: bodyHeight)
        let side = hypot(width, height) * 1.25
        borderHolder.frame = self.bounds
        border.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        border.position = CGPoint(x: width / 2, y: height / 2)
        borderMask.frame = self.bounds
        borderMask.path = CGPath(roundedRect: self.bounds.insetBy(dx: 0.8, dy: 0.8), cornerWidth: radius, cornerHeight: radius, transform: nil)
        shimmerHolder.frame = CGRect(x: radius, y: 1, width: width - radius * 2, height: 2)
        shimmer.frame = CGRect(x: 0, y: 0, width: 160, height: 2)
        shimmerHolder.isHidden = !typing
        layer?.shadowPath = CGPath(roundedRect: self.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        layer?.shadowColor = Palette.violet.cgColor
        layer?.shadowOpacity = 0.75
        layer?.shadowRadius = 30
        layer?.shadowOffset = .zero
        CATransaction.commit()

        if border.animation(forKey: "spin") == nil {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = Double.pi * 2
            spin.duration = 4
            spin.repeatCount = .infinity
            border.add(spin, forKey: "spin")
        }
        if shimmer.animation(forKey: "sweep") == nil {
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = -80
            sweep.toValue = width
            sweep.duration = 1.1
            sweep.repeatCount = .infinity
            shimmer.add(sweep, forKey: "sweep")
        }
    }
}

final class Overlay {
    static let shared = Overlay()
    var enabled = Settings.effects
    private var windows: [OverlayWindow] = []
    private var active = false
    private var lastActivity = 0.0
    private var timer: Timer?
    private var lastMouse = CGPoint.zero
    private var shownMouse = CGPoint.zero
    private var spoken: [String] = []
    private var heardFinal = false
    private var typingTarget = ""
    private var typed = 0
    private var hudScreen: OverlayWindow?
    private var statusText = localized("agente no controle", "agent in control", "agente en control")
    private let idleSeconds = 7.0
    private var lastAction = -1.0e9
    private let actionLingerMs = 2500.0
    private var compact: Bool { Settings.panel == "icone" }
    private var visible: Bool { enabled || compact }
    private var acting: Bool { now() - lastAction < actionLingerMs }
    private var busyLabel: String?
    private var busySince = 0.0
    private var busyFrame = 0
    var isBusy: Bool { busyLabel != nil }

    func setUp() {
        DispatchQueue.main.async {
            self.rebuild()
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in self.rebuild() }
        }
    }

    private func rebuild() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { OverlayWindow(screen: $0) }
        windows.forEach { $0.orderFrontRegardless() }
        if active { windows.forEach { $0.root.opacity = 1 } }
        applyPanel()
    }

    func refreshPanel() {
        DispatchQueue.main.async { self.applyPanel() }
    }

    private func applyPanel() {
        windows.forEach { $0.setCompact(compact) }
        hudScreen = nil
        FloatingIcon.shared.setVisible(compact)
    }

    func touchForAction() {
        guard visible else { return }
        DispatchQueue.main.async {
            self.lastAction = now()
            if self.compact { FloatingIcon.shared.setActing(true) }
        }
        touch()
    }

    func screens() -> [JSON] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.enumerated().map { index, screen in
            let f = screen.frame
            return [
                "index": index,
                "name": screen.localizedName,
                "x": Int(f.minX), "y": Int(primaryHeight - f.maxY), "width": Int(f.width), "height": Int(f.height),
                "main": screen == NSScreen.main
            ]
        }
    }

    func touch() {
        guard visible else { return }
        DispatchQueue.main.async {
            self.lastActivity = now()
            if !self.active {
                self.active = true
                self.fade(to: 1)
                self.timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 90, repeats: true) { _ in self.tick() }
                RunLoop.main.add(self.timer!, forMode: .common)
            }
        }
    }

    func stop() {
        DispatchQueue.main.async {
            self.busyLabel = nil
            FloatingIcon.shared.setBusy(false)
            self.lastActivity = 0
        }
    }

    func busy(_ label: String?) {
        guard visible else { return }
        DispatchQueue.main.async {
            if label != nil && self.busyLabel == nil { self.busySince = now() }
            self.busyLabel = label
            FloatingIcon.shared.setBusy(label != nil)
            if label == nil { self.windows.forEach { $0.setPill(self.statusText) } }
        }
        touch()
    }

    func status(_ text: String) {
        guard visible else { return }
        DispatchQueue.main.async {
            self.statusText = text
            self.windows.forEach { $0.setPill(text) }
        }
    }

    func say(_ text: String) {
        guard visible, !text.isEmpty else { return }
        touch()
        DispatchQueue.main.async {
            if self.heardFinal {
                self.spoken.append(localized("você: ", "you: ", "tú: ") + self.typingTarget.dropFirst(2))
            } else if !self.typingTarget.isEmpty && self.typingTarget != "…" && !self.typingTarget.hasPrefix("🎙") {
                self.spoken.append(self.typingTarget)
            }
            self.heardFinal = false
            self.spoken = Array(self.spoken.suffix(3))
            self.typingTarget = text
            self.typed = 0
        }
    }

    func refreshScale() {
        DispatchQueue.main.async {
            self.windows.forEach { $0.hud.scale = CGFloat(Settings.hudScale) }
            self.touch()
        }
    }

    func say(_ text: String, status label: String) {
        status(label)
        say(text)
    }

    func hear(_ text: String) {
        guard visible else { return }
        touch()
        DispatchQueue.main.async {
            self.statusText = localized("ouvindo", "listening", "escuchando")
            self.windows.forEach { $0.setPill(localized("ouvindo", "listening", "escuchando")) }
            self.heardFinal = false
            self.typingTarget = "🎙 " + text
            self.typed = self.typingTarget.count
            FloatingIcon.shared.heardSpeech()
            self.renderCompact()
        }
    }

    func heard(_ text: String) {
        guard visible else { return }
        touch()
        DispatchQueue.main.async {
            self.typingTarget = "🎙 " + text
            self.typed = self.typingTarget.count
            self.heardFinal = true
            self.renderCompact()
            self.statusText = localized("pensando", "thinking", "pensando")
            self.windows.forEach { $0.setPill(localized("pensando", "thinking", "pensando")) }
        }
    }

    func highlight(_ frame: CGRect, label: String) {
        guard enabled, frame.width > 0 else { return }
        touch()
        DispatchQueue.main.async {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard let window = self.windows.first(where: { $0.contains(global: center) }) else { return }
            let rect = window.localRect(frame).insetBy(dx: -6, dy: -6)
            let box = CALayer()
            box.frame = rect
            let corner: CGFloat = min(16, rect.width / 3, rect.height / 3)
            let shape = CAShapeLayer()
            shape.frame = box.bounds
            let path = CGMutablePath()
            let b = box.bounds
            for (origin, dx, dy) in [(CGPoint(x: b.minX, y: b.minY), 1.0, 1.0), (CGPoint(x: b.maxX, y: b.minY), -1.0, 1.0), (CGPoint(x: b.minX, y: b.maxY), 1.0, -1.0), (CGPoint(x: b.maxX, y: b.maxY), -1.0, -1.0)] {
                path.move(to: CGPoint(x: origin.x + dx * corner, y: origin.y))
                path.addLine(to: origin)
                path.addLine(to: CGPoint(x: origin.x, y: origin.y + dy * corner))
            }
            shape.path = path
            shape.fillColor = nil
            shape.strokeColor = Palette.cyan.cgColor
            shape.lineWidth = 2.5
            shape.lineCap = .round
            shape.shadowColor = Palette.cyan.cgColor
            shape.shadowOpacity = 1
            shape.shadowRadius = 8
            shape.shadowOffset = .zero
            box.addSublayer(shape)

            let fill = CALayer()
            fill.frame = box.bounds
            fill.cornerRadius = 6
            fill.backgroundColor = Palette.cyan.withAlphaComponent(0.08).cgColor
            box.addSublayer(fill)

            let scan = CAGradientLayer()
            scan.frame = CGRect(x: 0, y: 0, width: b.width, height: 2)
            scan.colors = [NSColor.clear.cgColor, Palette.magenta.cgColor, NSColor.clear.cgColor]
            scan.startPoint = CGPoint(x: 0, y: 0.5)
            scan.endPoint = CGPoint(x: 1, y: 0.5)
            let sweep = CABasicAnimation(keyPath: "position.y")
            sweep.fromValue = b.maxY
            sweep.toValue = b.minY
            sweep.duration = 0.45
            sweep.repeatCount = 2
            scan.add(sweep, forKey: "sweep")
            box.addSublayer(scan)

            if !label.isEmpty {
                let tag = CATextLayer()
                let text = String(label.prefix(48)).uppercased()
                tag.string = " \(text) "
                tag.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
                tag.fontSize = 10
                tag.foregroundColor = NSColor.black.cgColor
                tag.backgroundColor = Palette.cyan.cgColor
                tag.cornerRadius = 3
                tag.contentsScale = 2
                let width = CGFloat(text.count + 2) * 6.4
                tag.frame = CGRect(x: 0, y: b.height + 4, width: width, height: 15)
                box.addSublayer(tag)
            }

            window.root.addSublayer(box)
            let appear = CAAnimationGroup()
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1.35
            scale.toValue = 1
            let fadeIn = CABasicAnimation(keyPath: "opacity")
            fadeIn.fromValue = 0
            fadeIn.toValue = 1
            appear.animations = [scale, fadeIn]
            appear.duration = 0.22
            appear.timingFunction = CAMediaTimingFunction(name: .easeOut)
            box.add(appear, forKey: "appear")
            self.remove(box, after: 1.4)
        }
    }

    func click(at global: CGPoint) {
        guard enabled else { return }
        touch()
        DispatchQueue.main.async {
            guard let window = self.windows.first(where: { $0.contains(global: global) }) else { return }
            let point = window.local(global)
            for (index, color) in [Palette.cyan, Palette.magenta, Palette.violet].enumerated() {
                let ring = CAShapeLayer()
                ring.bounds = CGRect(x: 0, y: 0, width: 120, height: 120)
                ring.position = point
                ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 4, dy: 4), transform: nil)
                ring.fillColor = nil
                ring.strokeColor = color.cgColor
                ring.lineWidth = 3
                ring.shadowColor = color.cgColor
                ring.shadowOpacity = 1
                ring.shadowRadius = 10
                ring.shadowOffset = .zero
                ring.opacity = 0
                window.root.addSublayer(ring)
                let grow = CABasicAnimation(keyPath: "transform.scale")
                grow.fromValue = 0.1
                grow.toValue = 1.0 + Double(index) * 0.35
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, 1, 0]
                fade.keyTimes = [0, 0.15, 1]
                let group = CAAnimationGroup()
                group.animations = [grow, fade]
                group.duration = 0.65
                group.beginTime = CACurrentMediaTime() + Double(index) * 0.08
                group.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ring.add(group, forKey: "ripple")
                self.remove(ring, after: 1.0)
            }
            let burst = CAEmitterLayer()
            burst.emitterPosition = point
            burst.emitterShape = .point
            burst.renderMode = .additive
            burst.emitterCells = [Palette.cyan, Palette.magenta].map { color in
                let cell = CAEmitterCell()
                cell.contents = particleImage
                cell.birthRate = 400
                cell.lifetime = 0.6
                cell.velocity = 240
                cell.velocityRange = 120
                cell.emissionRange = .pi * 2
                cell.scale = 0.18
                cell.scaleSpeed = -0.25
                cell.alphaSpeed = -1.6
                cell.color = color.cgColor
                return cell
            }
            burst.beginTime = CACurrentMediaTime()
            window.root.addSublayer(burst)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { burst.birthRate = 0 }
            self.remove(burst, after: 1.0)
        }
    }

    func keys(_ text: String, near global: CGPoint?) {
        guard enabled, !text.isEmpty else { return }
        touch()
        DispatchQueue.main.async {
            let anchor = global ?? CGEvent(source: nil)?.location ?? .zero
            guard let window = self.windows.first(where: { $0.contains(global: anchor) }) ?? self.windows.first else { return }
            let point = window.local(anchor)
            let shown = text.count > 60 ? String(text.prefix(57)) + "…" : text
            let label = centeredText("▸ " + shown.replacingOccurrences(of: "\n", with: " ⏎ "), font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium), color: .white, kern: 0.4)
            let chipHeight: CGFloat = 26
            let chip = CALayer()
            chip.backgroundColor = Palette.glass.cgColor
            chip.borderColor = Palette.magenta.withAlphaComponent(0.85).cgColor
            chip.borderWidth = 1
            chip.cornerRadius = chipHeight / 2
            chip.shadowColor = Palette.magenta.cgColor
            chip.shadowOpacity = 0.8
            chip.shadowRadius = 12
            chip.shadowOffset = .zero
            let chipWidth = min(label.size.width + 28, 560)
            chip.frame = CGRect(x: point.x + 28, y: point.y - 48, width: chipWidth, height: chipHeight)
            let textLayer = CATextLayer()
            textLayer.string = label.string
            textLayer.contentsScale = 2
            textLayer.truncationMode = .end
            textLayer.frame = CGRect(x: 14, y: ((chipHeight - label.size.height) / 2).rounded(), width: chipWidth - 28, height: label.size.height)
            chip.addSublayer(textLayer)
            window.root.addSublayer(chip)
            let rise = CABasicAnimation(keyPath: "position.y")
            rise.fromValue = chip.position.y - 8
            rise.toValue = chip.position.y
            rise.duration = 0.2
            chip.add(rise, forKey: "rise")
            self.remove(chip, after: 1.8)
        }
    }

    private func remove(_ layer: CALayer, after seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            CATransaction.begin()
            CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.presentation()?.opacity ?? 1
            fade.toValue = 0
            fade.duration = 0.35
            layer.opacity = 0
            layer.add(fade, forKey: "out")
            CATransaction.commit()
        }
    }

    private func fade(to value: Float) {
        for window in windows {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = window.root.presentation()?.opacity ?? window.root.opacity
            animation.toValue = value
            animation.duration = value > 0 ? 0.35 : 0.8
            window.root.opacity = value
            window.root.add(animation, forKey: "fade")
        }
    }

    private func tick() {
        let real = CGEvent(source: nil)?.location ?? .zero
        let gap = hypot(real.x - shownMouse.x, real.y - shownMouse.y)
        let mouse = gap > 4000 || gap < 0.6 ? real : CGPoint(x: shownMouse.x + (real.x - shownMouse.x) * 0.32, y: shownMouse.y + (real.y - shownMouse.y) * 0.32)
        shownMouse = mouse
        let moving = hypot(mouse.x - lastMouse.x, mouse.y - lastMouse.y) > 0.5
        lastMouse = mouse
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for window in windows {
            let inside = enabled && window.contains(global: mouse) && (!compact || acting)
            window.cursor.isHidden = !inside
            if inside {
                let point = window.local(mouse)
                window.cursor.position = point
                window.trail.emitterPosition = point
            }
            window.trail.birthRate = inside && moving ? 1 : 0
        }
        CATransaction.commit()
        if !acting { FloatingIcon.shared.setActing(false) }

        if typed < typingTarget.count {
            typed = min(typingTarget.count, typed + 2)
            renderHUD(mouse: mouse)
            lastActivity = now()
        } else if hudScreen == nil && !typingTarget.isEmpty {
            renderHUD(mouse: mouse)
        }

        if busyLabel != nil, now() - busySince > 90_000 {
            busyLabel = nil
            FloatingIcon.shared.setBusy(false)
            statusText = localized("sem resposta", "no answer", "sin respuesta")
            windows.forEach { $0.setPill(statusText) }
        }
        if let busyLabel {
            lastActivity = now()
            busyFrame += 1
            if busyFrame % 9 == 0 {
                let seconds = String(format: "%.1f", (now() - busySince) / 1000).replacingOccurrences(of: ".", with: ",")
                let dots = String(repeating: "•", count: 1 + (busyFrame / 27) % 3)
                statusText = "\(busyLabel) \(dots) \(seconds) s"
                windows.forEach { $0.setPill(statusText) }
                renderHUD(mouse: mouse)
            }
        }

        if now() - lastActivity > idleSeconds * 1000 {
            active = false
            timer?.invalidate()
            timer = nil
            fade(to: 0)
            spoken = []
            heardFinal = false
            typingTarget = ""
            typed = 0
            windows.forEach { $0.hud.isHidden = true; $0.trail.birthRate = 0 }
            hudScreen = nil
            FloatingIcon.shared.setActing(false)
        }
    }

    private func renderCompact() {
        guard compact else { return }
        FloatingIcon.shared.show(typingTarget.replacingOccurrences(of: "🎙 ", with: ""), isCaption: typingTarget.hasPrefix("🎙 "), history: spoken)
    }

    private func renderHUD(mouse: CGPoint) {
        if compact {
            typed = typingTarget.count
            hudScreen = windows.first
            renderCompact()
            return
        }
        let target = windows.first(where: { $0.contains(global: mouse) }) ?? windows.first
        guard let target else { return }
        for window in windows where window !== target { window.hud.isHidden = true }
        hudScreen = target
        let shown = String(typingTarget.prefix(typed))
        let cursorGlyph = typed < typingTarget.count ? "▍" : ""
        _ = cursorGlyph
        target.hud.update(status: statusText, body: shown, typing: typed < typingTarget.count, history: spoken, in: target.root.bounds)
        target.hud.isHidden = false
    }
}
