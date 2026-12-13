import AppKit

/// 整块“岛”的绘制与布局。贴合时上沿直角贴住屏幕顶部，下沿为圆角。
final class IslandView: NSView {
    var metrics: IslandMetrics = .fallback {
        didSet {
            needsLayout = true
            needsDisplay = true
        }
    }

    /// 0 = 收起，1 = 展开。
    var progress: CGFloat = 0 {
        didSet {
            needsLayout = true
            needsDisplay = true
        }
    }

    /// 脱离刘海后的整体缩放，让浮动岛比展开态小一圈。
    static let floatingScale: CGFloat = 0.86

    /// 脱离刘海后的自由形态：四角圆角、内容按浮动布局。
    var isFloating: Bool = false {
        didSet {
            needsLayout = true
            needsDisplay = true
        }
    }

    /// 用户手动关闭后，只保留刘海区域用于唤醒。
    var isClosed: Bool = false {
        didSet {
            needsLayout = true
            needsDisplay = true
        }
    }

    var onSwipe: (() -> Void)?
    var onSwipeUp: (() -> Void)?
    var menuBuilder: (() -> NSMenu)?
    var onShuffle: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onNext: (() -> Void)?
    var onFavorite: (() -> Void)?

    private let artworkView = ArtworkView(frame: .zero)
    private let titleLabel = NSTextField(labelWithString: "")
    private let artistLabel = NSTextField(labelWithString: "")
    private let waveformView = WaveformView(frame: .zero)
    private let progressRow = ProgressRowView(frame: .zero)
    private let shuffleButton = IslandButton(symbol: "shuffle", pointSize: 17, tint: Theme.secondaryIcon)
    private let previousButton = IslandButton(symbol: "backward.fill", pointSize: 22, tint: Theme.primaryIcon)
    private let playButton = IslandButton(symbol: "play.fill", pointSize: 27, tint: Theme.primaryIcon)
    private let nextButton = IslandButton(symbol: "forward.fill", pointSize: 22, tint: Theme.primaryIcon)
    private let favoriteButton = IslandButton(symbol: "heart", pointSize: 17, tint: Theme.secondaryIcon)

    private var shuffleActive = false
    private var scrollAccum: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        // 窗口尺寸变化时立刻重绘，而不是拉伸上一帧的位图。
        layerContentsRedrawPolicy = .duringViewResize
        layer?.isOpaque = false
        setUpSubviews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var allButtons: [IslandButton] {
        [shuffleButton, previousButton, playButton, nextButton, favoriteButton]
    }

    private var layoutTop: CGFloat {
        isFloating ? 12 : metrics.contentTop
    }

    private func setUpSubviews() {
        addSubview(artworkView)
        addSubview(titleLabel)
        addSubview(artistLabel)
        addSubview(waveformView)
        addSubview(progressRow)

        titleLabel.font = NSFont.systemFont(ofSize: 14.5, weight: .medium)
        titleLabel.textColor = Theme.title
        titleLabel.alignment = .left
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.usesSingleLineMode = true
        titleLabel.alphaValue = 0

        artistLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        artistLabel.textColor = Theme.subtitle
        artistLabel.alignment = .left
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.maximumNumberOfLines = 1
        artistLabel.cell?.usesSingleLineMode = true
        artistLabel.alphaValue = 0

        for button in allButtons {
            button.alphaValue = 0
            button.isHidden = true
            button.acceptsInput = false
            addSubview(button)
        }

        shuffleButton.onClick = { [weak self] in self?.onShuffle?() }
        previousButton.onClick = { [weak self] in self?.onPrevious?() }
        playButton.onClick = { [weak self] in self?.onPlayPause?() }
        nextButton.onClick = { [weak self] in self?.onNext?() }
        favoriteButton.onClick = { [weak self] in self?.onFavorite?() }

        update(track: NowPlayingTrack.empty, liked: false)
    }

    // MARK: - 数据

    func update(track: NowPlayingTrack, liked: Bool) {
        if track.isEmpty {
            titleLabel.stringValue = "未在播放"
            artistLabel.stringValue = "在 Apple Music 里播放一首歌"
        } else {
            titleLabel.stringValue = track.title
            artistLabel.stringValue = track.artist.isEmpty
                ? (track.album.isEmpty ? "未知艺术家" : track.album)
                : track.artist
        }

        let previousArt = artworkView.image
        let animated = track.artwork != nil && previousArt != nil && track.artwork !== previousArt
        artworkView.setImage(track.artwork, animated: animated)

        waveformView.colors = ArtworkPalette.palette(from: track.artwork)
        waveformView.isPlaying = track.isPlaying
        playButton.setSymbol(track.isPlaying ? "pause.fill" : "play.fill")
        favoriteButton.setSymbol(liked ? "heart.fill" : "heart")
        favoriteButton.setTint(liked ? Theme.accent : Theme.secondaryIcon)
        shuffleButton.setTint(shuffleActive ? Theme.accent : Theme.secondaryIcon)
    }

    func setShuffleActive(_ active: Bool) {
        shuffleActive = active
        shuffleButton.setTint(active ? Theme.accent : Theme.secondaryIcon)
    }

    /// 点播放键时先本地翻转，等播放器状态回来再校正。
    func setOptimisticPlaying(_ playing: Bool) {
        waveformView.isPlaying = playing
        playButton.setSymbolAnimated(playing ? "pause.fill" : "play.fill")
    }

    /// 上一首 -1、下一首 +1：对应按钮的图标滑动淡出。
    func animateSkip(direction: CGFloat) {
        if direction < 0 {
            previousButton.playSlide(direction: -1)
        } else {
            nextButton.playSlide(direction: 1)
        }
    }

    func updatePlayback(elapsed: Double, duration: Double) {
        progressRow.update(elapsed: elapsed, duration: duration)
    }

    func setBands(_ bands: [CGFloat]) {
        waveformView.setBands(bands)
    }

    func stepAnimation(dt: CGFloat) {
        waveformView.step(dt: dt)
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        if isClosed {
            NSColor.black.setFill()
            NSBezierPath(rect: bounds).fill()
            return
        }

        let t = clamp01(progress)
        let radius = isFloating
            ? 26 * IslandView.floatingScale
            : interpolate(10, 26, t)

        let path: NSBezierPath
        if isFloating {
            path = NSBezierPath(
                roundedRect: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height),
                xRadius: radius,
                yRadius: radius
            )
        } else {
            // 上沿直角、下沿圆角：把圆角矩形整体上移一个半径，被窗口顶端裁掉。
            let body = NSRect(x: 0, y: -radius - 1, width: bounds.width, height: bounds.height + radius + 1)
            path = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
        }

        guard t > 0.02 || isFloating else {
            NSColor.black.setFill()
            path.fill()
            return
        }

        let bottomColor = NSColor(calibratedWhite: 0.012 + 0.030 * t, alpha: 1.0)
        if let gradient = NSGradient(starting: bottomColor, ending: NSColor.black) {
            gradient.draw(in: path, angle: 90)
        } else {
            NSColor.black.setFill()
            path.fill()
        }
    }

    // MARK: - 布局

    override func layout() {
        super.layout()

        if isFloating {
            layoutFloating()
            return
        }
        updateFonts(scale: 1)

        let t = clamp01(progress)
        let width = bounds.width
        let m = metrics

        let artSize = interpolate(22, 46, t)
        let artCenterX = interpolate(17, 39, t)
        let artCenterY = interpolate(m.collapsedHeight / 2, layoutTop + 20, t)
        artworkView.frame = NSRect(
            x: artCenterX - artSize / 2,
            y: artCenterY - artSize / 2,
            width: artSize,
            height: artSize
        )
        artworkView.cornerRadius = max(4, artSize * 0.24)

        let waveWidth = interpolate(26, 48, t)
        let waveHeight = interpolate(18, 30, t)
        let waveCenterX = width - interpolate(22, 36, t)
        let waveCenterY = interpolate(m.collapsedHeight / 2, layoutTop + 13, t)
        waveformView.frame = NSRect(
            x: waveCenterX - waveWidth / 2,
            y: waveCenterY - waveHeight / 2,
            width: waveWidth,
            height: waveHeight
        )

        let textX: CGFloat = 74
        let textWidth = max(30, waveformView.frame.minX - 12 - textX)
        titleLabel.frame = NSRect(x: textX, y: layoutTop + 3, width: textWidth, height: 20)
        artistLabel.frame = NSRect(x: textX, y: layoutTop + 24, width: textWidth, height: 16)

        let textAlpha = clamp01((t - 0.42) / 0.58)
        titleLabel.alphaValue = textAlpha
        artistLabel.alphaValue = textAlpha

        let sizes: [CGFloat] = [35, 40, 48, 40, 35]
        let gap: CGFloat = 18
        let totalWidth = sizes.reduce(0, +) + gap * CGFloat(sizes.count - 1)
        var x = (width - totalWidth) / 2
        let rowCenterY = layoutTop + 96
        let controlsAlpha = clamp01((t - 0.50) / 0.50)

        progressRow.frame = NSRect(x: 16, y: layoutTop + 50, width: max(0, width - 32), height: 16)
        progressRow.alphaValue = controlsAlpha
        progressRow.isHidden = controlsAlpha < 0.12

        let buttons = allButtons
        for index in 0..<buttons.count {
            let button = buttons[index]
            let size = sizes[index]
            button.frame = NSRect(x: x, y: rowCenterY - size / 2, width: size, height: size)
            button.alphaValue = controlsAlpha
            button.isHidden = controlsAlpha < 0.12
            button.acceptsInput = controlsAlpha > 0.05
            x += size + gap
        }
    }

    private func layoutFloating() {
        let s = IslandView.floatingScale
        let width = bounds.width

        let artSize = 46 * s
        artworkView.frame = NSRect(x: 16 * s, y: 14 * s, width: artSize, height: artSize)
        artworkView.cornerRadius = max(4, artSize * 0.24)

        let waveWidth = 48 * s
        let waveHeight = 30 * s
        waveformView.frame = NSRect(
            x: width - 12 * s - waveWidth,
            y: 30 * s - waveHeight / 2,
            width: waveWidth,
            height: waveHeight
        )

        let textX = 74 * s
        let textWidth = max(40, waveformView.frame.minX - 12 * s - textX)
        titleLabel.frame = NSRect(x: textX, y: 15 * s, width: textWidth, height: 20 * s)
        artistLabel.frame = NSRect(x: textX, y: 36 * s, width: textWidth, height: 16 * s)
        titleLabel.alphaValue = 1
        artistLabel.alphaValue = 1

        progressRow.frame = NSRect(x: 16 * s, y: 62 * s, width: width - 32 * s, height: 16 * s)
        progressRow.alphaValue = 1
        progressRow.isHidden = false

        let sizes: [CGFloat] = [35, 40, 48, 40, 35]
        let gap = 18 * s
        let total = sizes.reduce(0, +) * s + gap * CGFloat(sizes.count - 1)
        var x = (width - total) / 2
        let centerY = 108 * s

        let buttons = allButtons
        for index in 0..<buttons.count {
            let size = sizes[index] * s
            let button = buttons[index]
            button.frame = NSRect(x: x, y: centerY - size / 2, width: size, height: size)
            button.alphaValue = 1
            button.isHidden = false
            button.acceptsInput = true
            x += size + gap
        }

        updateFonts(scale: s)
    }

    private var lastFontScale: CGFloat = 0

    private func updateFonts(scale: CGFloat) {
        guard abs(scale - lastFontScale) > 0.001 else { return }
        lastFontScale = scale
        titleLabel.font = NSFont.systemFont(ofSize: 14.5 * scale, weight: .medium)
        artistLabel.font = NSFont.systemFont(ofSize: 11 * scale, weight: .regular)
    }

    // MARK: - 交互

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else {
            super.scrollWheel(with: event)
            return
        }

        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        if abs(deltaY) < abs(deltaX) {
            scrollAccum = 0
            return
        }

        scrollAccum += deltaY
        if scrollAccum > 24 {
            scrollAccum = 0
            onSwipe?()
        } else if scrollAccum < -24 {
            scrollAccum = 0
            onSwipeUp?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        onDragBegan?()
    }

    var onDragBegan: (() -> Void)?
    var onDragMoved: (() -> Void)?
    var onDragEnded: (() -> Void)?

    override func mouseDragged(with event: NSEvent) {
        onDragMoved?()
    }

    override func mouseUp(with event: NSEvent) {
        onDragEnded?()
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuBuilder?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
