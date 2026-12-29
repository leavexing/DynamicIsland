import AppKit

enum Theme {
    static let hairline = NSColor(calibratedWhite: 1.0, alpha: 0.08)

    static let title = NSColor(calibratedWhite: 1.0, alpha: 0.96)
    static let subtitle = NSColor(calibratedWhite: 1.0, alpha: 0.46)

    static let primaryIcon = NSColor(calibratedWhite: 1.0, alpha: 0.95)
    static let secondaryIcon = NSColor(calibratedWhite: 1.0, alpha: 0.40)
    static let accent = NSColor(srgbRed: 0.98, green: 0.36, blue: 0.43, alpha: 1.0)
}

struct IslandMetrics {
    var collapsedWidth: CGFloat
    var collapsedHeight: CGFloat
    var expandedWidth: CGFloat
    var expandedHeight: CGFloat
    var contentTop: CGFloat

    static let fallback = IslandMetrics(
        collapsedWidth: 242,
        collapsedHeight: 32,
        expandedWidth: 384,
        expandedHeight: 162,
        contentTop: 41
    )
}

func clamp01(_ value: CGFloat) -> CGFloat {
    if value < 0 { return 0 }
    if value > 1 { return 1 }
    return value
}

func interpolate(_ from: CGFloat, _ to: CGFloat, _ t: CGFloat) -> CGFloat {
    from + (to - from) * t
}

func smoothStep(_ value: CGFloat) -> CGFloat {
    let t = clamp01(value)
    return t * t * (3 - 2 * t)
}
