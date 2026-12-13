import AppKit

/// 负责找到“带刘海”的那块屏幕，并算出与刘海严丝合缝的几何尺寸。
struct ScreenGeometry {
    let screen: NSScreen
    let notchWidth: CGFloat
    let barHeight: CGFloat
    let hasNotch: Bool

    var collapsedWidth: CGFloat { notchWidth + 72 }
    var collapsedHeight: CGFloat { barHeight }
    var contentTop: CGFloat { max(barHeight, 26) + 4 }
    var expandedWidth: CGFloat { 384 }
    var expandedHeight: CGFloat { contentTop + 121 }

    var metrics: IslandMetrics {
        IslandMetrics(
            collapsedWidth: collapsedWidth,
            collapsedHeight: collapsedHeight,
            expandedWidth: expandedWidth,
            expandedHeight: expandedHeight,
            contentTop: contentTop
        )
    }

    /// 全屏空间里 safeAreaInsets 会临时变 0，几何值突变会让岛跳一下，这里缓存首次测量值。
    private static var cachedBarHeight: [String: CGFloat] = [:]
    private static var cachedNotchWidth: [String: CGFloat] = [:]

    static func current() -> ScreenGeometry? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }

        var notched: (screen: NSScreen, width: CGFloat, safeTop: CGFloat)?
        for screen in screens {
            let safeTop = screen.safeAreaInsets.top
            if safeTop > 1.0 {
                var width: CGFloat = 182
                if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
                    let computed = screen.frame.width - left.width - right.width
                    if computed > 100 && computed < 320 {
                        width = computed
                    }
                }
                notched = (screen, width, safeTop)
                break
            }
        }

        let screen: NSScreen
        let notch: CGFloat
        let safeTop: CGFloat
        if let notched = notched {
            screen = notched.screen
            notch = notched.width
            safeTop = notched.safeTop
        } else {
            guard let main = NSScreen.main ?? screens.first else { return nil }
            screen = main
            notch = 170
            safeTop = 0
        }

        let menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
        var height = max(safeTop, menuBarHeight)
        height = min(max(height, 22), 46)

        let key = screen.localizedName
        var finalHeight = height
        var finalNotch = notch

        if let cachedHeight = cachedBarHeight[key], cachedHeight - height > 4 {
            finalHeight = cachedHeight
            if let cachedNotch = cachedNotchWidth[key] { finalNotch = cachedNotch }
        } else {
            cachedBarHeight[key] = height
            if safeTop > 1.0 { cachedNotchWidth[key] = notch }
        }

        return ScreenGeometry(
            screen: screen,
            notchWidth: finalNotch,
            barHeight: finalHeight,
            hasNotch: safeTop > 1.0 || finalHeight > height + 4
        )
    }
}
