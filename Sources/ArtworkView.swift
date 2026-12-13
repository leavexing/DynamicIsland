import AppKit
import QuartzCore
import CoreImage

final class ArtworkView: NSView {
    /// CIContext 创建开销大，全局复用一份。
    private static let blurContext = CIContext(options: [.useSoftwareRenderer: false])

    var image: NSImage? {
        didSet { needsDisplay = true }
    }

    var cornerRadius: CGFloat = 8 {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    /// 切歌时以封面中轴做 3D 翻面：转到侧面时换图，再翻回正面。
    func setImage(_ newImage: NSImage?, animated: Bool) {
        guard animated, image != nil, let layer = layer else {
            image = newImage
            return
        }

        let outDuration: CFTimeInterval = 0.24
        let inDuration: CFTimeInterval = 0.28

        var transform = CATransform3DIdentity
        transform.m34 = -1.0 / 600.0
        let sideways = CATransform3DRotate(transform, .pi / 2, 0, 1, 0)

        let out = CABasicAnimation(keyPath: "transform")
        out.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        out.toValue = NSValue(caTransform3D: sideways)
        out.duration = outDuration
        out.timingFunction = CAMediaTimingFunction(name: .easeIn)
        out.fillMode = .forwards
        out.isRemovedOnCompletion = false
        layer.add(out, forKey: "flipOut")

        DispatchQueue.main.asyncAfter(deadline: .now() + outDuration) { [weak self] in
            guard let self = self, let layer = self.layer else { return }

            self.image = newImage
            layer.removeAnimation(forKey: "flipOut")

            let back = CABasicAnimation(keyPath: "transform")
            back.fromValue = NSValue(caTransform3D: CATransform3DRotate(transform, -.pi / 2, 0, 1, 0))
            back.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            back.duration = inDuration
            back.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(back, forKey: "flipIn")
        }
    }

    private static func blurred(_ image: NSImage, radius: CGFloat) -> NSImage? {
        guard let tiff = image.tiffRepresentation,
              let input = CIImage(data: tiff),
              let filter = CIFilter(name: "CIGaussianBlur") else { return nil }

        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage else { return nil }

        guard let cgImage = ArtworkView.blurContext.createCGImage(output, from: input.extent) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: image.size)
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
