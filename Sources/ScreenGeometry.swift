import AppKit

/// 只保存测量值。NSScreen 的 frame 会随显示设置变化，不能用它做前后两次布局的比较。
struct DisplayLayout: Equatable {
    let id: CGDirectDisplayID
    let frame: NSRect
    let scale: CGFloat
    let notchWidth: CGFloat
    let barHeight: CGFloat
    let hasNotch: Bool

    init(id: CGDirectDisplayID, frame: NSRect, scale: CGFloat, safeTop: CGFloat, menuBar: CGFloat,
         measuredWidth: CGFloat?, previous: DisplayLayout?) {
        self.id = id
        self.frame = frame
        self.scale = scale
        // 全屏空间切换时安全区和菜单栏可能同时短暂归零。仅复用同一物理显示器、
        // 同一分辨率和缩放下的上次测量，外接屏重排仍使用新的屏幕坐标。
        let last = previous.flatMap { old in
            old.id == id && old.scale == scale && old.frame.size == frame.size ? old : nil
        }
        if let last = last, safeTop <= 1, last.hasNotch || menuBar <= 1 {
            hasNotch = last.hasNotch
            notchWidth = last.notchWidth
            barHeight = last.barHeight
            return
        }
        hasNotch = safeTop > 1
        if hasNotch, let width = measuredWidth, width > 100, width < 320 {
            notchWidth = width
        } else if hasNotch {
            notchWidth = last.flatMap { $0.hasNotch ? $0.notchWidth : nil } ?? 182
        } else {
            notchWidth = 170
        }
        let baseline = menuBar <= 1 ? (last?.barHeight ?? 0) : menuBar
        barHeight = min(max(safeTop, baseline, 22), 46)
    }
}

struct ScreenGeometry {
    let screen: NSScreen
    let layout: DisplayLayout
    var barHeight: CGFloat { layout.barHeight }
    var notchWidth: CGFloat { layout.notchWidth }

    var metrics: IslandMetrics {
        let top = max(barHeight, 26) + 4
        return IslandMetrics(collapsedWidth: notchWidth + 72, collapsedHeight: barHeight,
                             expandedWidth: 384, expandedHeight: top + 121, contentTop: top)
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number?.uint32Value ?? 0
    }

    static func current(previous: ScreenGeometry? = nil) -> ScreenGeometry? {
        let screens = NSScreen.screens
        guard let first = screens.first else { return nil }
        // 切换前台窗口可能改变 NSScreen.main，优先留在原来的刘海屏。
        let retained = screens.first { displayID($0) == previous?.layout.id }
        let screen = screens.first { $0.safeAreaInsets.top > 1 } ?? retained ?? NSScreen.main ?? first
        var width: CGFloat?
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            width = screen.frame.width - left.width - right.width
        }
        let layout = DisplayLayout(id: displayID(screen), frame: screen.frame,
                                   scale: screen.backingScaleFactor, safeTop: screen.safeAreaInsets.top,
                                   menuBar: screen.frame.maxY - screen.visibleFrame.maxY,
                                   measuredWidth: width, previous: previous?.layout)
        return ScreenGeometry(screen: screen, layout: layout)
    }
}
