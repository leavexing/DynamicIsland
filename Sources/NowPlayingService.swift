import AppKit

/// 对外统一的一层：优先 AppleScript（信息最全、可控制随机/收藏），
/// 再用 MediaRemote 兜底覆盖其它播放器。
final class NowPlayingService: NSObject {
    var onChange: ((NowPlayingTrack) -> Void)?
    var onProgress: ((Double, Double) -> Void)?

    private let mediaRemote = MediaRemoteBridge()
    private let scripted = ScriptedPlayerBridge()
    private var timer: Timer?
    private var inFlight = false
    private var queued = false
    private var lastSignature = ""
    private(set) var current: NowPlayingTrack = .empty

    func start() {
        let polling = Timer(
            timeInterval: 1.4,
            target: self,
            selector: #selector(poll),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(polling, forMode: .common)
        timer = polling
        requestRefresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func poll() {
        requestRefresh()
    }

    func requestRefresh() {
        if inFlight {
            queued = true
            return
        }
        inFlight = true

        if scripted.hasRunningPlayer() {
            scripted.fetch { [weak self] track in
                guard let self = self else { return }
                if let track = track, track.isPlaying, track.duration > 0 {
                    self.finish(track)
                } else {
                    self.resolveWithSystem(scriptedTrack: track)
                }
            }
        } else {
            resolveWithSystem(scriptedTrack: nil)
        }
    }

    // MARK: - 控制

    func togglePlayPause() {
        if current.source == .none {
            requestRefresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.performPlayPause()
            }
            return
        }
        performPlayPause()
    }

    private func performPlayPause() {
        switch current.source {
        case .music:
            scripted.togglePlayPause(for: .music)
        case .spotify:
            scripted.togglePlayPause(for: .spotify)
        default:
            mediaRemote.send(command: 2)
        }
        scheduleRefresh()
    }

    func nextTrack() {
        switch current.source {
        case .music:
            scripted.next(for: .music)
        case .spotify:
            scripted.next(for: .spotify)
        default:
            mediaRemote.send(command: 4)
        }
        scheduleRefresh()
    }

    func previousTrack() {
        switch current.source {
        case .music:
            scripted.previous(for: .music)
        case .spotify:
            scripted.previous(for: .spotify)
        default:
            mediaRemote.send(command: 5)
        }
        scheduleRefresh()
    }

    func setShuffle(_ enabled: Bool) {
        switch current.source {
        case .music:
            scripted.setShuffle(enabled, for: .music)
        case .spotify:
            scripted.setShuffle(enabled, for: .spotify)
        default:
            if let player = scripted.preferredPlayer() {
                scripted.setShuffle(enabled, for: player)
            } else {
                mediaRemote.send(command: 6)
            }
        }
        scheduleRefresh()
    }

    func setFavorite(_ enabled: Bool) {
        switch current.source {
        case .music:
            scripted.setFavorite(enabled, for: .music)
        case .spotify:
            scripted.setFavorite(enabled, for: .spotify)
        default:
            if let player = scripted.preferredPlayer() {
                scripted.setFavorite(enabled, for: player)
            }
        }
        scheduleRefresh()
    }

    /// 把各条数据源的实时状态拼成一段文字，便于定位“为什么不上岛”。
    func debugSnapshot(_ completion: @escaping (String) -> Void) {
        mediaRemote.fetchNowPlaying { [weak self] information in
            guard let self = self else { return }
            var lines: [String] = []

            if let information = information {
                lines.append("MediaRemote 字段数：\(information.count)")
                lines.append("  标题：\(information["kMRMediaRemoteNowPlayingInfoTitle"] as? String ?? "（空）")")
                lines.append("  歌手：\(information["kMRMediaRemoteNowPlayingInfoArtist"] as? String ?? "（空）")")
                let rate = (information["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue ?? -1
                let duration = (information["kMRMediaRemoteNowPlayingInfoDuration"] as? NSNumber)?.doubleValue ?? -1
                lines.append("  播放速率：\(rate)  时长：\(duration)")
            } else {
                lines.append("MediaRemote：没有返回任何信息")
            }

            lines.append("AppleScript 播放器：\(self.scripted.runningPlayerNames())")
            lines.append("当前显示的曲目：\(self.current.title.isEmpty ? "（空）" : self.current.title) / \(self.current.artist)")

            completion(lines.joined(separator: "\n"))
        }
    }

    // MARK: - 内部

    private func resolveWithSystem(scriptedTrack: NowPlayingTrack?) {
        mediaRemote.fetchNowPlaying { [weak self] information in
            guard let self = self else { return }
            let systemTrack = MediaRemoteBridge.track(from: information)

            var resolved = scriptedTrack
            if var scripted = resolved,
               scripted.duration <= 0,
               let systemTrack = systemTrack,
               systemTrack.duration > 0 {
                scripted.elapsed = systemTrack.elapsed
                scripted.duration = systemTrack.duration
                resolved = scripted
            }

            if let resolved = resolved, resolved.duration > 0 {
                self.finish(resolved)
            } else if let systemTrack = systemTrack, systemTrack.isPlaying {
                self.finish(systemTrack)
            } else if let resolved = resolved {
                self.finish(resolved)
            } else if let systemTrack = systemTrack {
                self.finish(systemTrack)
            } else {
                self.finish(NowPlayingTrack.empty)
            }
        }
    }

    private func finish(_ track: NowPlayingTrack) {
        inFlight = false
        publish(track)
        if queued {
            queued = false
            requestRefresh()
        }
    }

    private func publish(_ incoming: NowPlayingTrack) {
        var track = incoming
        if track.artwork == nil,
           !track.title.isEmpty,
           current.title == track.title,
           current.artist == track.artist {
            track.artwork = current.artwork
        }

        current = track
        onProgress?(track.elapsed, track.duration)

        let signature = "\(track.title)|\(track.artist)|\(track.isPlaying)|\(track.artwork != nil)|\(sourceName(track.source))"
        if signature != lastSignature {
            lastSignature = signature
            onChange?(track)
        }
    }

    private func sourceName(_ source: PlayerSource) -> String {
        switch source {
        case .none: return "none"
        case .system: return "system"
        case .music: return "music"
        case .spotify: return "spotify"
        }
    }

    private func scheduleRefresh() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.requestRefresh()
        }
    }
}
