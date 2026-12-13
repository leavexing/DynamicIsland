import AppKit
import QuartzCore

/// 轻量的图标按钮：悬停浮出柔和圆底，按下回弹，支持滑出与渐变切换动画。
final class IslandButton: NSView {
    var onClick: (() -> Void)?
    var acceptsInput: Bool = true

    private let imageView = NSImageView()
    private var pointSize: CGFloat
    private var hovering = false

    init(symbol: String, pointSize: CGFloat, tint: NSColor) {
        self.pointSize = pointSize
        super.init(frame: .zero)
        wantsLayer = true
        imageView.wantsLayer = true
        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageAlignment = .alignCenter
        imageView.contentTintColor = tint
        addSubview(imageView)
        applySymbol(symbol)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSymbol(_ name: String) {
        applySymbol(name)
    }

    func setPointSize(_ size: CGFloat) {
        pointSize = size
    }

    /// 上一首/下一首：图标朝对应方向滑出并淡掉，再滑回来。
    func playSlide(direction: CGFloat) {
        guard let layer = imageView.layer else { return }

        let slide = CAKeyframeAnimation(keyPath: "transform.translation.x")
        slide.values = [0, direction * 7, 0]
        slide.keyTimes = [0, 0.4, 1]
        slide.duration = 0.36
        slide.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeInEaseOut)
        ]

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1.0, 0.15, 1.0]
        fade.keyTimes = [0, 0.4, 1]
        fade.duration = 0.36

        layer.add(slide, forKey: "slide")
        layer.add(fade, forKey: "slideFade")
    }

    /// 播放/暂停图标渐变切换，并做一次轻微缩放。
    func setSymbolAnimated(_ name: String) {
        if let layer = imageView.layer {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.18
            transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(transition, forKey: "symbolFade")

            let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
            pulse.values = [1.0, 0.84, 1.0]
            pulse.keyTimes = [0, 0.5, 1]
            pulse.duration = 0.26
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(pulse, forKey: "symbolPulse")
        }
        applySymbol(name)
    }

    func setTint(_ color: NSColor) {
        imageView.contentTintColor = color
    }

    private func applySymbol(_ name: String) {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        imageView.image = symbol?.withSymbolConfiguration(configuration)
    }

    override func layout() {
        super.layout()
        imageView.frame = bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering && acceptsInput else { return }
        let path = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
        NSColor(calibratedWhite: 1.0, alpha: 0.10).setFill()
        path.fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        acceptsInput ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard acceptsInput else { return }
        imageView.alphaValue = 0.55
    }

    override func mouseUp(with event: NSEvent) {
        guard acceptsInput else { return }
        imageView.alphaValue = 1.0
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onClick?()
        }
    }
}
