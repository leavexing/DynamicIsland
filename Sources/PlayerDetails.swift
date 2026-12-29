import AppKit

/// 控制中心的广播缺少封面或时间时，按当前输出的应用标识补查。
/// 只缓存一个播放来源。变更进程、切歌、关闭服务都会取消旧查询。
final class PlayerDetails {
    private var task: Process?
    private var key: Key?
    private var lastRead: TimeInterval = -.infinity
    private var delay: TimeInterval = 0
    private var result: PlaybackSession?

    private struct Key: Equatable {
        let player: MusicApplication
        let outputStart: UInt64?
        let pid: pid_t?
        let title: String?
        let artist: String?
        let album: String?
    }

    func reset() {
        if let old = task { task = nil; SystemPlayback.stop(old) }
        key = nil
        result = nil
        delay = 0
        lastRead = -.infinity
    }

    func supplement(_ report: PlayerReport, player: MusicApplication, outputStart: UInt64?, livePID: pid_t?,
                    tool: MediaAdapterTool, onChange: @escaping () -> Void) -> PlayerReport {
        let item = report.track
        let new = Key(player: player, outputStart: outputStart, pid: livePID, title: item?.title, artist: item?.artist, album: item?.album)
        if report.playing == false || (item?.hasPosition == true && (item?.duration ?? 0) > 0 && item?.artwork != nil) {
            reset()
            return report
        }
        if key != new {
            reset()
            key = new
        }
        let now = ProcessInfo.processInfo.systemUptime
        if task == nil && now - lastRead >= delay {
            lastRead = now
            delay = min(45, max(3, delay * 3))
            query(player, tool: tool, onChange: onChange)
        }
        guard let result = result, livePID == nil || livePID == result.pid else { return report }
        return Self.merge(report, with: result.report)
    }

    static func merge(_ base: PlayerReport, with detail: PlayerReport) -> PlayerReport {
        guard detail.playing == true, detail.playerID != nil, base.playing != false,
              base.playerID == nil || detail.playerID == base.playerID else { return base }
        if var track = base.track {
            guard let extra = detail.track, track.title == extra.title,
                  track.artist.isEmpty || extra.artist.isEmpty || track.artist == extra.artist,
                  track.album.isEmpty || extra.album.isEmpty || track.album == extra.album,
                  track.duration == 0 || extra.duration == 0 || abs(track.duration - extra.duration) < 2 else { return base }
            if track.artwork == nil { track.artwork = extra.artwork }
            if track.artist.isEmpty { track.artist = extra.artist }
            detail.timing?.supplement(&track)
            return PlayerReport(track)
        }
        if var track = detail.track {
            if let length = base.timing?.duration, track.duration > 0, abs(length - track.duration) >= 2 { return base }
            base.timing?.supplement(&track)
            if track.artwork == nil { track.artwork = base.artwork }
            return PlayerReport(track)
        }
        return PlayerReport(nil, playerID: detail.playerID, playing: true, timing: base.timing ?? detail.timing,
                            artwork: base.artwork ?? detail.artwork)
    }

    private func query(_ player: MusicApplication, tool: MediaAdapterTool, onChange: @escaping () -> Void) {
        let process = tool.process(["get", "--micros", "--allow-missing-title", "--bundle-id=" + player.bundleID])
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { return }
        task = process
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let handle = pipe.fileHandleForReading
            let data = try? handle.read(upToCount: 16 * 1024 * 1024 + 1)
            try? handle.close()
            process.waitUntilExit()
            var parsed: PlaybackSession?
            if let data = data, data.count <= 16 * 1024 * 1024, process.terminationStatus == 0 {
                parsed = SessionDecoder.targeted(data, player: player)
            }
            let answer = parsed
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.task === process else { return }
                self.task = nil
                let hadValue = self.result != nil
                self.result = answer
                if let answer = answer {
                    if self.key?.title == nil { self.delay = 6 }
                    else if answer.report.artwork != nil && answer.report.track?.hasPosition == true &&
                        (answer.report.track?.duration ?? 0) > 0 { self.delay = .infinity }
                }
                if hadValue || answer != nil { onChange() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) { [weak self] in
            guard self?.task === process else { return }
            SystemPlayback.stop(process)
        }
    }
}
