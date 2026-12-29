import AppKit
import QuartzCore

/// 两行文字常驻，只有封面参与翻转。新歌名无需等封面或动画结束。
final class TrackCardView: NSView {
    private let cover = ArtworkView(frame: .zero)
    private weak var outgoingCover: ArtworkView?
    private let title = NSTextField(labelWithString: "")
    private let artist = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(cover)
        for label in [title, artist] {
            label.wantsLayer = true
            label.alignment = .left
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.cell?.usesSingleLineMode = true
            addSubview(label)
        }
        title.textColor = Theme.title
        style(floating: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func style(floating: Bool) {
        title.font = NSFont.systemFont(ofSize: floating ? 15.5 : 14.5, weight: floating ? .semibold : .medium)
        artist.font = NSFont.systemFont(ofSize: floating ? 13 : 11, weight: .regular)
        artist.textColor = floating ? NSColor(white: 1, alpha: 0.62) : Theme.subtitle
    }

    var isFlipping: Bool { outgoingCover != nil }

    func show(_ track: NowPlayingTrack, flipDirection: CGFloat? = nil) {
        let name = track.isEmpty ? "未在播放" : track.title
        let subtitle = track.source.isOutputOnly && !track.isPlaying ? "已暂停" :
            track.isEmpty ? "在 Apple Music 里播放一首歌" :
            (track.artist.isEmpty ? (track.album.isEmpty ? "未知艺术家" : track.album) : track.artist)
        if title.stringValue != name { title.stringValue = name }
        if artist.stringValue != subtitle { artist.stringValue = subtitle }
        if let direction = flipDirection {
            flipCover(to: track.artwork, direction: direction)
            if title.alphaValue > 0 {
                // 保持字形和不透明度不变，只随切歌方向轻移。连切时同名动画直接替换。
                let slide = CABasicAnimation(keyPath: "transform.translation.y")
                slide.fromValue = direction * 3
                slide.toValue = 0
                slide.duration = 0.24
                slide.isAdditive = true
                slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for label in [title, artist] { label.layer?.add(slide, forKey: "trackTextSlide") }
            }
        } else {
            // 播放器晚到的封面直接补到当前正面，无需再翻一次。
            cover.image = track.artwork
        }
    }

    func cancelTransition() {
        outgoingCover?.layer?.removeAnimation(forKey: "trackFlip")
        outgoingCover?.removeFromSuperview()
        outgoingCover = nil
        cover.layer?.removeAnimation(forKey: "trackFlip")
        for label in [title, artist] { label.layer?.removeAnimation(forKey: "trackTextSlide") }
    }

    private func flipCover(to image: NSImage?, direction: CGFloat) {
        cancelTransition()
        let previous = ArtworkView(frame: cover.frame)
        previous.image = cover.image
        previous.cornerRadius = cover.cornerRadius
        addSubview(previous, positioned: .below, relativeTo: cover)
        outgoingCover = previous
        cover.image = image

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak previous] in
            guard let self = self, let previous = previous, self.outgoingCover === previous else { return }
            previous.removeFromSuperview()
            self.outgoingCover = nil
        }
        flip(previous, incoming: false, direction: direction)
        flip(cover, incoming: true, direction: direction)
        CATransaction.commit()
    }

    func place(art: NSRect, corner: CGFloat, titleFrame: NSRect, artistFrame: NSRect, reveal: CGFloat) {
        let width = reveal > 0 ? titleFrame.maxX - art.minX : art.width
        frame = NSRect(origin: art.origin, size: NSSize(width: width, height: art.height))
        cover.frame = NSRect(origin: .zero, size: art.size)
        cover.cornerRadius = corner
        outgoingCover?.frame = cover.frame
        outgoingCover?.cornerRadius = corner
        title.frame = titleFrame.offsetBy(dx: -art.minX, dy: -art.minY)
        artist.frame = artistFrame.offsetBy(dx: -art.minX, dy: -art.minY)
        title.alphaValue = reveal
        artist.alphaValue = reveal
    }

    // 两张封面在侧立时短暂交接，向前和向后切歌方向相反。
    static let flipDuration: CFTimeInterval = 0.44
    static func pose(at time: CGFloat, incoming: Bool, direction: CGFloat, height: CGFloat)
        -> (transform: CATransform3D, opacity: CGFloat) {
        let phase = incoming ? 1 - time : time
        let turn = smoothStep(phase / 0.79)
        let sign = incoming ? -direction : direction
        var transform = CATransform3DIdentity
        transform.m34 = -1 / 420
        transform = CATransform3DTranslate(transform, 0, -sign * height * 0.43 * turn, 0)
        transform = CATransform3DRotate(transform, sign * turn * .pi / 2, 1, 0, 0)
        let scale = 1 - 0.065 * turn
        transform = CATransform3DScale(transform, scale, scale, 1)
        return (transform, 1 - smoothStep((phase - 0.45) / 0.285))
    }

    private func flip(_ face: ArtworkView, incoming: Bool, direction: CGFloat) {
        guard let layer = face.layer else { return }
        let bounds = face.bounds
        // AppKit 为 NSView 管理图层的 anchorPoint（通常为左上角）。直接改锚点会让
        // 布局移位，因此仅对动画矩阵作平移，让旋转轴经过卡片中心。
        let x = bounds.width * (0.5 - layer.anchorPoint.x)
        let y = bounds.height * (0.5 - layer.anchorPoint.y)
        let restore = CATransform3DMakeTranslation(x, y, 0)
        let samples = (0...32).map {
            Self.pose(at: CGFloat($0) / 32, incoming: incoming, direction: direction, height: bounds.height)
        }
        let rotation = CAKeyframeAnimation(keyPath: "transform")
        rotation.values = samples.map { sample in
            let matrix = CATransform3DConcat(sample.transform, restore)
            return NSValue(caTransform3D: CATransform3DTranslate(matrix, -x, -y, 0))
        }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = samples.map { $0.opacity }
        let group = CAAnimationGroup()
        rotation.duration = Self.flipDuration
        fade.duration = Self.flipDuration
        group.animations = [rotation, fade]
        group.duration = Self.flipDuration
        if !incoming {
            group.fillMode = .forwards
            group.isRemovedOnCompletion = false
        }
        layer.add(group, forKey: "trackFlip")
    }
}
