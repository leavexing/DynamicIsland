import AppKit

/// 七根细圆角柱，每根对应一个频段，高度各自独立、跟随节拍跳动，颜色取自封面。
final class WaveformView: NSView {
    var isPlaying: Bool = false {
        didSet {
            if !isPlaying {
                for index in 0..<targets.count { targets[index] = 0 }
            }
            needsDisplay = true
        }
    }

    var colors: [NSColor] = ArtworkPalette.neutral {
        didSet { needsDisplay = true }
    }

    private let barCount = 7
    private var levels = [CGFloat](repeating: 0, count: 7)
    private var targets = [CGFloat](repeating: 0, count: 7)
    private var displayed = [CGFloat](repeating: 0, count: 7)

    func setBands(_ bands: [CGFloat]) {
        guard bands.count == barCount else { return }
        for index in 0..<barCount {
            var value = bands[index]
            if value < 0 { value = 0 }
            if value > 1 { value = 1 }
            targets[index] = value
        }
    }

    func step(dt: CGFloat) {
        var changed = false
        for index in 0..<levels.count {
            let target = isPlaying ? targets[index] : 0
            let rate: CGFloat = target > levels[index] ? 11.0 : 5.0
            let factor = CGFloat(1.0 - exp(-Double(rate) * Double(max(dt, 0.001))))
            let next = levels[index] + (target - levels[index]) * factor
            if abs(next - levels[index]) > 0.0004 { changed = true }
            levels[index] = next

            let value = 0.02 + 0.98 * next
            if abs(value - displayed[index]) > 0.0004 { changed = true }
            displayed[index] = value
        }
        if changed { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width
        let height = bounds.height
        guard width > 4, height > 4 else { return }

        let barWidth = max(1.4, min(3.4, width / CGFloat(barCount * 2 - 1)))
        let gap = (width - barWidth * CGFloat(barCount)) / CGFloat(barCount - 1)

        for index in 0..<barCount {
            let color = colors.isEmpty ? ArtworkPalette.neutral[0] : colors[min(index, colors.count - 1)]
            let barHeight = max(barWidth, height * displayed[index])
            let x = CGFloat(index) * (barWidth + gap)
            let rect = NSRect(x: x, y: (height - barHeight) / 2, width: barWidth, height: barHeight)
            let path = NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2)
            color.setFill()
            path.fill()
        }
    }
}
