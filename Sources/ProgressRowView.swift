import AppKit

/// 细圆角的播放进度条。
final class ProgressBarView: NSView {
    var fraction: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let height = bounds.height
        guard height > 0.5, bounds.width > 1 else { return }
        let radius = height / 2

        let track = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        NSColor(calibratedWhite: 1.0, alpha: 0.20).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()

        let clamped = min(max(fraction, 0), 1)
        guard clamped > 0.002 else { return }
        let width = max(height, bounds.width * clamped)
        let fill = NSRect(x: 0, y: 0, width: width, height: height)
        NSColor(calibratedWhite: 1.0, alpha: 0.98).setFill()
        NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius).fill()
    }
}

/// 展开时出现在歌名与功能键之间的进度行：已播放时间、进度条、剩余时间。
final class ProgressRowView: NSView {
    private let elapsedLabel = NSTextField(labelWithString: "0:00")
    private let remainingLabel = NSTextField(labelWithString: "-:--")
    private let bar = ProgressBarView(frame: .zero)

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setUp() {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        for label in [elapsedLabel, remainingLabel] {
            label.font = font
            label.textColor = NSColor(calibratedWhite: 1.0, alpha: 0.50)
            label.alignment = .left
            label.maximumNumberOfLines = 1
            label.cell?.usesSingleLineMode = true
        }
        remainingLabel.alignment = .right

        addSubview(elapsedLabel)
        addSubview(remainingLabel)
        addSubview(bar)
    }

    func update(elapsed: Double, duration: Double) {
        let total = max(duration, 0)
        let current = total > 0 ? min(max(elapsed, 0), total) : max(elapsed, 0)
        bar.fraction = total > 0 ? CGFloat(current / total) : 0
        elapsedLabel.stringValue = ProgressRowView.format(current)
        remainingLabel.stringValue = total > 0
            ? "-" + ProgressRowView.format(max(total - current, 0))
            : "-:--"
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let labelWidth: CGFloat = 36
        let gap: CGFloat = 10
        let barHeight: CGFloat = 6
        let maxBarWidth: CGFloat = 220
        let available = bounds.width - labelWidth * 2 - gap * 2
        let barWidth = max(80, min(maxBarWidth, available))
        let total = labelWidth * 2 + gap * 2 + barWidth

        var x = (bounds.width - total) / 2
        elapsedLabel.frame = NSRect(x: x, y: (height - 13) / 2, width: labelWidth, height: 13)
        x += labelWidth + gap
        bar.frame = NSRect(x: x, y: (height - barHeight) / 2, width: barWidth, height: barHeight)
        x += barWidth + gap
        remainingLabel.frame = NSRect(x: x, y: (height - 13) / 2, width: labelWidth, height: 13)
    }
}
