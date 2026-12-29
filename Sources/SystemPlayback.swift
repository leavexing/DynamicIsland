import AppKit

/// 辅助进程只传输系统媒体信息。不给它音频输入，不读取窗口，也不写曲目缓存。
struct MediaAdapterTool {
    let executable: URL
    let prefix: [String]

    static var bundled: Self? {
        guard let resource = Bundle.main.resourceURL, let frameworks = Bundle.main.privateFrameworksURL else { return nil }
        let script = resource.appendingPathComponent("mediaremote-adapter.pl")
        let framework = frameworks.appendingPathComponent("MediaRemoteAdapter.framework")
        let perl = URL(fileURLWithPath: "/usr/bin/perl")
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: perl.path), fm.isReadableFile(atPath: script.path),
              fm.isReadableFile(atPath: framework.appendingPathComponent("MediaRemoteAdapter").path) else { return nil }
        return Self(executable: perl, prefix: [script.path, framework.path])
    }

    func process(_ arguments: [String], expectedPID: pid_t? = nil) -> Process {
        let task = Process()
        task.executableURL = executable
        task.arguments = prefix + arguments
        var env = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("MEDIAREMOTEADAPTER_") && !$0.key.hasPrefix("PERL") && !$0.key.hasPrefix("DI_MEDIA_")
        }
        env["DI_MEDIA_PARENT"] = String(getpid())
        if let pid = expectedPID { env["DI_MEDIA_TARGET"] = String(pid) }
        task.environment = env
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        return task
    }
}

/// 订阅活跃媒体会话。状态和进程的所有权在主线程管理，管道读取与封面缩放在后台进行。
final class SystemPlayback: SystemMedia {
    private let fallback: SystemMedia
    private let tool: MediaAdapterTool?
    private let details = PlayerDetails()
    private var stream: Process?
    private weak var pendingSeek: Process?
    private var sends: [ObjectIdentifier: Process] = [:]
    private var retry: DispatchWorkItem?
    private var retryDelay: Double = 1
    private var onChange: (() -> Void)?
    private(set) var session: PlaybackSession?
    private(set) var playbackStart: UInt64 = 0
    private var receivedEvent = false
    private(set) var unavailable = false
    private let reader = DispatchQueue(label: "com.local.dynamicisland.media-stream", qos: .utility)

    init(tool: MediaAdapterTool? = .bundled, fallback: SystemMedia = MediaRemoteBridge()) {
        self.tool = tool
        self.fallback = fallback
    }

    func observe(_ callback: (() -> Void)?) {
        onChange = callback
        if callback != nil {
            if stream == nil && retry == nil { start() }
            return
        }
        retry?.cancel()
        retry = nil
        retryDelay = 1
        unavailable = false
        details.reset()
        session = nil
        if let task = stream { stream = nil; Self.stop(task) }
        for task in sends.values { Self.stop(task) }
        sends.removeAll()
    }

    static func stop(_ task: Process) {
        guard task.isRunning else { return }
        task.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if task.isRunning { kill(task.processIdentifier, SIGKILL) }
        }
    }

    private func start() {
        guard onChange != nil, let tool = tool else { unavailable = true; return }
        let process = tool.process(["stream", "--micros", "--allow-missing-title", "--debounce=65"])
        let pipe = Pipe()
        process.standardOutput = pipe
        receivedEvent = false
        stream = process
        do { try process.run() } catch { disconnected(process); return }
        let handle = pipe.fileHandleForReading
        reader.async { [weak self] in
            var lines = SessionLines()
            var decoder = SessionDecoder()
            do {
                var storage = [UInt8](repeating: 0, count: 65536)
                while true {
                    // Pipe 会一直打开，单次 read 收到一批数据就交给解析器。
                    let count = storage.withUnsafeMutableBytes { Darwin.read(handle.fileDescriptor, $0.baseAddress, $0.count) }
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { break }
                    let bytes = Data(storage.prefix(count))
                    try autoreleasepool {
                        try lines.consume(bytes) { data in
                            let event = try decoder.decode(data)
                            DispatchQueue.main.async { [weak self] in
                                guard let self = self, self.stream === process else { return }
                                self.receivedEvent = true
                                self.unavailable = false
                                self.retryDelay = 1
                                // 只有切换应用或恢复播放才是新的起播事件。封面和时间更新不算。
                                if let next = event, next.report.playing == true,
                                   self.session?.pid != next.pid || self.session?.report.playing != true ||
                                   self.session?.report.playerID != next.report.playerID {
                                    self.playbackStart &+= 1
                                }
                                self.session = event
                                self.onChange?()
                            }
                        }
                    }
                }
            } catch { /* 数据流不完整时舍弃增量状态，重新读取完整会话。 */ }
            try? handle.close()
            DispatchQueue.main.async { [weak self] in self?.disconnected(process) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self = self, self.stream === process, !self.receivedEvent else { return }
            self.disconnected(process)
        }
    }

    private func disconnected(_ task: Process) {
        guard stream === task else { return }
        stream = nil
        Self.stop(task)
        details.reset()
        session = nil
        unavailable = true
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.onChange != nil, self.stream == nil else { return }
            self.retry = nil
            self.start()
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(60, retryDelay * 2)
        onChange?()
    }

    func detailsForOutput(_ player: MusicApplication?, system: PlayerReport, outputStart: UInt64? = nil) -> PlayerReport {
        guard let player = player, player.client != nil, let tool = tool, onChange != nil,
              receivedEvent || unavailable else { details.reset(); return system }
        let owned = player.owns(identifier: system.playerID)
        let base = owned ? system : .empty
        let pid = player.owns(identifier: session?.report.playerID) ? session?.pid : nil
        let extra = details.supplement(base, player: player, outputStart: outputStart, livePID: pid, tool: tool) {
            [weak self] in self?.onChange?()
        }
        return extra.playerID != nil ? extra : system
    }

    func fetchNowPlaying(checkSession: Bool, completion: @escaping (PlayerReport) -> Void) {
        if let live = session?.report { completion(live); return }
        fallback.fetchNowPlaying(checkSession: checkSession) { [weak self] report in
            completion(self?.session?.report ?? report)
        }
    }

    func send(_ command: PlaybackCommand, target: String?, multiple: Bool, displayedPlaying: Bool? = nil,
              isCurrent: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
        guard isCurrent() else { return }
        guard let target = target, let session = session, session.report.playerID == target,
              let tool = tool else {
            // 系统焦点不在岛上这款播放器时，只允许发送到指定应用。
            fallback.send(command, target: target, multiple: multiple || session != nil,
                          displayedPlaying: displayedPlaying,
                          isCurrent: isCurrent, completion: completion)
            return
        }
        guard let id = session.commandID(command, target: target, displayedPlaying: displayedPlaying) else { completion(false); return }
        let task = tool.process(["send", String(id)], expectedPID: session.pid)
        runCommand(task, resetDetails: command != .toggle, isCurrent: isCurrent, completion: completion)
    }

    func cancelSeek() {
        guard let task = pendingSeek else { return }
        pendingSeek = nil
        sends.removeValue(forKey: ObjectIdentifier(task))
        Self.stop(task)
    }

    func seek(to seconds: Double, target: String, isCurrent: @escaping () -> Bool,
              completion: @escaping (Bool) -> Void) {
        guard isCurrent() else { return }
        cancelSeek()
        guard seconds >= 0, let micros = Int64(exactly: (seconds * 1_000_000).rounded()) else {
            completion(false)
            return
        }
        guard let session = session, let tool = tool else {
            fallback.seek(to: seconds, target: target, isCurrent: isCurrent, completion: completion)
            return
        }
        guard session.report.playerID == target else { completion(false); return }
        let task = tool.process(["seek", String(micros)], expectedPID: session.pid)
        pendingSeek = task
        runCommand(task, resetDetails: true, isCurrent: isCurrent, completion: completion)
    }

    private func runCommand(_ task: Process, resetDetails: Bool, isCurrent: @escaping () -> Bool,
                            completion: @escaping (Bool) -> Void) {
        let key = ObjectIdentifier(task)
        task.terminationHandler = { [weak self] process in
            let accepted = process.terminationReason == .exit && process.terminationStatus == 0
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.sends.removeValue(forKey: key) != nil, isCurrent() else { return }
                if accepted && resetDetails { self.details.reset() }
                completion(accepted)
            }
        }
        do {
            try task.run()
            sends[key] = task
        } catch {
            completion(false)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self, let outstanding = self.sends.removeValue(forKey: key) else { return }
            Self.stop(outstanding)
            if isCurrent() { completion(false) }
        }
    }
}
