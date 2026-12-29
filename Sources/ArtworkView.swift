import AppKit
import QuartzCore

final class ArtworkView: NSView {
    var image: NSImage? {
        didSet { if oldValue !== image { needsDisplay = true } }
    }

    var cornerRadius: CGFloat = 8 {
        didSet { if cornerRadius != oldValue { layer?.cornerRadius = cornerRadius } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.09).cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        if let image = image {
            let target = fillRect(for: image.size, in: bounds)
            image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0)
        } else {
            drawPlaceholder()
        }
    }

    private func fillRect(for size: NSSize, in rect: NSRect) -> NSRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = max(rect.width / size.width, rect.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }

    private func drawPlaceholder() {
        let rect = bounds
        let colors = [
            NSColor(srgbRed: 0.24, green: 0.27, blue: 0.48, alpha: 1.0),
            NSColor(srgbRed: 0.55, green: 0.23, blue: 0.38, alpha: 1.0)
        ]
        if let gradient = NSGradient(colors: colors) {
            gradient.draw(in: rect, angle: -50)
        } else {
            colors[0].setFill()
            NSBezierPath(rect: rect).fill()
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: rect.height * 0.46, weight: .semibold),
            .foregroundColor: NSColor(calibratedWhite: 1.0, alpha: 0.82)
        ]
        let note = NSAttributedString(string: "\u{266B}", attributes: attributes)
        let size = note.size()
        note.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}
