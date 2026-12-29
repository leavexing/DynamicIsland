import AppKit

/// 音频进程提供候选来源，播放器报告确认曲目。暂停卡片独立于音频设备的开关。
final class NowPlayingService: NSObject {
    var onUpdate: ((NowPlayingTrack) -> Void)?
    var onSpectrumRouteChange: (() -> Void)?
    var onSeekChange: (() -> Void)?
    private(set) var seekPreview: (seconds: Double, at: CFTimeInterval)?
    private var seekTimeout: DispatchWorkItem?
    private var seekID: UInt64 = 0

    private let mediaRemote: SystemMedia
    private let scripted = ScriptedPlayerBridge()
    private let outputMonitor = MusicOutputMonitor()
    private let barReader = PlayerBarReader()
    private var observations = [MusicApplication: PlaybackObservation]()
    private var lastClientScan: TimeInterval = 0
    private var watchingApps = false
    private var order = PlaybackOrder()
    private var activeOutput: MusicApplication?
    private var systemPlayer: MusicApplication?
    private var refreshID: UInt64 = 0
    private var commandFailure: String?
    private var commandCheck: DispatchWorkItem?
    private(set) var enabledReaders = Set(MusicClient.allCases.filter { UserDefaults.standard.bool(forKey: $0.readerKey) })
    private var applications: [MusicApplication] = []
    private var pendingSilence: DispatchWorkItem?
    private var cardOwner: MusicApplication?
    private var sleepingCard: (track: NowPlayingTrack, process: NSRunningApplication)?
    private var unratedSample: (track: NowPlayingTrack, time: CFTimeInterval)?
    private var timer: Timer?
    private var commandRefresh: DispatchWorkItem?
    private var running = false
    private var generation = 0
    private var inFlight = false
    private var queued = false
    private(set) var current: NowPlayingTrack = .empty

    init(mediaRemote: SystemMedia = SystemPlayback()) {
        self.mediaRemote = mediaRemote
        super.init()
    }

    func start() {
        guard !running else { return }
        running = true
        if let card = sleepingCard, !card.process.isTerminated,
           card.process.bundleIdentifier == card.track.playerID {
            current = card.track
            cardOwner = MusicApplication.identify(card.process)
        }
        sleepingCard = nil
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(playerLifecycleChanged(_:)),
                              name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(playerLifecycleChanged(_:)),
                              name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        applications = NSWorkspace.shared.runningApplications.compactMap(MusicApplication.identify)
        if #available(macOS 14.2, *) {
            watchingApps = true
            lastClientScan = ProcessInfo.processInfo.systemUptime
            observeOutputs()
            // 如果首次 Core Audio 扫描被设备阻塞，系统会话仍能独立开始查询。
            let initial = refreshID
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self = self, self.running, self.refreshID == initial else { return }
                self.requestRefresh()
            }
        } else {
            requestRefresh()
        }
    }

    func suspend() {
        guard running else { return }
        let track = current
        let owner = cardOwner
        stop()
        if !track.isEmpty, !track.isPlaying, let owner = owner,
           let app = NSRunningApplication(processIdentifier: owner.pid),
           !app.isTerminated, app.bundleIdentifier == track.playerID {
            sleepingCard = (track, app)
        }
    }

    func stop() {
        sleepingCard = nil
        guard running else { return }
        running = false
        clearSeek()
        generation += 1
        refreshID &+= 1
        order = PlaybackOrder()
        observations.removeAll()
        watchingApps = false
        systemPlayer = nil
        commandFailure = nil
        current = .empty
        cardOwner = nil
        pendingSilence?.cancel()
        pendingSilence = nil
        (mediaRemote as? SystemPlayback)?.observe(nil)
        outputMonitor.stop()
        applications.removeAll()
        activeOutput = nil
        unratedSample = nil
        queued = false
        inFlight = false
        timer?.invalidate()
        timer = nil
        commandRefresh?.cancel()
        commandRefresh = nil
        commandCheck?.cancel()
        commandCheck = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func playerLifecycleChanged(_ notification: Notification) {
        guard running,
              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if notification.name == NSWorkspace.didTerminateApplicationNotification,
           cardOwner?.pid == app.processIdentifier ||
            (cardOwner == nil && current.playerID != nil && current.playerID == app.bundleIdentifier) {
            releaseCard()
        }
        guard #available(macOS 14.2, *) else {
            applications = NSWorkspace.shared.runningApplications.compactMap(MusicApplication.identify)
            requestRefresh()
            return
        }
        if notification.name == NSWorkspace.didTerminateApplicationNotification {
            if systemPlayer?.pid == app.processIdentifier {
                systemPlayer = nil
            } else if let index = applications.firstIndex(where: { $0.pid == app.processIdentifier }) {
                applications.remove(at: index)
            } else { return }
        } else {
            guard let player = MusicApplication.identify(app), !applications.contains(player) else { return }
            applications.append(player)
        }
        observeOutputs()
        if let id = app.bundleIdentifier, MusicClient(rawValue: id) != nil { requestRefresh() }
    }

    private func observeOutputs() {
        let session = generation
        let candidates = applications + [systemPlayer].compactMap { $0 }
        outputMonitor.onRouteChange = { [weak self] player in
            guard let self = self, self.running, self.generation == session,
                  self.cardOwner == player, self.current.isPlaying else { return }
            self.onSpectrumRouteChange?()
        }
        outputMonitor.observe(candidates) { [weak self] outputs in
            guard let self = self, self.running, self.generation == session else { return }
            self.outputsChanged(outputs)
        }
    }

    func rescanPlayers() {
        guard running else { return }
        if watchingApps {
            applications = NSWorkspace.shared.runningApplications.compactMap(MusicApplication.identify)
            lastClientScan = ProcessInfo.processInfo.systemUptime
            observeOutputs()
        }
        requestRefresh()
    }

    // 保留已经接入系统媒体会话的其他客户端。仅有浏览器、聊天软件等进程出声不会创建候选项。
    private func observeSystemPlayer(_ track: NowPlayingTrack?) {
        guard #available(macOS 14.2, *), let track = track, track.isPlaying,
              let id = track.playerID, id != systemPlayer?.bundleID,
              !applications.contains(where: { $0.owns(identifier: id) }),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
              app.activationPolicy == .regular, !app.isTerminated, let name = app.localizedName else { return }
        systemPlayer = MusicApplication(bundleID: id, pid: app.processIdentifier, name: name)
        observeOutputs()
    }

    private func outputsChanged(_ outputs: [OutputSession]?) {
        order.observe(outputs)
        // 废弃上一个输出集合发起的查询，迟到的回调不能把旧歌重新推上来。
        inFlight = false
        queued = false
        if outputs != nil, order.latest == nil {
            updateOutput(nil)
            pauseAfterGap()
        }
        requestRefresh()
    }

    private func updateOutput(_ player: MusicApplication?) {
        guard activeOutput != player else { return }
        activeOutput = player
        commandFailure = nil
        unratedSample = nil
    }

    private func requestRefresh() {
        guard running else { return }
        if inFlight {
            queued = true
            return
        }
        timer?.invalidate()
        timer = nil
        inFlight = true
        refreshID &+= 1
        let id = refreshID
        if watchingApps && ProcessInfo.processInfo.systemUptime - lastClientScan >= 6 {
            lastClientScan = ProcessInfo.processInfo.systemUptime
            let clients = NSWorkspace.shared.runningApplications.compactMap { app -> MusicApplication? in
                guard let id = app.bundleIdentifier, MusicClient(rawValue: id) != nil else { return nil }
                return MusicApplication.identify(app)
            }
            if Set(clients) != Set(applications.filter { $0.client != nil }) {
                applications.removeAll { $0.client != nil }
                applications.append(contentsOf: clients)
                observeOutputs()
            }
        }
        if let playback = mediaRemote as? SystemPlayback {
            if applications.contains(where: { $0.client != nil }) {
                playback.observe { [weak self] in self?.requestRefresh() }
            } else {
                playback.observe(nil)
            }
        }
        if watchingApps && (!applications.isEmpty || systemPlayer != nil) { outputMonitor.retryIfNeeded() }
        // 与 5.20 一样，启动时也读取已打开的原生播放器中暂停的曲目。此后只轮询有输出的应用和当前卡片。
        var allowed = current.isEmpty ? nil : order.scripts
        if let player = cardOwner?.scriptedPlayer { allowed?.insert(player) }
        scripted.fetch(only: allowed) { [weak self] reports in
            guard let self = self, self.running, self.refreshID == id else { return }
            if self.order.outputCount == 1, let owner = self.order.latest,
               !self.applications.contains(where: { $0.client != nil && !self.outputMonitor.knownOutputs.contains($0) }),
               let direct = reports.first(where: { owner.owns(identifier: $0.playerID) })?.track,
               direct.isPlaying, direct.duration > 0 {
                self.resolve(scripted: reports, system: .empty, at: CACurrentMediaTime())
                return
            }
            self.resolveWithSystem(scripted: reports, id: id)
        }
    }

    /// 频谱仅跟随已确认的曲目所属进程。
    func spectrumTarget(for track: NowPlayingTrack) -> PlayerSpectrum.Target? {
        let owner = cardOwner ?? applications.first { $0.owns(identifier: track.playerID) }
        return PlayerSpectrum.Target.current(for: track, owner: owner,
                                             routes: owner.flatMap { outputMonitor.audioRoutes[$0] } ?? [])
    }

    // MARK: - 控制

    private var canControl: Bool {
        guard running, !current.isEmpty, pendingSilence == nil else { return false }
        if let owner = cardOwner { return owner.owns(identifier: current.playerID) }
        return current.playerID != nil || order.outputs == nil
    }

    private var scriptTarget: ScriptedPlayerBridge.Player? {
        if current.source == .music { return .music }
        if current.source == .spotify { return .spotify }
        guard let player = cardOwner?.scriptedPlayer,
              (mediaRemote as? SystemPlayback)?.session?.report.playerID != player.bundleID,
              !NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).isEmpty else { return nil }
        return player
    }

    var canSeek: Bool {
        guard canControl, let target = current.playerID, current.hasPosition,
              current.duration.isFinite, current.duration > 0 else { return false }
        if let live = (mediaRemote as? SystemPlayback)?.session, live.report.playerID != target {
            return scriptTarget != nil
        }
        return true
    }

    private func clearSeek() {
        guard seekPreview != nil else { return }
        seekID &+= 1
        seekTimeout?.cancel()
        seekTimeout = nil
        seekPreview = nil
        (mediaRemote as? SystemPlayback)?.cancelSeek()
    }

    /// 拖动期间只预览，松开时才发一条指令。真实进度仍由播放器提供。
    @discardableResult
    func seek(to seconds: Double) -> Bool {
        guard canSeek, seconds.isFinite, let target = current.playerID else { return false }
        clearSeek()
        commandCheck?.cancel()
        commandFailure = nil
        let position = min(max(0, seconds), current.duration)
        let id = seekID
        let owner = cardOwner
        seekPreview = (position, CACurrentMediaTime())
        let valid: () -> Bool = { [weak self] in
            guard let self = self else { return false }
            return self.running && self.seekID == id && self.cardOwner == owner &&
                self.current.playerID == target && self.canSeek
        }
        let reject: (String) -> Void = { [weak self] message in
            guard let self = self, self.seekID == id else { return }
            self.commandFailure = message
            self.clearSeek()
            self.onSeekChange?()
        }
        let timeout = DispatchWorkItem { reject("播放器未确认跳转，已恢复实际进度") }
        seekTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: timeout)
        onSeekChange?()
        let completion: (Bool) -> Void = { [weak self] sent in
            guard let self = self, self.seekID == id else { return }
            if sent { self.scheduleRefresh() }
            else { reject("当前播放器无法调整播放进度") }
        }
        if let player = scriptTarget {
            scripted.seek(to: position, in: player, isCurrent: valid, completion: completion)
        } else {
            mediaRemote.seek(to: position, target: target, isCurrent: valid, completion: completion)
        }
        return true
    }

    var disabledCommands: Set<PlaybackCommand> {
        guard let live = (mediaRemote as? SystemPlayback)?.session, let target = current.playerID,
              live.report.playerID == target, scriptTarget == nil else { return [] }
        let commands: [PlaybackCommand] = [.previous, .toggle, .next]
        return Set(commands.filter { live.commandID($0, target: target, displayedPlaying: current.isPlaying) == nil })
    }

    /// 只向当前卡片对应的播放器发送指令。会话能力未知时仍允许尝试定向控制。
    @discardableResult
    func perform(_ command: PlaybackCommand) -> Bool {
        guard canControl else { return false }
        commandFailure = nil
        commandCheck?.cancel()
        commandCheck = nil
        if disabledCommands.contains(command) {
            commandFailure = "此播放器当前未开放这项系统控制"
            return false
        }
        if let player = scriptTarget {
            scripted.send(command, to: player)
            scheduleRefresh()
            return true
        }
        let session = generation
        let before = current
        let target = current.playerID
        let owner = cardOwner
        let competing = order.priority.contains { !$0.owns(identifier: target) }
        mediaRemote.send(command, target: target, multiple: competing,
                         displayedPlaying: before.isPlaying, isCurrent: { [weak self] in
            guard let self = self, self.canControl, self.generation == session,
                  self.current.playerID == target, self.cardOwner == owner, self.current.isPlaying == before.isPlaying else { return false }
            return true
        }, completion: { [weak self] sent in
            guard let self = self else { return }
            if !sent {
                self.commandFailure = "未能发送播放指令 · 请在播放器中操作"
                self.onUpdate?(self.current)
            }
            if sent, self.current.matchesIdentity(of: before), self.current.isPlaying == before.isPlaying,
               self.mediaRemote is SystemPlayback {
                // 接口接受指令不代表播放器执行成功。不能自动重发，否则可能连跳两首。
                self.commandCheck?.cancel()
                let check = DispatchWorkItem { [weak self] in
                    guard let self = self, self.canControl, self.generation == session,
                          self.current.matchesIdentity(of: before), self.current.isPlaying == before.isPlaying else { return }
                    if command != .toggle, self.current.hasPosition && before.hasPosition,
                       self.current.elapsed + 1 < before.elapsed { return }
                    self.commandFailure = "已发送指令 · 尚未收到播放器状态变化"
                }
                self.commandCheck = check
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: check)
            }
            self.scheduleRefresh()
        })
        return true
    }

    func setShuffle(_ enabled: Bool) {
        guard canControl, current.source.supportsLibraryActions else { return }
        scripted.setShuffle(enabled, for: current.source == .music ? .music : .spotify)
        scheduleRefresh()
    }

    func setFavorite(_ enabled: Bool) {
        guard canControl, current.source.supportsLibraryActions else { return }
        scripted.setFavorite(enabled, for: current.source == .music ? .music : .spotify)
        scheduleRefresh()
    }

    var availableReaders: [MusicClient] {
        MusicClient.allCases.filter { client in
            enabledReaders.contains(client) || current.playerID == client.rawValue ||
                applications.contains { $0.client == client }
        }
    }

    func toggleReader(_ client: MusicClient) {
        if enabledReaders.remove(client) == nil {
            enabledReaders.insert(client)
            _ = PlayerBarReader.isTrusted(client, prompt: true)
        }
        UserDefaults.standard.set(enabledReaders.contains(client), forKey: client.readerKey)
        requestRefresh()
    }

    /// 右键只显示数据来源与可用字段，不显示歌名，也不再发起一次系统查询。
    var playbackStatus: String {
        if let message = commandFailure { return message }
        if !current.isEmpty && !current.isPlaying { return "已暂停 · 点击播放可继续" }
        if current.isEmpty {
            let clients = MusicClient.allCases.filter { client in applications.contains { $0.client == client } }
            if clients.isEmpty { return "等待播放器开始播放" }
            let names = clients.map(\.name).joined(separator: "、")
            if let outputs = order.outputs, !outputs.isEmpty { return names + " · 等待确认播放状态" }
            return names + " · 未检测到播放中的音频"
        }
        if let playback = mediaRemote as? SystemPlayback, let live = playback.session,
           let id = current.playerID, id == live.report.playerID, !current.source.supportsLibraryActions {
            let time = !current.hasPosition ? "缺少播放位置" : current.duration <= 0 ? "缺少总时长" : "已获取进度"
            let cover = current.source.isOutputOnly ? live.report.artwork : current.artwork
            let image = cover == nil ? "未提供封面" : "已获取封面"
            return "系统正在播放 · " + time + " · " + image
        }
        switch current.source {
        case .system:
            if current.reportedFraction != nil { return "系统曲目 · 播放栏已获取进度比例" }
            let timing = !current.hasPosition ? "缺少播放位置" : current.duration <= 0 ? "缺少总时长" : "已获取进度"
            return "系统播放信息 · " + timing
        case .playerBar(let client): return client.name + "播放栏 · 已获取进度"
        case .output(let id):
            if current.hasPosition && current.duration > 0 { return "已获取歌曲进度 · 等待歌名" }
            if current.reportedFraction != nil { return "播放栏 · 已获取进度比例，缺少总时长" }
            if current.hasPosition || current.duration > 0 { return "已获取部分播放时间 · 等待完整进度" }
            if let client = MusicClient(rawValue: id), enabledReaders.contains(client) {
                return PlayerBarReader.isTrusted(client, prompt: false)
                    ? "未读到播放栏 · 请打开" + client.name + "主窗口" : "请在辅助功能中允许访问" + client.name
            }
            if (mediaRemote as? SystemPlayback)?.unavailable == true { return "系统媒体连接不可用 · 目前只检测到音频输出" }
            return "仅检测到音频输出 · 未收到此播放器的媒体信息"
        default: return ""
        }
    }

    // MARK: - 内部

    private func resolveWithSystem(scripted reports: [PlayerReport], id: UInt64) {
        let checkSession = !applications.isEmpty || systemPlayer != nil || current.source == .system
        mediaRemote.fetchNowPlaying(checkSession: checkSession) { [weak self] raw in
            guard let self = self, self.running, self.refreshID == id else { return }
            let track = self.resolvePlaybackState(raw.track, at: CACurrentMediaTime())
            let system = PlayerReport(track, playerID: raw.playerID, playing: raw.playing, timing: raw.timing, artwork: raw.artwork)
            self.observeSystemPlayer(track)
            guard let player = self.readerTarget(for: system), let client = player.client else {
                self.resolve(scripted: reports, system: system, at: CACurrentMediaTime())
                return
            }
            self.barReader.fetch(player: player) { [weak self] extra in
                guard let self = self, self.running, self.refreshID == id else { return }
                self.resolve(scripted: reports, system: system, bar: self.enabledReaders.contains(client) ? extra : .empty,
                             at: CACurrentMediaTime())
            }
        }
    }

    /// 只查询当前输出的客户端，每一款应用都要单独开启。完整时间可用时跳过窗口读取。
    private func readerTarget(for system: PlayerReport) -> MusicApplication? {
        guard !enabledReaders.isEmpty else { return nil }
        let bySession = applications.first {
            $0.client != nil && $0.owns(identifier: system.playerID) && system.playing == true &&
                !outputMonitor.knownOutputs.contains($0)
        }
        // 播放栏曾确认暂停的应用，恢复时可能复用同一个音频流，仍需允许重新确认。
        let held = order.outputs?.last { entry in
            guard let client = entry.player.client else { return false }
            return enabledReaders.contains(client) && !order.priority.contains(entry.player)
        }?.player
        for player in [bySession, held, order.latest].compactMap({ $0 }) {
            guard let client = player.client, enabledReaders.contains(client) else { continue }
            if player.owns(identifier: system.playerID), system.playing != false,
               let track = system.track, track.hasPosition, track.duration > 0 { continue }
            return player
        }
        return nil
    }

    // 系统缺少速率和应用标识时，同一会话连续上报的播放位置也能证明在播放。
    // 仅依据系统自己的采样，不能把另一个应用的出声状态套到这首歌上。
    private func resolvePlaybackState(_ incoming: NowPlayingTrack?, at now: CFTimeInterval) -> NowPlayingTrack? {
        guard var track = incoming, !track.hasPlaybackState, track.hasPosition else {
            unratedSample = nil
            return incoming
        }
        let previous = unratedSample
        var sample = track
        sample.artwork = nil
        unratedSample = (sample, now)
        if let previous = previous, track.matchesIdentity(of: previous.track) {
            let interval = now - previous.time
            let advance = track.elapsed - previous.track.elapsed
            if interval > 0, interval < 8, advance > 0, advance <= interval * 3 + 1 { track.isPlaying = true }
        }
        return track
    }

    static func supplement(selected: NowPlayingTrack, from extra: NowPlayingTrack?) -> NowPlayingTrack? {
        guard let extra = extra, extra.source.isPlayerBar, selected.playerID == extra.playerID else { return nil }
        if selected.source.isOutputOnly { return extra }
        guard selected.source == .system, selected.title == extra.title,
              selected.artist.isEmpty || extra.artist.isEmpty || selected.artist == extra.artist,
              selected.duration <= 0 || abs(selected.duration - extra.duration) < 2 else { return nil }
        var track = selected
        if track.duration <= 0 { track.duration = extra.duration }
        if !track.hasPosition {
            track.elapsed = extra.elapsed
            track.hasPosition = true
            track.positionDate = nil
        }
        return track
    }

    private func resolve(scripted: [PlayerReport], system raw: PlayerReport,
                         bar: PlayerReport = .empty, at now: CFTimeInterval) {
        let tracks = scripted.compactMap(\.track)
        let direct = order.outputs ?? []
        let clients = Set((applications + direct.map(\.player)).filter { $0.client != nil })
        observations = observations.filter { clients.contains($0.key) }
        let incoming: PlayerReport
        if let owner = clients.first(where: { $0.owns(identifier: raw.playerID) }) {
            if raw.isAppLabel(for: owner) {
                incoming = PlayerReport(nil, playerID: owner.bundleID, playing: raw.playing == false ? false : nil)
            } else if var track = raw.track, track.source == .system, track.playerID != owner.bundleID {
                track.systemBundleID = owner.bundleID
                incoming = PlayerReport(track, playing: raw.playing, timing: raw.timing, artwork: raw.artwork)
            } else { incoming = raw }
        } else { incoming = raw }
        var system = incoming
        var additional: MusicApplication?
        for client in clients {
            let output = direct.first { $0.player == client }
            let ownedBar = client.owns(identifier: bar.playerID) ? bar : .empty
            let stream = mediaRemote as? SystemPlayback
            let start = client.owns(identifier: stream?.session?.report.playerID) ? stream?.playbackStart : nil
            let result = observations[client, default: PlaybackObservation()].reconcile(
                player: client, output: output, outputKnown: order.outputs != nil && outputMonitor.knownOutputs.contains(client),
                system: incoming, bar: ownedBar, now: now, mediaStart: start)
            if client.owns(identifier: incoming.playerID) { system = result.report }
            if let player = result.additional { additional = player }
        }
        // 定向补查可用来确认一条新输出，不必先显示应用图标。保留其他播放器独立的播放/暂停事件。
        let probe = direct.last { $0.player.client != nil && !order.priority.contains($0.player) }?.player
            ?? order.latest ?? additional
        var detail = PlayerReport.empty
        if let playback = mediaRemote as? SystemPlayback {
            // 同一进程重开音频流时也要丢弃上一轮补查，避免旧的播放状态复活。
            let start = direct.first { $0.player == probe }?.start
            let result = playback.detailsForOutput(probe, system: system, outputStart: start)
            if let probe = probe, probe.owns(identifier: result.playerID), !result.isAppLabel(for: probe) {
                detail = result
            }
        }
        let reports = scripted + [bar, detail, system]
        let pauseReport = reports.first { report in
            guard report.playing == false, let id = current.playerID else { return false }
            return report.playerID == id || cardOwner?.owns(identifier: report.playerID) == true
        }
        if let player = additional, !reports.contains(where: { $0.confirmsSong(for: player) }),
           !(system.timing != nil && system.playing == nil && player.owns(identifier: system.playerID)) {
            additional = nil
        }
        // 脚本直接读取当前曲目，播放器恢复时音频进程的通知可能稍晚到达。
        if additional == nil, let active = scripted.first(where: { $0.track?.isPlaying == true }),
           let app = applications.first(where: { $0.owns(identifier: active.playerID) }),
           !direct.contains(where: { $0.player == app }) { additional = app }

        func noSelection() {
            if current.isEmpty, let song = initialPausedSong(in: scripted + [system, bar]) {
                finish(song)
            } else {
                finish(.empty, pauseReport: pauseReport)
            }
        }

        guard order.outputs != nil else {
            updateOutput(nil)
            var session = system.track
            if let player = additional, session == nil, player.owns(identifier: system.playerID) {
                var partial = player.playing(icon: system.artwork)
                system.timing?.supplement(&partial)
                session = partial
            }
            let selected = order.fallback(scripted: tracks, system: session)
            if selected.isEmpty { noSelection() }
            else if selected.source.isOutputOnly, selected.playerID == current.playerID, !current.source.isOutputOnly {
                retainSong(with: system)
            } else { finish(selected) }
            return
        }
        order.update(scripted: scripted, system: system, bar: bar, confirmedSession: additional, detail: detail)
        updateOutput(order.latest)
        guard let player = activeOutput else { noSelection(); return }
        let output = player.playing(icon: nil)
        if player.owns(identifier: detail.playerID) { system = detail }
        var selected = Self.select(player: player, output: output, scripted: tracks, system: system.track,
                                   bar: bar.track)
        if player.owns(identifier: system.playerID) {
            system.timing?.supplement(&selected)
            if selected.source.isOutputOnly { selected.artwork = system.artwork }
        }
        if player.owns(identifier: bar.playerID) { bar.timing?.supplement(&selected) }
        if selected.source.isOutputOnly {
            let sameOwner = current.playerID == player.bundleID
            let confirmed = reports.contains { player.owns(identifier: $0.playerID) && $0.playing == true }
            let partial = selected.hasPosition || selected.duration > 0 || selected.reportedFraction != nil || selected.artwork != nil
            if sameOwner, !current.source.isOutputOnly {
                // 歌名断档没有超时降级。暂停后，仅在实际恢复播放时才重新推进进度。
                let playing = current.isPlaying ? (confirmed || partial) : (confirmed && partial)
                guard pauseReport == nil && playing else { noSelection(); return }
                retainSong(with: player.owns(identifier: system.playerID) ? system : bar)
                return
            }
            guard partial && (confirmed || additional == player || (sameOwner && current.isPlaying)) else {
                noSelection()
                return
            }
        }
        finish(selected)
    }

    /// 启动时允许恢复仍在运行的播放器明确返回的暂停歌曲。
    private func initialPausedSong(in reports: [PlayerReport]) -> NowPlayingTrack? {
        for report in reports where report.playing == false {
            guard var song = report.track, !song.isEmpty, !song.source.isOutputOnly else { continue }
            if let app = applications.first(where: { $0.owns(identifier: report.playerID) }) {
                guard !report.isAppLabel(for: app) else { continue }
                if song.source == .system { song.systemBundleID = app.bundleID }
            } else if !song.source.supportsLibraryActions { continue }
            song.isPlaying = false
            song.positionDate = nil
            return song
        }
        return nil
    }

    /// 数据断档期间只合并同一播放器、时长相符的进度，不把曲目信息退回应用名。
    private func retainSong(with report: PlayerReport) {
        var held = current
        held.isPlaying = true
        if let timing = report.timing,
           held.duration <= 0 || timing.duration == nil || abs(held.duration - (timing.duration ?? 0)) < 2 {
            if let elapsed = timing.elapsed {
                held.elapsed = elapsed
                held.positionDate = timing.date
                held.hasPosition = true
            }
            timing.supplement(&held)
            if held.artwork == nil { held.artwork = report.artwork }
        }
        let changed = !current.isPlaying || held.hasPosition != current.hasPosition ||
            held.elapsed != current.elapsed || held.duration != current.duration || held.artwork !== current.artwork
        finish(held, publishUpdate: changed)
    }

    static func select(player: MusicApplication, output: NowPlayingTrack, scripted: [NowPlayingTrack],
                       system: NowPlayingTrack?, bar: NowPlayingTrack?) -> NowPlayingTrack {
        let owned = system.flatMap { player.owns(identifier: $0.playerID) ? $0 : nil }
        if var direct = scripted.first(where: { player.owns(identifier: $0.playerID) }) {
            if !direct.hasPlaybackState { direct.isPlaying = true }
            if direct.artwork == nil, let info = owned, info.sameSong(as: direct) {
                direct.artwork = info.artwork
            }
            if direct.duration <= 0, let info = owned, info.isPlaying, info.duration > 0,
               info.title == direct.title, !info.artist.isEmpty, info.artist == direct.artist,
               info.album.isEmpty || direct.album.isEmpty || info.album == direct.album {
                direct.duration = info.duration
                if info.hasPosition { direct.elapsed = info.position(at: Date()) }
            }
            return direct
        }

        if var track = owned {
            track.systemBundleID = player.bundleID
            if !track.hasPlaybackState { track.isPlaying = true }
            return supplement(selected: track, from: bar) ?? track
        }
        if let bar = supplement(selected: output, from: bar) { return bar }
        // 未标明来源的媒体信息不能借用一个空闲中的音频通道来决定控制目标。
        return output
    }

    /// 短暂断流常见于切歌。没有明确暂停事件时，等待设备交接后再冻结卡片。
    private func pauseAfterGap() {
        guard !current.isEmpty, current.isPlaying, pendingSilence == nil else { return }
        let date = Date()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.running else { return }
            self.pendingSilence = nil
            self.pauseCard(at: date)
        }
        pendingSilence = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    /// 暂停冻结进度，保留当前播放来源和封面。
    private func pauseCard(at date: Date, report: PlayerReport? = nil) {
        guard !current.isEmpty else { return }
        var card = current
        if card.isPlaying {
            card.elapsed = card.position(at: date)
            card.positionDate = nil
        }
        if var latest = report?.track, latest.source == .system, card.source.isOutputOnly,
           let owner = cardOwner, owner.owns(identifier: latest.playerID), !latest.isEmpty {
            latest.systemBundleID = owner.bundleID
            if latest.artwork == nil { latest.artwork = card.artwork }
            card = latest
        } else if let latest = report?.track, card.sameSong(as: latest) {
            if latest.hasPosition { card.elapsed = latest.elapsed; card.hasPosition = true }
            if latest.duration > 0 { card.duration = latest.duration }
            if let image = latest.artwork { card.artwork = image }
        } else if report?.track == nil, let timing = report?.timing,
                  card.duration == 0 || timing.duration == nil || abs(card.duration - (timing.duration ?? 0)) < 2 {
            if let elapsed = timing.elapsed { card.elapsed = elapsed; card.hasPosition = true }
            timing.supplement(&card)
        }
        if card.source.isOutputOnly && card.artwork == nil {
            // 仅有时间的临时播放条在暂停后没有可恢复的曲目信息。
            releaseCard()
            return
        }
        card.isPlaying = false
        card.hasPlaybackState = true
        card.positionDate = nil
        publish(card)
    }

    private func releaseCard() {
        order.releaseCard()
        cardOwner = nil
        publish(.empty)
    }

    private func publish(_ incoming: NowPlayingTrack) {
        pendingSilence?.cancel()
        pendingSilence = nil
        var track = incoming
        if track.sameSong(as: current) {
            if track.artist.isEmpty { track.artist = current.artist }
            if track.album.isEmpty { track.album = current.album }
            if track.artwork == nil { track.artwork = current.artwork }
            if track.source == .system {
                if track.duration == 0 { track.duration = current.duration }
                if !track.hasPosition && current.hasPosition {
                    track.hasPosition = true
                    track.elapsed = current.elapsed
                    track.positionDate = current.positionDate
                }
                if track.systemBundleID == nil { track.systemBundleID = current.systemBundleID }
            }
        }
        if let preview = seekPreview {
            let changed = !current.matchesIdentity(of: track) || current.playerID != track.playerID ||
                !track.hasPosition || abs(track.duration - current.duration) >= 2
            let updated = track.elapsed != current.elapsed || track.positionDate != current.positionDate
            let expected = preview.seconds + (track.isPlaying ? (CACurrentMediaTime() - preview.at) * track.playbackRate : 0)
            if changed || (updated && abs(track.position(at: Date()) - expected) < 2.5) {
                clearSeek()
            }
        }
        if !current.matchesIdentity(of: track) || current.isPlaying != track.isPlaying {
            commandCheck?.cancel()
            commandCheck = nil
            commandFailure = nil
        }
        if let id = track.playerID {
            if track.isPlaying { order.didDisplay(id) }
            cardOwner = activeOutput.flatMap { $0.owns(identifier: id) ? $0 : nil } ??
                applications.first { $0.owns(identifier: id) } ??
                systemPlayer.flatMap { $0.owns(identifier: id) ? $0 : nil } ??
                cardOwner.flatMap { $0.owns(identifier: id) ? $0 : nil }
        } else {
            cardOwner = nil
        }
        current = track
        onUpdate?(track)
    }

    private func finish(_ track: NowPlayingTrack, publishUpdate: Bool = true, pauseReport: PlayerReport? = nil) {
        inFlight = false
        let recentlyHadTrack = track.isEmpty && current.isPlaying
        if track.isEmpty {
            if let pauseReport = pauseReport { pauseCard(at: Date(), report: pauseReport) }
            else { pauseAfterGap() }
        } else {
            pendingSilence?.cancel()
            pendingSilence = nil
            if publishUpdate { publish(track) }
        }
        guard running else { return }
        if queued {
            queued = false
            requestRefresh()
            return
        }

        let interval: TimeInterval
        if track.isPlaying || recentlyHadTrack || order.outputs?.isEmpty == false ||
            applications.contains(where: { $0.client != nil }) {
            interval = 1.4
        } else {
            interval = 4
        }
        let next = Timer(timeInterval: interval, repeats: false) { [weak self] _ in self?.requestRefresh() }
        next.tolerance = 0.15
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func scheduleRefresh() {
        commandRefresh?.cancel()
        let request = DispatchWorkItem { [weak self] in
            self?.commandRefresh = nil
            self?.requestRefresh()
        }
        commandRefresh = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: request)
    }

}
