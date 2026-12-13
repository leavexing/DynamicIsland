import AppKit
import QuartzCore
import UniformTypeIdentifiers

final class IslandController: NSObject {
    private let panel = IslandPanel()
    private let islandView = IslandView(frame: NSRect(x: 0, y: 0, width: 266, height: 32))
    private let service = NowPlayingService()
    private let spectrum = SpectrumProvider()

    private var geometry: ScreenGeometry?
    private var timer: Timer?
    private var timerInterval: TimeInterval = 1.0 / 30.0
    private var progress: CGFloat = 0
    private var targetProgress: CGFloat = 0
    private var lastTick: CFTimeInterval = 0
    private var velocity: CGFloat = 0
    private var hoverExitDate: Date?
    private var currentTrack: NowPlayingTrack = .empty
    private var lastTitle = ""
    private var liked = false
    private var shuffleOn = false
    private var spectrumStarted = false
    private var lastHapticDate = Date.distantPast
    private var anchorElapsed: Double = 0
    private var anchorDuration: Double = 0
    private var anchorDate = Date()

    private var isUserClosed: Bool = UserDefaults.standard.bool(forKey: "islandClosed")
    private var closedScrollMonitor: Any?
    private var closedScrollAccum: CGFloat = 0

    private var mediaKnown = false
    private var hasMedia = false
    private var isAutoHidden = false
    private var mediaLostSince: Date?
    private var lastGoodTrackDate = Date.distantPast


    private var isFloating = false
    private var isSnappingBack = false
    private var isDragging = false
    private var dragOffset = NSPoint.zero
    private var frameAnimation: FrameAnimation?

    private var alwaysOnTop: Bool = {
        if UserDefaults.standard.object(forKey: "floatingAlwaysOnTop") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "floatingAlwaysOnTop")
    }()

    private var retreatDuration: Double = {
        let stored = UserDefaults.standard.double(forKey: "retreatDuration")
        let value = stored > 0 ? stored : 1.3
        return min(max(value, 1.0), 2.3)
    }()

    private struct FrameAnimation {
        var from: NSRect
        var to: NSRect
        var start: CFTimeInterval
        var duration: Double
        var grow: Bool
    }

    private var wasMouseDown = false
    private var suppressUntil = Date.distantPast
    private var panelAlpha: CGFloat = 1.0
    private var contentAlpha: CGFloat = 1.0
    private var spaceFadeEnabled = UserDefaults.standard.bool(forKey: "spaceFadeEnabled")
    private var isCloseAnimating = false
    private var closeAnimStart: CFTimeInterval = 0
    private var closeAnimFrom: NSRect = .zero
    private var closeAnimAlpha: CGFloat = 1
    private var closeAnimProgress: CGFloat = 0

    func start() {
        guard let screenGeometry = ScreenGeometry.current() else { return }
        geometry = screenGeometry

        islandView.metrics = screenGeometry.metrics
        islandView.autoresizingMask = [.width, .height]
        panel.contentView = islandView

        islandView.menuBuilder = { [weak self] in self?.buildMenu() ?? NSMenu() }
        islandView.onShuffle = { [weak self] in self?.handleShuffle() }
        islandView.onPrevious = { [weak self] in
            guard let self = self else { return }
            self.performHaptic(.generic)
            self.islandView.animateSkip(direction: -1)
            self.service.previousTrack()
        }
        islandView.onPlayPause = { [weak self] in
            guard let self = self else { return }
            self.performHaptic(.generic)

            self.currentTrack.isPlaying.toggle()
            self.islandView.setOptimisticPlaying(self.currentTrack.isPlaying)
            self.service.togglePlayPause()
        }
        islandView.onNext = { [weak self] in
            guard let self = self else { return }
            self.performHaptic(.generic)
            self.islandView.animateSkip(direction: 1)
            self.service.nextTrack()
        }
        islandView.onFavorite = { [weak self] in self?.handleFavorite() }

        islandView.onSwipe = { [weak self] in
            guard let self = self else { return }
            if self.isUserClosed {
                self.reopenIsland()
            } else {
                self.detachIsland()
            }
        }
        islandView.onSwipeUp = { [weak self] in self?.closeIsland() }
        islandView.onDragBegan = { [weak self] in self?.handleDragBegan() }
        islandView.onDragMoved = { [weak self] in self?.handleDragMoved() }
        islandView.onDragEnded = { [weak self] in self?.handleDragEnded() }

        applyFrame(t: 0)
        panel.orderFrontRegardless()

        service.onChange = { [weak self] track in
            self?.handle(track: track)
        }
        service.onProgress = { [weak self] elapsed, duration in
            self?.handleProgress(elapsed: elapsed, duration: duration)
        }
        service.start()

        spectrum.onBands = { [weak self] bands in
            self?.islandView.setBands(bands)
        }

        if isUserClosed {
            applyClosedPresentation()
        }


        restartTimer(interval: 1.0 / 30.0)
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        removeClosedScrollMonitor()
        timer?.invalidate()
        timer = nil
        service.stop()
        spectrum.stop()
    }

    func reposition() {
        guard let screenGeometry = ScreenGeometry.current() else { return }
        geometry = screenGeometry
        islandView.metrics = screenGeometry.metrics
        if isUserClosed {
            applyClosedPresentation()
            return
        }
        guard !isFloating else { return }
        applyFrame(t: progress)
        panel.orderFrontRegardless()
    }

    // MARK: - 音乐状态

    private func handle(track: NowPlayingTrack) {
        mediaKnown = true

        // 切换播放器时，系统会短暂回报“没有曲目”，这里忽略这种几秒内的空档，
        // 否则岛会先清空封面、再重新出现，看起来就是闪一下。
        if track.isEmpty {
            let age = Date().timeIntervalSince(lastGoodTrackDate)
            if !currentTrack.isEmpty && age < 4.0 {
                return
            }
        } else {
            lastGoodTrackDate = Date()
        }

        let hadMedia = hasMedia
        hasMedia = !track.isEmpty

        if hasMedia {
            mediaLostSince = nil
        } else if mediaLostSince == nil {
            mediaLostSince = Date()
        }

        if !hasMedia && isFloating {
            snapBack()
        }

        if hasMedia && !hadMedia {
            // 只标记为需要显示，交给淡入曲线处理，避免瞬间跳到全不透明产生闪动。
            isAutoHidden = false
            panel.ignoresMouseEvents = false
        }

        if track.isPlaying && !spectrumStarted {
            spectrumStarted = true
            spectrum.start()
        }

        lastTitle = track.title
        currentTrack = track
        shuffleOn = track.shuffleEnabled
        liked = track.favorited

        anchorElapsed = track.elapsed
        anchorDuration = track.duration
        anchorDate = Date()

        islandView.update(track: track, liked: liked)
        islandView.setShuffleActive(shuffleOn)
    }

    private func handleProgress(elapsed: Double, duration: Double) {
        if duration > 0, anchorDuration <= 0 || abs(duration - anchorDuration) > 0.5 {
            anchorDuration = duration
        }

        let expected = anchorElapsed + (currentTrack.isPlaying ? Date().timeIntervalSince(anchorDate) : 0)
        if elapsed > 0.5, abs(elapsed - expected) > 1.5 {
            anchorElapsed = elapsed
            anchorDate = Date()
        }

        islandView.updatePlayback(elapsed: max(expected, elapsed), duration: anchorDuration)
    }

    // MARK: - 状态栏让位

    private var isSuppressed: Bool { Date() < suppressUntil }

    private func updateMenuBarSuppression() {
        let down = (NSEvent.pressedMouseButtons & 1) != 0
        if down && !wasMouseDown, let geo = geometry {
            let mouse = NSEvent.mouseLocation
            let inMenuBar = mouse.y > geo.screen.frame.maxY - geo.barHeight - 4
            if inMenuBar && !panel.frame.contains(mouse) {
                suppressUntil = Date().addingTimeInterval(retreatDuration)
            }
        }
        wasMouseDown = down
    }

    /// 空间切换后淡入（默认关闭，可在右键菜单开启）。
    @objc private func spaceDidChange() {
        guard spaceFadeEnabled, !isUserClosed else { return }
        contentAlpha = 0
        islandView.alphaValue = 0
        restartTimer(interval: 1.0 / 60.0)
    }

    private func updateContentAlpha(delta: CFTimeInterval) {
        guard contentAlpha < 0.999 else { return }
        let factor = CGFloat(min(1.0, delta * 8.5))
        contentAlpha += (1 - contentAlpha) * factor
        if 1 - contentAlpha < 0.004 { contentAlpha = 1 }
        islandView.alphaValue = contentAlpha
    }

    private func updatePanelAlpha(delta: CFTimeInterval) {
        let target: CGFloat = (isSuppressed || isAutoHidden) ? 0 : 1
        // 淡出快一点、渐显慢一点，看起来更自然。
        let speed: CGFloat = target == 0 ? 11.0 : 6.0
        let factor = CGFloat(min(1.0, delta * Double(speed)))
        panelAlpha += (target - panelAlpha) * factor
        if abs(target - panelAlpha) < 0.002 {
            panelAlpha = target
        }
        if abs(panel.alphaValue - panelAlpha) > 0.002 {
            panel.alphaValue = panelAlpha
        }
    }

    private func handleShuffle() {
        let next = !shuffleOn
        shuffleOn = next
        performHaptic(.generic)
        islandView.setShuffleActive(next)
        service.setShuffle(next)
    }

    private func handleFavorite() {
        let next = !liked
        liked = next
        performHaptic(.generic)
        islandView.update(track: currentTrack, liked: next)
        service.setFavorite(next)
    }

    // MARK: - 关闭 / 重新启用

    private func closeIsland() {
        guard !isUserClosed, !isCloseAnimating else { return }
        isUserClosed = true
        UserDefaults.standard.set(true, forKey: "islandClosed")

        guard geometry != nil else {
            applyClosedPresentation()
            return
        }

        isFloating = false
        isDragging = false
        frameAnimation = nil
        hoverExitDate = nil
        velocity = 0
        islandView.isFloating = false

        isCloseAnimating = true
        closeAnimStart = CACurrentMediaTime()
        closeAnimFrom = panel.frame
        closeAnimAlpha = panel.alphaValue
        closeAnimProgress = progress
        targetProgress = 0
        performHaptic(.generic)
    }

    private func closedHotZone() -> NSRect? {
        guard let geo = geometry else { return nil }
        let notchWidth = max(60, geo.notchWidth)
        return NSRect(
            x: geo.screen.frame.midX - notchWidth / 2,
            y: geo.screen.frame.maxY - geo.barHeight,
            width: notchWidth,
            height: geo.barHeight
        )
    }

    private func updateCloseAnimation(now: CFTimeInterval) {
        guard let target = closedHotZone() else {
            isCloseAnimating = false
            applyClosedPresentation()
            return
        }

        let duration = 0.32
        let raw = min(max((now - closeAnimStart) / duration, 0), 1)
        let eased = CGFloat(raw * raw * raw)

        let rect = NSRect(
            x: interpolate(closeAnimFrom.minX, target.minX, eased),
            y: interpolate(closeAnimFrom.minY, target.minY, eased),
            width: interpolate(closeAnimFrom.width, target.width, eased),
            height: interpolate(closeAnimFrom.height, target.height, eased)
        )
        panel.setFrame(rect, display: true)

        let fade = 1 - CGFloat(raw)
        panel.alphaValue = closeAnimAlpha * fade * fade
        panelAlpha = panel.alphaValue

        progress = closeAnimProgress * (1 - eased)
        islandView.progress = progress
        islandView.layoutSubtreeIfNeeded()

        if raw >= 1 {
            isCloseAnimating = false
            progress = 0
            applyClosedPresentation()
        }
    }

    private func reopenIsland() {
        guard isUserClosed else { return }
        isUserClosed = false
        UserDefaults.standard.set(false, forKey: "islandClosed")
        removeClosedScrollMonitor()
        isCloseAnimating = false
        isFloating = false
        isDragging = false
        frameAnimation = nil
        velocity = 0
        islandView.isFloating = false
        islandView.isClosed = false
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panelAlpha = 0
        panel.alphaValue = 0
        panelAlpha = 0
        panel.ignoresMouseEvents = false
        progress = 0
        targetProgress = 0
        islandView.progress = 0
        contentAlpha = 0
        islandView.alphaValue = 0
        applyFrame(t: 0)
        islandView.layoutSubtreeIfNeeded()
        performHaptic(.alignment)
    }

    private func installClosedScrollMonitor() {
        guard closedScrollMonitor == nil else { return }
        closedScrollAccum = 0
        closedScrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handleClosedScroll(event)
        }
    }

    private func removeClosedScrollMonitor() {
        if let monitor = closedScrollMonitor {
            NSEvent.removeMonitor(monitor)
            closedScrollMonitor = nil
        }
        closedScrollAccum = 0
    }

    /// 关闭状态下，指针在刘海附近双指下滑即可唤醒。
    private func handleClosedScroll(_ event: NSEvent) {
        guard isUserClosed, let geo = geometry else { return }

        let mouse = NSEvent.mouseLocation
        let topBand = geo.screen.frame.maxY - 80
        guard mouse.y > topBand else {
            closedScrollAccum = 0
            return
        }

        let halfWidth = max(70, geo.notchWidth / 2 + 24)
        guard abs(mouse.x - geo.screen.frame.midX) < halfWidth else {
            closedScrollAccum = 0
            return
        }

        let deltaY = event.scrollingDeltaY
        if abs(deltaY) < 0.5 {
            closedScrollAccum = 0
            return
        }

        closedScrollAccum += deltaY
        if closedScrollAccum > 28 {
            closedScrollAccum = 0
            reopenIsland()
        } else if closedScrollAccum < -28 {
            closedScrollAccum = 0
        }
    }

    /// 关闭后窗口只占物理刘海那一小块，既不挡状态栏图标，又能接收手势。
    private func applyClosedPresentation() {
        guard let geo = geometry else { return }
        islandView.isClosed = true
        islandView.progress = 0
        panel.alphaValue = 0
        panelAlpha = 0
        panel.ignoresMouseEvents = false

        let frame = closedHotZone() ?? NSRect(
            x: geo.screen.frame.midX - 90,
            y: geo.screen.frame.maxY - geo.barHeight,
            width: 180,
            height: geo.barHeight
        )
        panel.setFrame(frame, display: true)
        islandView.layoutSubtreeIfNeeded()
        installClosedScrollMonitor()
    }

    // MARK: - 脱离 / 吸附

    private func anchoredFrame(t: CGFloat) -> NSRect {
        guard let geo = geometry else { return panel.frame }
        let m = geo.metrics
        let width = interpolate(m.collapsedWidth, m.expandedWidth, t)
        let height = interpolate(m.collapsedHeight, m.expandedHeight, t)
        return NSRect(
            x: geo.screen.frame.midX - width / 2,
            y: geo.screen.frame.maxY - height,
            width: width,
            height: height
        )
    }

    private func easeOutCubic(_ value: CGFloat) -> CGFloat {
        1 - pow(1 - clamp01(value), 3)
    }

    private func detachIsland() {
        guard !isFloating, let geo = geometry else { return }

        isFloating = true
        isSnappingBack = false
        isDragging = false
        suppressUntil = .distantPast
        panelAlpha = 1
        hoverExitDate = nil
        velocity = 0
        islandView.isFloating = true
        panel.ignoresMouseEvents = false
        applyFloatingLevel()

        let scale = IslandView.floatingScale
        let size = NSSize(width: geo.metrics.expandedWidth * scale, height: 140 * scale)
        let menuGap: CGFloat = 43
        let mouse = NSEvent.mouseLocation
        var x = mouse.x - size.width / 2
        var y = mouse.y - size.height / 2 - 6
        x = min(max(x, geo.screen.frame.minX + 10), geo.screen.frame.maxX - size.width - 10)
        y = min(max(y, geo.screen.frame.minY + 10), geo.screen.frame.maxY - menuGap - size.height)

        let target = NSRect(x: x, y: y, width: size.width, height: size.height)
        frameAnimation = FrameAnimation(
            from: panel.frame,
            to: target,
            start: CACurrentMediaTime(),
            duration: 0.34,
            grow: true
        )
        performHaptic(.alignment)
        panel.orderFrontRegardless()
    }

    private func applyFloatingLevel() {
        panel.isFloatingPanel = alwaysOnTop
        panel.level = alwaysOnTop ? .statusBar : .normal
    }

    private func handleDragBegan() {
        guard isFloating else { return }
        isDragging = true
        isSnappingBack = false
        frameAnimation = nil
        let mouse = NSEvent.mouseLocation
        dragOffset = NSPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
    }

    private func handleDragMoved() {
        guard isFloating, isDragging, let geo = geometry else { return }
        let mouse = NSEvent.mouseLocation
        var x = mouse.x - dragOffset.x
        var y = mouse.y - dragOffset.y
        x = min(max(x, geo.screen.frame.minX), geo.screen.frame.maxX - panel.frame.width)
        y = min(max(y, geo.screen.frame.minY), geo.screen.frame.maxY - 43 - panel.frame.height)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func handleDragEnded() {
        guard isFloating, isDragging else { return }
        isDragging = false

        let collapsed = anchoredFrame(t: 0)
        let dx = abs(panel.frame.midX - collapsed.midX)
        let dy = abs(panel.frame.maxY - collapsed.maxY)
        if dx < 50 && dy < 60 {
            snapBack()
        }
    }

    private func snapBack() {
        guard isFloating, !isSnappingBack else { return }
        isSnappingBack = true
        isDragging = false
        let collapsed = anchoredFrame(t: 0)
        frameAnimation = FrameAnimation(
            from: panel.frame,
            to: collapsed,
            start: CACurrentMediaTime(),
            duration: 0.34,
            grow: false
        )
        performHaptic(.levelChange)
    }

    private func finishSnapBack() {
        panel.isFloatingPanel = true
        panel.level = .statusBar
        isFloating = false
        isSnappingBack = false
        islandView.isFloating = false
        progress = 0
        targetProgress = 0
        velocity = 0
        panelAlpha = 1
        islandView.progress = 0
        applyFrame(t: 0)
    }

    // MARK: - 动画驱动

    private func restartTimer(interval: TimeInterval) {
        timer?.invalidate()
        let newTimer = Timer(
            timeInterval: interval,
            target: self,
            selector: #selector(tick),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
        timerInterval = interval
        lastTick = CACurrentMediaTime()
    }

    private func adjustTimerIfNeeded() {
        let desired: TimeInterval
        if progress != targetProgress || frameAnimation != nil || isDragging || isCloseAnimating || contentAlpha < 0.999 {
            desired = 1.0 / 60.0
        } else if currentTrack.isPlaying {
            desired = 1.0 / 60.0
        } else {
            desired = 1.0 / 30.0
        }
        if abs(desired - timerInterval) > 0.001 {
            restartTimer(interval: desired)
        }
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        var delta = now - lastTick
        lastTick = now
        if delta < 0 { delta = 0 }
        if delta > 0.25 { delta = 0.25 }

        if isCloseAnimating {
            updateCloseAnimation(now: now)
            updateContentAlpha(delta: delta)
            islandView.stepAnimation(dt: CGFloat(delta))
            adjustTimerIfNeeded()
            return
        }

        if isUserClosed {
            if progress != 0 {
                progress = 0
                targetProgress = 0
                velocity = 0
                islandView.progress = 0
            }
            updateContentAlpha(delta: delta)
            islandView.stepAnimation(dt: CGFloat(delta))
            if anchorDuration > 0 {
                let live = anchorElapsed + (currentTrack.isPlaying ? Date().timeIntervalSince(anchorDate) : 0)
                islandView.updatePlayback(elapsed: live, duration: anchorDuration)
            }
            adjustTimerIfNeeded()
            return
        }

        // 无曲目持续 1.2 秒后自动淡出隐藏；有音乐时再回来。
        let mediaGoneFor = mediaLostSince.map { Date().timeIntervalSince($0) } ?? 0
        let shouldHide = mediaKnown && !hasMedia && !isFloating && mediaGoneFor > 1.2
        if shouldHide != isAutoHidden {
            isAutoHidden = shouldHide
            if shouldHide {
                hoverExitDate = nil
                panel.ignoresMouseEvents = true
            } else {
                panel.ignoresMouseEvents = false
            }
        }

        if !isFloating {
            updateMenuBarSuppression()
        }
        updatePanelAlpha(delta: delta)

        if isFloating {
            // 浮动时不处理悬停。
        } else if isSuppressed || isAutoHidden {
            hoverExitDate = nil
            if targetProgress != 0 {
                beginAnimation(to: 0)
            }
        } else {
            updateExpansionTarget()
        }

        let step = CGFloat(min(delta, 1.0 / 30.0))
        if !isFloating, abs(targetProgress - progress) > 0.0005 || abs(velocity) > 0.005 {
            let stiffness: CGFloat = targetProgress > progress ? 175 : 245
            let damping: CGFloat = 23
            let acceleration = (targetProgress - progress) * stiffness - velocity * damping
            velocity += acceleration * step
            progress += velocity * step

            if progress < 0 {
                progress = 0
                velocity = 0
            }
            if progress > 1.03 {
                progress = 1.03
                velocity = 0
            }

            if abs(targetProgress - progress) < 0.002, abs(velocity) < 0.02 {
                progress = targetProgress
                velocity = 0
            }
            applyFrame(t: progress)
        }

        if let animation = frameAnimation {
            let raw = min(max((now - animation.start) / animation.duration, 0), 1)
            let eased = easeOutCubic(CGFloat(raw))
            let rect = NSRect(
                x: interpolate(animation.from.minX, animation.to.minX, eased),
                y: interpolate(animation.from.minY, animation.to.minY, eased),
                width: interpolate(animation.from.width, animation.to.width, eased),
                height: interpolate(animation.from.height, animation.to.height, eased)
            )
            panel.setFrame(rect, display: true)

            if animation.grow {
                progress = eased
                targetProgress = eased
                islandView.progress = eased
                islandView.layoutSubtreeIfNeeded()
            }

            if raw >= 1 {
                frameAnimation = nil
                if isSnappingBack {
                    finishSnapBack()
                } else if isFloating {
                    progress = 1
                    targetProgress = 1
                    islandView.progress = 1
                    islandView.layoutSubtreeIfNeeded()
                }
            }
        }

        updateContentAlpha(delta: delta)
        islandView.stepAnimation(dt: CGFloat(delta))

        if progress > 0.05 && anchorDuration > 0 {
            let live = anchorElapsed + (currentTrack.isPlaying ? Date().timeIntervalSince(anchorDate) : 0)
            islandView.updatePlayback(elapsed: live, duration: anchorDuration)
        }

        adjustTimerIfNeeded()
    }

    private func updateExpansionTarget() {
        let mouse = NSEvent.mouseLocation
        var inside = panel.frame.contains(mouse)
        if progress > 0.4 {
            inside = panel.frame.insetBy(dx: -8, dy: -8).contains(mouse)
        }

        if inside {
            hoverExitDate = nil
            if targetProgress != 1 {
                beginAnimation(to: 1)
                performHaptic(.alignment)
            }
        } else {
            if hoverExitDate == nil {
                hoverExitDate = Date()
            }
            if let exitDate = hoverExitDate,
               Date().timeIntervalSince(exitDate) > 0.20,
               targetProgress != 0 {
                beginAnimation(to: 0)
                performHaptic(.levelChange)
            }
        }
    }

    private func beginAnimation(to target: CGFloat) {
        targetProgress = target
    }

    private func performHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        let now = Date()
        guard now.timeIntervalSince(lastHapticDate) > 0.12 else { return }
        lastHapticDate = now
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    private func applyFrame(t: CGFloat) {
        guard let screenGeometry = geometry, !isUserClosed else { return }

        // 贴合状态下永远压在菜单栏层级，避免被其它窗口盖住。
        if !isFloating {
            if !panel.isFloatingPanel { panel.isFloatingPanel = true }
            if panel.level != .statusBar { panel.level = .statusBar }
        }
        let metrics = screenGeometry.metrics
        let width = interpolate(metrics.collapsedWidth, metrics.expandedWidth, t)
        let height = interpolate(metrics.collapsedHeight, metrics.expandedHeight, t)
        let frame = NSRect(
            x: screenGeometry.screen.frame.midX - width / 2,
            y: screenGeometry.screen.frame.maxY - height,
            width: width,
            height: height
        )
        panel.setFrame(frame, display: true)

        let shouldIgnoreMouse = t < 0.03
        if panel.ignoresMouseEvents != shouldIgnoreMouse {
            panel.ignoresMouseEvents = shouldIgnoreMouse
        }

        islandView.progress = t
        islandView.layoutSubtreeIfNeeded()
        islandView.displayIfNeeded()
    }

    // MARK: - 右键菜单

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        let rhythmItem = NSMenuItem(
            title: spectrum.isLive ? "律动来源：实时频谱" : "律动来源：呼吸动效",
            action: nil,
            keyEquivalent: ""
        )
        rhythmItem.isEnabled = false
        menu.addItem(rhythmItem)

        let retryItem = NSMenuItem(
            title: "重新连接实时频谱",
            action: #selector(menuReconnectSpectrum),
            keyEquivalent: ""
        )
        retryItem.target = self
        menu.addItem(retryItem)
        menu.addItem(.separator())

        let musicItem = NSMenuItem(title: "打开 Apple Music", action: #selector(menuOpenMusic), keyEquivalent: "")
        musicItem.target = self
        menu.addItem(musicItem)

        let alignItem = NSMenuItem(title: "重新对齐到刘海", action: #selector(menuReposition), keyEquivalent: "")
        alignItem.target = self
        menu.addItem(alignItem)

        let retreatItem = NSMenuItem(title: "让位时间", action: nil, keyEquivalent: "")
        let retreatMenu = NSMenu()
        for step in 10...23 {
            let value = Double(step) / 10.0
            let item = NSMenuItem(
                title: String(format: "%.1f 秒", value),
                action: #selector(menuSelectRetreat(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = value
            item.state = abs(value - retreatDuration) < 0.05 ? .on : .off
            retreatMenu.addItem(item)
        }
        retreatItem.submenu = retreatMenu
        menu.addItem(retreatItem)

        let fadeItem = NSMenuItem(
            title: "空间切换渐显",
            action: #selector(menuToggleSpaceFade),
            keyEquivalent: ""
        )
        fadeItem.target = self
        fadeItem.state = spaceFadeEnabled ? .on : .off
        menu.addItem(fadeItem)

        let topItem = NSMenuItem(
            title: "浮动时始终置顶",
            action: #selector(menuToggleAlwaysOnTop),
            keyEquivalent: ""
        )
        topItem.target = self
        topItem.state = alwaysOnTop ? .on : .off
        menu.addItem(topItem)


        menu.addItem(.separator())

        let versionItem = NSMenuItem(title: "灵动岛 5.20", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出灵动岛", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func menuToggleSpaceFade() {
        spaceFadeEnabled.toggle()
        UserDefaults.standard.set(spaceFadeEnabled, forKey: "spaceFadeEnabled")
        if !spaceFadeEnabled {
            contentAlpha = 1
            islandView.alphaValue = 1
        }
    }

    @objc private func menuToggleAlwaysOnTop() {
        alwaysOnTop.toggle()
        UserDefaults.standard.set(alwaysOnTop, forKey: "floatingAlwaysOnTop")
        if isFloating {
            applyFloatingLevel()
        }
    }

    @objc private func menuSelectRetreat(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        retreatDuration = min(max(value, 1.0), 2.3)
        UserDefaults.standard.set(retreatDuration, forKey: "retreatDuration")
    }

    @objc private func menuReconnectSpectrum() {
        spectrum.restart()
        spectrumStarted = true
    }

    @objc private func menuOpenMusic() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Music.app"))
    }

    @objc private func menuReposition() {
        if isFloating {
            snapBack()
        } else {
            reposition()
        }
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}
