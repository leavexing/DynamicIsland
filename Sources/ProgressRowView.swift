import AppKit
import QuartzCore

/// 光斑跟随播放位置，呼吸由合成器执行，更新进度不会重启脉冲。
final class ProgressBarView: NSView {
    private let track = CALayer()
    private let fill = CAGradientLayer()
    private let glow = CALayer()
    private let sweep = CAGradientLayer()
    private static let pulseKey = "progressPulse"
    private static let sweepKey = "progressSweep"
    private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    var lineHeight: CGFloat = 4 {
        didSet { if lineHeight != oldValue { needsLayout = true } }
    }
    var isPlaying = false {
        didSet { if isPlaying != oldValue { updatePulse() } }
    }
    var isIndeterminate = true {
        didSet { if isIndeterminate != oldValue { updatePulse() } }
    }
    var fraction: CGFloat = 0 {
        didSet {
            guard fraction != oldValue else { return }
            updateFill()
            if Self.inProgress(oldValue) != Self.inProgress(fraction) { updatePulse() }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        track.allowsEdgeAntialiasing = true
        fill.allowsEdgeAntialiasing = true
        track.backgroundColor = NSColor(calibratedWhite: 1, alpha: 0.18).cgColor
        track.masksToBounds = true
        sweep.name = "progressSweep"
        sweep.startPoint = CGPoint(x: 0, y: 0.5)
        sweep.endPoint = CGPoint(x: 1, y: 0.5)
        let blue = NSColor(srgbRed: 0.69, green: 0.79, blue: 1, alpha: 1)
        sweep.colors = [blue.withAlphaComponent(0).cgColor, blue.withAlphaComponent(0.62).cgColor,
                        NSColor.white.withAlphaComponent(0.93).cgColor, blue.withAlphaComponent(0.62).cgColor,
                        blue.withAlphaComponent(0).cgColor]
        sweep.locations = [0.30, 0.43, 0.50, 0.57, 0.70]
        sweep.isHidden = true
        track.addSublayer(sweep)
        fill.startPoint = CGPoint(x: 0, y: 0.5)
        fill.endPoint = CGPoint(x: 1, y: 0.5)
        fill.colors = [
            NSColor(srgbRed: 0.64, green: 0.74, blue: 1, alpha: 1).cgColor,
            NSColor(srgbRed: 0.73, green: 0.82, blue: 1, alpha: 1).cgColor,
            NSColor.white.cgColor
        ]
        glow.name = "progressGlow"
        glow.anchorPoint = CGPoint(x: 0.76, y: 0.5)
        glow.contents = Self.glowTexture
        glow.opacity = 0
        for part in [track, fill, glow] { layer?.addSublayer(part) }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(motionPreferenceChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var timeLabels: [NSTextField] = []
    private var pressedAt: CFTimeInterval?
    private var release: DispatchWorkItem?

    // 只在厚度方向放大。时间轴的两端不动，光点始终对应鼠标选中的时间。
    func setPressed(_ pressed: Bool, animated: Bool = true) {
        if !pressed && pressedAt == nil && release == nil && track.transform.m22 == 1 &&
            track.animation(forKey: "scrubSpring") == nil { return }
        let pendingRelease = release != nil
        release?.cancel()
        release = nil
        let now = CACurrentMediaTime()
        let held = now - (pressedAt ?? 0)
        pressedAt = pressed ? now : nil
        if pressed && pendingRelease && animated { return }
        if !pressed, animated, !reduceMotion, held < 0.095 {
            // 很快的单击也能看到按下这一拍。跳转指令不等待动画。
            let work = DispatchWorkItem { [weak self] in self?.setPressed(false) }
            release = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (0.095 - held), execute: work)
            return
        }
        let thickness: CGFloat = pressed ? (reduceMotion ? 1.25 : 1.72) : 1
        let digits: CGFloat = pressed ? (reduceMotion ? 1.05 : 1.12) : 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 同一事务、同一弹簧曲线。只缩放显示层，数字变化不影响拖动范围。
        for part in [track, fill] + timeLabels.compactMap(\.layer) {
            let isBar = part === track || part === fill
            let scale = isBar ? thickness : digits
            let from = part.presentation()?.transform ?? part.transform
            var target = CATransform3DMakeScale(isBar ? 1 : scale, scale, 1)
            if !isBar {
                // AppKit 文本图层的锚点通常在角落，补偿偏移以固定数字的中心。
                target.m41 = (0.5 - part.anchorPoint.x) * part.bounds.width * (1 - scale)
                target.m42 = (0.5 - part.anchorPoint.y) * part.bounds.height * (1 - scale)
            }
            part.removeAnimation(forKey: "scrubSpring")
            part.transform = target
            guard animated && !reduceMotion && abs(from.m22 - scale) > 0.001 else { continue }
            let spring = CASpringAnimation(keyPath: isBar ? "transform.scale.y" : "transform")
            if isBar {
                spring.fromValue = from.m22
                spring.toValue = scale
            } else {
                spring.fromValue = NSValue(caTransform3D: from)
                spring.toValue = NSValue(caTransform3D: target)
            }
            spring.mass = 1
            spring.stiffness = pressed ? 920 : 600
            spring.damping = pressed ? 34 : 21
            spring.duration = spring.settlingDuration
            part.add(spring, forKey: "scrubSpring")
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let thickness = min(bounds.height, lineHeight)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: thickness)
        track.position = CGPoint(x: bounds.midX, y: bounds.midY)
        track.cornerRadius = thickness / 2
        sweep.frame = track.bounds
        fill.cornerRadius = thickness / 2
        glow.bounds.size = CGSize(width: 76, height: min(bounds.height, 22))
        CATransaction.commit()
        updateFill(force: true)
        updatePulse()
    }

    private static func inProgress(_ value: CGFloat) -> Bool { value > 0 && value < 1 }

    private func updateFill(force: Bool = false) {
        let rect = track.bounds
        guard rect.width > 0, rect.height > 0 else { return }
        let progress = fraction.isFinite ? clamp01(fraction) : 0
        let width = progress > 0 ? min(rect.width, max(rect.height, rect.width * progress)) : 0
        if !force && Self.inProgress(progress) && abs(width - fill.bounds.width) < 0.25 { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.bounds = CGRect(x: 0, y: 0, width: width, height: rect.height)
        fill.position = CGPoint(x: width / 2, y: track.position.y)
        // 让白色高光只占末端一小段，长曲目的整条进度不会渐白。
        let tail = min(1, 48 / max(width, 1))
        fill.locations = [0, NSNumber(value: Double(1 - tail)), 1]
        glow.position = CGPoint(x: rect.minX + width - rect.height / 2, y: track.position.y)
        CATransaction.commit()
    }

    override func viewDidHide() {
        super.viewDidHide()
        setPressed(false, animated: false)
        updatePulse()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateFill(force: true)
        updatePulse()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePulse()
    }

    @objc private func motionPreferenceChanged() {
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        setPressed(pressedAt != nil, animated: false)
        updatePulse()
    }

    private func updatePulse() {
        let visible = isPlaying && !isHiddenOrHasHiddenAncestor && !bounds.isEmpty && window != nil
        let active = visible && !isIndeterminate && Self.inProgress(fraction)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // 未拿到时间时只显示往返流光，不填充任何已播比例，也无需主线程逐帧更新。
        sweep.isHidden = !(visible && isIndeterminate)
        if sweep.isHidden || reduceMotion {
            sweep.removeAnimation(forKey: Self.sweepKey)
        } else if sweep.animation(forKey: Self.sweepKey) == nil {
            let travel = CABasicAnimation(keyPath: "locations")
            travel.fromValue = [0.00, 0.13, 0.20, 0.27, 0.40] as [NSNumber]
            travel.toValue = [0.60, 0.73, 0.80, 0.87, 1.00] as [NSNumber]
            travel.duration = 1.85
            travel.autoreverses = true
            travel.repeatCount = .infinity
            travel.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            sweep.add(travel, forKey: Self.sweepKey)
        }
        glow.opacity = active ? 0.85 : 0
        guard active, !reduceMotion, window != nil else {
            glow.removeAnimation(forKey: Self.pulseKey)
            return
        }
        guard glow.animation(forKey: Self.pulseKey) == nil else { return }
        let brightness = CABasicAnimation(keyPath: "opacity")
        brightness.fromValue = 0.35
        brightness.toValue = 1.0
        let spread = CABasicAnimation(keyPath: "transform.scale.x")
        spread.fromValue = 0.70
        spread.toValue = 1.12
        let pulse = CAAnimationGroup()
        pulse.duration = 0.82
        brightness.duration = pulse.duration
        spread.duration = pulse.duration
        pulse.animations = [brightness, spread]
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glow.add(pulse, forKey: Self.pulseKey)
    }

    /// 三层椭圆渐变合成亮芯与蓝白拖尾。展开和悬浮状态共用这张小纹理。
    private static let glowTexture: CGImage? = {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: 304, height: 88, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        func bloom(x: CGFloat, rx: CGFloat, ry: CGFloat, red: CGFloat, green: CGFloat, alpha: CGFloat) {
            let colors: [CGFloat] = [red, green, 1, alpha, red, green, 1, alpha * 0.45, red, green, 1, 0]
            guard let gradient = CGGradient(colorSpace: space, colorComponents: colors,
                                            locations: [0, 0.45, 1], count: 3) else { return }
            context.saveGState()
            context.translateBy(x: x, y: 44)
            context.scaleBy(x: rx, y: ry)
            context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0,
                                       endCenter: .zero, endRadius: 1, options: [])
            context.restoreGState()
        }
        bloom(x: 136, rx: 136, ry: 44, red: 0.54, green: 0.69, alpha: 0.52)
        bloom(x: 184, rx: 106, ry: 32, red: 0.77, green: 0.85, alpha: 0.60)
        bloom(x: 215, rx: 66, ry: 20, red: 1, green: 1, alpha: 0.86)
        return context.makeImage()
    }()
}

/// 展开和悬浮共用剩余时间。悬浮模式保留双位分钟。
final class ProgressRowView: NSView {
    private let elapsedLabel = NSTextField(labelWithString: "")
    private let endLabel = NSTextField(labelWithString: "")
    private let bar = ProgressBarView(frame: .zero)
    private var elapsedSeconds: Int?
    private var remainingSeconds: Int?
    private var totalSeconds: Int?
    private var percentage: Int?

    var isPlaying: Bool {
        get { bar.isPlaying }
        set { bar.isPlaying = newValue }
    }

    var isFloating = false {
        didSet {
            guard isFloating != oldValue else { return }
            updateStyle()
            updateLabels()
            needsLayout = true
        }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bar.timeLabels = [elapsedLabel, endLabel]
        for label in bar.timeLabels {
            label.wantsLayer = true
            label.maximumNumberOfLines = 1
            label.cell?.usesSingleLineMode = true
            addSubview(label)
        }
        elapsedLabel.alignment = .left
        endLabel.alignment = .right
        addSubview(bar)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("播放进度")
        updateStyle()
        updateLabels()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateStyle() {
        bar.lineHeight = isFloating ? 4 : 4 * 1.05
        let font = NSFont.monospacedDigitSystemFont(ofSize: isFloating ? 11 : 10, weight: .medium)
        for label in [elapsedLabel, endLabel] {
            label.font = font
            label.textColor = NSColor(calibratedWhite: 1, alpha: isFloating ? 0.65 : 0.56)
        }
    }

    var canSeek: (() -> Bool)?
    var onSeek: ((Double) -> Void)?
    private var playback: (elapsed: Double?, duration: Double, fraction: Double?) = (nil, 0, nil)
    private var drag: (bounds: NSRect, duration: Double)?
    var isScrubbing: Bool { drag != nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var interactive: Bool {
        !isHiddenOrHasHiddenAncestor && alphaValue > 0.5 && bar.frame.width > 0 &&
            playback.duration.isFinite && playback.duration > 0 && playback.elapsed?.isFinite == true &&
            canSeek?() == true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if bar.frame.contains(convert(point, from: superview)), interactive { return self }
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bar.frame.contains(point), interactive else { super.mouseDown(with: event); return }
        drag = (bar.frame, playback.duration)
        bar.setPressed(true)
        preview(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isScrubbing else { super.mouseDragged(with: event); return }
        preview(event)
    }

    @discardableResult
    private func preview(_ event: NSEvent) -> Double? {
        guard let drag = drag else { return nil }
        let x = convert(event.locationInWindow, from: nil).x
        let value = Double(clamp01((x - drag.bounds.minX) / drag.bounds.width)) * drag.duration
        render(elapsed: value, duration: drag.duration, fraction: nil)
        return value
    }

    override func mouseUp(with event: NSEvent) {
        guard let seconds = preview(event) else { super.mouseUp(with: event); return }
        drag = nil
        needsLayout = true
        bar.setPressed(false)
        if interactive { onSeek?(seconds) }
        else { restorePlayback() }
    }

    func cancelScrubbing() {
        bar.setPressed(false, animated: false)
        guard isScrubbing else { return }
        drag = nil
        needsLayout = true
        restorePlayback()
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelScrubbing()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelScrubbing() }
    }

    func update(elapsed: Double?, duration: Double, fraction: Double? = nil) {
        playback = (elapsed, duration, fraction)
        if !isScrubbing { restorePlayback() }
    }

    private func restorePlayback() {
        render(elapsed: playback.elapsed, duration: playback.duration, fraction: playback.fraction)
    }

    private func render(elapsed: Double?, duration: Double, fraction: Double?) {
        let total = duration.isFinite ? max(duration, 0) : 0
        let position = elapsed.flatMap { $0.isFinite ? max($0, 0) : nil }
        let current = total > 0 ? min(position ?? 0, total) : (position ?? 0)
        let ratio = fraction.flatMap { (0...1).contains($0) ? $0 : nil }
        let timed = total > 0 && position != nil
        let percent = timed ? nil : ratio.map { Int(($0 * 100).rounded()) }
        bar.fraction = CGFloat(timed ? current / total : ratio ?? 0)
        bar.isIndeterminate = !timed && ratio == nil
        let elapsedValue = position != nil ? Int(exactly: current.rounded()) : nil
        let remainingValue = total > 0 && position != nil ? Int(exactly: (total - current).rounded()) : nil
        let totalValue = total > 0 ? Int(exactly: total.rounded()) : nil
        guard elapsedSeconds != elapsedValue || remainingSeconds != remainingValue || totalSeconds != totalValue
            || percentage != percent else { return }
        elapsedSeconds = elapsedValue
        remainingSeconds = remainingValue
        totalSeconds = totalValue
        percentage = percent
        updateLabels()
    }

    private func updateLabels() {
        let hasClock = elapsedSeconds != nil || totalSeconds != nil
        let unknown = isFloating ? "--:--" : "-:--"
        let elapsed = elapsedSeconds.map(format) ?? (hasClock ? unknown : "")
        let end: String
        if let percentage = percentage {
            end = "\(percentage)%"
        } else if !hasClock {
            end = ""
        } else if !isFloating && elapsedSeconds == nil {
            end = totalSeconds.map(format) ?? unknown
        } else {
            end = remainingSeconds.map { "-" + format($0) } ?? unknown
        }
        if elapsedLabel.stringValue.count != elapsed.count || endLabel.stringValue.count != end.count {
            needsLayout = true
        }
        elapsedLabel.isHidden = elapsed.isEmpty
        endLabel.isHidden = end.isEmpty
        setAccessibilityValue(elapsed.isEmpty && end.isEmpty ? "播放器暂未提供进度" : [elapsed,end].filter { !$0.isEmpty }.joined(separator: "，"))
        if elapsedLabel.stringValue != elapsed { elapsedLabel.stringValue = elapsed }
        if endLabel.stringValue != end { endLabel.stringValue = end }
    }

    private func format(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let pad = isFloating && minutes < 10 ? "0" : ""
        return "\(pad)\(minutes):\(seconds % 60 < 10 ? "0" : "")\(seconds % 60)"
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let gap: CGFloat = isFloating ? 5 : 8
        let measured = max(elapsedLabel.intrinsicContentSize.width, endLabel.intrinsicContentSize.width)
        let labelWidth = min(bounds.width * 0.30, max(36, ceil(measured)))
        let left = elapsedLabel.isHidden ? 0 : labelWidth + gap
        let right = endLabel.isHidden ? 0 : labelWidth + gap
        let barWidth = max(0, bounds.width - left - right)
        bar.frame = drag?.bounds ?? NSRect(x: left, y: 0, width: barWidth, height: height)
        // 数字自基线往上延伸约一个大写字母高度。用字形中心对齐轨道，避开文本框的上下留白。
        func placeTime(_ label: NSTextField, x: CGFloat) {
            let halfDigit = (label.font?.capHeight ?? 0).rounded() / 2
            let y = bar.frame.midY + halfDigit - label.firstBaselineOffsetFromTop
            label.frame = NSRect(x: x, y: y, width: labelWidth, height: label.intrinsicContentSize.height)
        }
        placeTime(elapsedLabel, x: 0)
        placeTime(endLabel, x: bounds.width - labelWidth)
    }
}
