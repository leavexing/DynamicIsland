import AppKit
import QuartzCore

/// 模拟律动由系统合成器播放，真实频谱则更新同一组图层的高度。
final class WaveformView: NSView {
    private static let animationKey = "rhythm"
    private static let referenceHeight: CGFloat = 30
    private static let defaultTempo = 108
    private let bars = (0..<7).map { _ in CALayer() }
    private var activeTempo: Int?
    private var spectrumLevels: [CGFloat]?

    var colors: [NSColor] = ArtworkPalette.neutral {
        didSet { updateColors() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for bar in bars {
            layer?.addSublayer(bar)
        }
        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateColors() {
        let palette = colors.isEmpty ? ArtworkPalette.neutral : colors
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            bar.backgroundColor = palette[min(index, palette.count - 1)].cgColor
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        guard bounds.width > 4, bounds.height > 4 else { return }
        let width = max(1.4, min(3.4, bounds.width / CGFloat(bars.count * 2 - 1)))
        let spacing = (bounds.width - width) / CGFloat(bars.count - 1)
        let scale = bounds.height / Self.referenceHeight
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            bar.position = CGPoint(x: width / 2 + CGFloat(index) * spacing, y: bounds.midY)
            // 缩放固定高度的动画，让展开和收起时的节奏连续。
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: barHeight(at: index, width: width))
            bar.cornerRadius = width / 2
            bar.transform = CATransform3DMakeScale(1, scale, 1)
        }
        CATransaction.commit()
    }

    func play(elapsed: Double, beatsPerMinute: Int?, realign: Bool) {
        let tempo = beatsPerMinute ?? Self.defaultTempo
        guard realign || tempo != activeTempo else { return }
        if spectrumLevels != nil {
            spectrumLevels = nil
            updateBarHeights()
        }
        activeTempo = tempo

        let duration = 8 * 60.0 / Double(tempo)
        let offset = max(0, elapsed).truncatingRemainder(dividingBy: duration)
        for (index, bar) in bars.enumerated() {
            let pulse = CAKeyframeAnimation(keyPath: "bounds.size.height")
            pulse.values = Self.heights[index]
            pulse.calculationMode = .cubic
            pulse.duration = duration
            pulse.timeOffset = offset
            pulse.repeatCount = .infinity
            bar.add(pulse, forKey: Self.animationKey)
        }
    }

    func stop() {
        stopRhythmAnimation()
        if spectrumLevels != nil {
            spectrumLevels = nil
            updateBarHeights()
        }
    }

    func showSpectrum(_ levels: [CGFloat]) {
        guard levels.count == bars.count else { return }
        stopRhythmAnimation()
        spectrumLevels = levels
        updateBarHeights()
    }

    private func stopRhythmAnimation() {
        guard activeTempo != nil else { return }
        activeTempo = nil
        for bar in bars { bar.removeAnimation(forKey: Self.animationKey) }
    }

    private func barHeight(at index: Int, width: CGFloat) -> CGFloat {
        let scale = bounds.height / Self.referenceHeight
        let minimum = width / scale
        guard let level = spectrumLevels?[index] else { return minimum }
        // 真实频谱以静止时的圆点为基准，缩小 10% 的可见行程。
        let fullHeight = max(minimum, Self.displayHeight(for: level))
        return interpolate(minimum, fullHeight, 0.90)
    }

    private func updateBarHeights() {
        guard bounds.width > 4, bounds.height > 4 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            bar.bounds.size.height = barHeight(at: index, width: bar.bounds.width)
        }
        CATransaction.commit()
    }

    private static func displayHeight(for level: CGFloat) -> CGFloat {
        referenceHeight * interpolate(0.02, 1, clamp01(level))
    }

    /// 八拍为一组，前后各柱交错强调正拍和反拍。首尾取同一高度，循环时连续。
    private static let heights: [[CGFloat]] = (0..<7).map { column in
        let phase = Double(column) * 1.35
        let samples = (0..<32).map { step in
            let angle = Double(step) * 2 * Double.pi / 32
            let beat = cos(8 * angle - phase)
            let accent = cos(3 * angle + phase * 0.7)
            let sway = sin(5 * angle - phase * 1.3)
            return 0.22 * beat + 0.12 * accent + 0.07 * sway
        }
        // 5.20 的模拟律动经平滑后的高度范围，保留当前动画的节拍与相位。
        let position = CGFloat(column) / 6
        let lower = interpolate(0.35, 0.38, position)
        let upper = interpolate(0.64, 0.625, position)
        let minimum = samples.min()!
        let span = samples.max()! - minimum
        let cycle = samples.map { sample in
            displayHeight(for: interpolate(lower, upper, CGFloat((sample - minimum) / span)))
        }
        return cycle + [cycle[0]]
    }
}
