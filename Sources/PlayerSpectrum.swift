import AppKit
import CoreAudio

protocol PlayerAudioTap: AnyObject {
    @available(macOS 14.2, *)
    func start(for player: PlayerSpectrum.Target, onBands: @escaping ([CGFloat]) -> Void) -> AudioSpectrumTap.StartResult
    func pause()
    func stop()
}

extension AudioSpectrumTap: PlayerAudioTap {}

/// 在后台打开或关闭进程 Tap。传给界面的数据只有七段音量。
final class PlayerSpectrum {
    struct Target: Equatable {
        let pid: pid_t
        let bundleID: String
        let launchDate: Date?
        var audioObjects: [AudioObjectID] = []

        func samePlayer(as other: Target) -> Bool {
            pid == other.pid && bundleID == other.bundleID && launchDate == other.launchDate
        }

        /// 系统会话、播放栏和输出卡片必须指向同一个已知播放器。
        static func current(for track: NowPlayingTrack, owner: MusicApplication?, routes: [AudioObjectID],
                            lookup: (pid_t) -> Target? = runningPlayer) -> Target? {
            guard track.isPlaying, !track.isEmpty else { return nil }
            if owner == nil, track.source.supportsLibraryActions, let id = track.playerID {
                let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                guard apps.count == 1, let app = apps.first, !app.isTerminated else { return nil }
                return Target(pid: app.processIdentifier, bundleID: id, launchDate: app.launchDate)
            }
            guard let owner = owner, owner.supportsSpectrum, owner.owns(identifier: track.playerID),
                  var target = lookup(owner.pid), target.pid == owner.pid, target.bundleID == owner.bundleID else { return nil }
            target.audioObjects = Array(Set(routes)).sorted()
            return target
        }

        private static func runningPlayer(_ pid: pid_t) -> Target? {
            guard pid > 0, let app = NSRunningApplication(processIdentifier: pid),
                  !app.isTerminated, let id = app.bundleIdentifier else { return nil }
            return Target(pid: app.processIdentifier, bundleID: id, launchDate: app.launchDate)
        }
    }

    enum State {
        case idle, connecting, waitingForPlayer, waitingForSignal, live, unavailable
    }

    var onBands: (([CGFloat]) -> Void)?
    var onCaptureFailure: (() -> Void)?
    private(set) var state: State = .idle

    private let hardwareQueue = DispatchQueue(label: "com.local.dynamicisland.audio-capture", qos: .userInitiated)
    private let makeTap: () -> PlayerAudioTap
    private var runningTap: PlayerAudioTap?  // 只在 hardwareQueue 上访问
    private var blocked = false // 只在 hardwareQueue 上访问，切歌、切播放器均不能自动重试授权
    private var retryGeneration = 0
    private var releaseWork: DispatchWorkItem?
    private var target: Target?
    var playerName: String? {
        guard let id = target?.bundleID else { return nil }
        return MusicClient(rawValue: id)?.name ?? (id == "com.alger.music" ? "AlgerMusicPlayer" : nil)
    }
    private var request: BlockOperation?
    private var attempts = 0

    init(makeTap: @escaping () -> PlayerAudioTap = { AudioSpectrumTap() }) {
        self.makeTap = makeTap
    }

    func update(for target: Target?) {
        guard let target = target else { stop(); return }
        releaseWork?.cancel()
        releaseWork = nil
        if let previous = self.target {
            if target == previous && state != .idle {
                if state == .waitingForPlayer && attempts < 4 { start(for: target) }
                return
            }
            if !previous.samePlayer(as: target) { stop() }
        }

        request?.cancel()
        attempts = 0
        self.target = target
        start(for: target)
    }

    /// 立即停掉输入和分析。短暂的曲间暂停保留同一播放器的连接，避免重复创建 Tap。
    func pause() {
        guard target != nil, state != .idle else { return }
        request?.cancel()
        request = nil
        state = .idle
        hardwareQueue.async { [self] in runningTap?.pause() }
        let work = DispatchWorkItem { [weak self] in self?.stop() }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    func stop() {
        releaseWork?.cancel()
        releaseWork = nil
        guard target != nil else { return }
        target = nil
        request?.cancel()
        request = nil
        attempts = 0
        state = .idle
        hardwareQueue.async { [self] in
            runningTap?.stop()
            runningTap = nil
        }
    }

    /// 仅在用户手动重新开启真实频谱时调用。
    func allowRetry() {
        stop()
        retryGeneration &+= 1
        hardwareQueue.async { [self] in blocked = false }
    }

    private func start(for target: Target) {
        guard #available(macOS 14.2, *) else {
            state = .unavailable
            return
        }
        attempts += 1
        state = .connecting
        let generation = retryGeneration
        let operation = BlockOperation()
        request = operation
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self = self, let operation = operation, !operation.isCancelled else { return }
            let result: AudioSpectrumTap.StartResult
            if self.blocked {
                result = .failed
            } else {
                let tap = self.runningTap ?? self.makeTap()
                result = tap.start(for: target) { [weak self, weak operation] bands in
                    guard let self = self, let operation = operation, self.request === operation else { return }
                    guard self.state == .live || bands.contains(where: { $0 > 0.015 }) else { return }
                    self.state = .live
                    self.onBands?(bands)
                }
                // 即使请求在授权面板打开时被取消，后续暂停、切源或关闭也会在同一队列接管。
                switch result {
                case .started:
                    self.runningTap = tap
                case .playerUnavailable:
                    self.runningTap?.pause()
                case .failed:
                    tap.stop()
                    self.runningTap = nil
                    self.blocked = true
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, self.retryGeneration == generation else { return }
                        self.onCaptureFailure?()
                    }
                }
            }
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self = self, let operation = operation, self.request === operation else { return }
                switch result {
                case .started:
                    if self.state != .live { self.state = .waitingForSignal }
                case .playerUnavailable:
                    self.state = self.attempts < 4 ? .waitingForPlayer : .unavailable
                case .failed:
                    self.state = .unavailable
                }
            }
        }
        hardwareQueue.async { operation.start() }
    }
}
