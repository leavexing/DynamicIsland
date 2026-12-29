import Foundation

/// 交叉核对同一客户端的音频进程、控制中心和可选播放栏。只比较真实采样，不比较界面推算的进度。
struct PlaybackObservation {
    private var app: MusicApplication?
    private var session: OutputSession?
    private var lastMediaStart: UInt64?
    private var playingViaMedia = false
    private var stopped = false
    private var sample: (title: String?, position: Double, time: TimeInterval)?
    private var lastAdvance = -Double.infinity

    mutating func reconcile(player: MusicApplication?, output: OutputSession?, outputKnown: Bool,
                            system: PlayerReport, bar: PlayerReport, now: TimeInterval, mediaStart: UInt64? = nil)
         -> (report: PlayerReport, additional: MusicApplication?) {
        if app != player {
            self = PlaybackObservation()
            app = player
        }
        guard let player = player else { return (system, nil) }
        let ended = session != nil && output == nil
        let newMediaStart = mediaStart != nil && lastMediaStart != mediaStart
        if let mediaStart = mediaStart { lastMediaStart = mediaStart }
        if output != session {
            playingViaMedia = false
            stopped = output == nil
            session = output
            sample = nil
            lastAdvance = -.infinity
        }
        let owns = player.owns(identifier: system.playerID)
        let state = bar.playing ?? (owns ? system.playing : nil)
        let title = system.track?.title
        let seconds = system.track.flatMap { $0.hasPosition ? $0.elapsed : nil } ?? system.timing?.elapsed
        if owns, let position = seconds {
            if let previous = sample, previous.title == title {
                let interval = now - previous.time
                let delta = position - previous.position
                if interval > 0, interval < 8, delta > 0, delta <= interval * 3 + 1 {
                    lastAdvance = now
                } else if delta != 0 {
                    lastAdvance = -.infinity
                }
            } else {
                lastAdvance = -.infinity
            }
            sample = (title, position, now)
        } else {
            sample = nil
            lastAdvance = -.infinity
        }
        let moving = now - lastAdvance < 2.5 && state != false
        if output == nil {
            // 已知音频进程明确停止时，不能被控制中心残留的播放状态重新唤起。
            if outputKnown { stopped = true }
            if state == false || moving { stopped = false }
            // 有时主进程的音频对象可读但空闲，声音由未列出的辅助进程输出。
            // 此时接受本轮新起播或确实前进的位置，旧会话不能在音频刚停止时重新唤起。
            if !owns || state != true { playingViaMedia = false }
            if owns && state == true && newMediaStart && !ended { playingViaMedia = true }
            let playing = playingViaMedia || moving || (state == true && !outputKnown && !stopped)
            return (system, playing ? player : nil)
        }
        // 保留系统暂停状态，即使空闲播放器刚刚重新打开了输出设备。
        // 只有同一播放器的播放栏明确报告在播放时，才忽略旧暂停报告。
        if owns && system.playing == false && bar.playing == true { return (.empty, nil) }
        return (system, nil)
    }
}
