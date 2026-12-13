import AppKit

/// 从专辑封面沿一条对角线取七个点给律动条上色，
/// 再做两次邻近平滑，让七根柱子的颜色彼此接近、过渡平缓。
enum ArtworkPalette {
    static let neutral: [NSColor] = (0..<7).map { _ in NSColor(calibratedWhite: 0.95, alpha: 1.0) }

    static func palette(from image: NSImage?) -> [NSColor] {
        guard let image = image, let colors = extract(from: image) else { return neutral }
        return colors
    }

    private static func extract(from image: NSImage) -> [NSColor]? {
        let side = 32
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            image.draw(
                in: NSRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)),
                from: .zero,
                operation: .copy,
                fraction: 1.0
            )
        }
        NSGraphicsContext.restoreGraphicsState()

        // 沿对角线等距取七个点的颜色（都是封面本身的颜色）
        var samples: [NSColor] = []
        for index in 0..<7 {
            let t = CGFloat(index) / 6.0
            let x = Int((t * CGFloat(side - 1)).rounded())
            let y = Int(((1 - t) * CGFloat(side - 1)).rounded())
            if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                samples.append(color)
            }
        }
        guard samples.count == 7 else { return neutral }

        // 两次邻近平滑，把相邻色拉近，避免出现突兀的跳色
        var smoothed = samples
        for _ in 0..<2 {
            var next = smoothed
            for index in 0..<smoothed.count {
                let left = smoothed[max(0, index - 1)]
                let right = smoothed[min(smoothed.count - 1, index + 1)]
                next[index] = blend(blend(left, smoothed[index], 0.5), right, 0.25)
            }
            smoothed = next
        }

        return smoothed.map { refine($0) }
    }

    private static func blend(_ a: NSColor, _ b: NSColor, _ amount: CGFloat) -> NSColor {
        guard let ca = a.usingColorSpace(.deviceRGB), let cb = b.usingColorSpace(.deviceRGB) else {
            return a
        }
        let t = min(max(amount, 0), 1)
        return NSColor(
            srgbRed: ca.redComponent + (cb.redComponent - ca.redComponent) * t,
            green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * t,
            blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * t,
            alpha: 1.0
        )
    }

    /// 保证在黑色岛上看得清，同时不改变原始色相。
    private static func refine(_ color: NSColor) -> NSColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)

        if saturation < 0.08 {
            return NSColor(calibratedWhite: min(max(brightness, 0.62), 0.96), alpha: 1.0)
        }

        let s = min(max(saturation, 0.35), 0.95)
        let b = min(max(brightness, 0.72), 0.97)
        return NSColor(hue: hue, saturation: s, brightness: b, alpha: 1.0)
    }
}
