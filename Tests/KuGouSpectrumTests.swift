import AppKit
import CoreAudio

/// 重现各播放器的主进程、音频辅助进程和无关进程。测试不会申请权限或读取设备。
enum KuGouSpectrumTests {
    private final class Outputs: OutputStatusReading {
        let owner: MusicApplication
        init(_ owner: MusicApplication = PlayerTests.kuGou) { self.owner = owner }
        var active: Set<AudioObjectID> = [60]
        var reused = false
        func processList() -> [AudioObjectID]? { [60, 61, 62, 63] }
        func processObject(for pid: pid_t) -> AudioObjectID? { pid == owner.pid ? 60 : nil }
        func bundleID(_ id: AudioObjectID) -> String? {
            switch id {
            case 60: return owner.bundleID
            case 61, 62: return owner.bundleID + ".helper.renderer"
            default: return "com.apple.Safari"
            }
        }
        func number(_ id: AudioObjectID, _ key: AudioObjectPropertySelector) -> UInt32? {
            if key == kAudioProcessPropertyPID {
                return id == 60 && !reused ? UInt32(owner.pid) : 85000 + id
            }
            return active.contains(id) ? 1 : 0
        }
        func listen(_ id: AudioObjectID, _ key: AudioObjectPropertySelector, start: Bool, queue: DispatchQueue,
                    handler: @escaping AudioObjectPropertyListenerBlock) -> Bool { true }
    }

    private final class Tap: PlayerAudioTap {
        var onBands: (([CGFloat]) -> Void)?
        var onStart: ((PlayerSpectrum.Target) -> Void)?
        var onStop: (() -> Void)?
        var onPause: (() -> Void)?
        var result: AudioSpectrumTap.StartResult = .started
        func start(for player: PlayerSpectrum.Target, onBands: @escaping ([CGFloat]) -> Void) -> AudioSpectrumTap.StartResult {
            self.onBands = onBands
            DispatchQueue.main.async { self.onStart?(player) }
            return result
        }
        func pause() { DispatchQueue.main.async { self.onPause?() } }
        func stop() { DispatchQueue.main.async { self.onStop?() } }
    }

    static func run() {
        guard #available(macOS 14.2, *) else { return }
        let status = Outputs()
        let app = status.owner
        let monitor = MusicOutputMonitor(status: status)
        defer { monitor.stop() }
        var starts = [UInt64]()
        var changes = [MusicApplication]()
        monitor.onRouteChange = { changes.append($0) }
        func wait(line: UInt = #line, _ done: () -> Bool) {
            let until = Date().addingTimeInterval(2)
            while !done() && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(done(), "timeout at \(line)")
        }
        let bundle = URL(fileURLWithPath: "/Applications/NeteaseMusic.app")
        let renderer = bundle.appendingPathComponent("Contents/Frameworks/NeteaseMusic Helper.app/Contents/MacOS/helper")
        precondition(MusicApplication.containsHelper(renderer, in: bundle))
        precondition(!MusicApplication.containsHelper(renderer, in: URL(fileURLWithPath: "/Applications/NeteaseMusic 2.app")))
        precondition(!MusicApplication.containsHelper(bundle.appendingPathComponent("Contents-other/foreign"), in: bundle))
        let clients = MusicClient.allCases.enumerated().map {
            MusicApplication(bundleID: $0.element.rawValue, pid: pid_t(72000 + $0.offset), name: $0.element.name)
        } + [PlayerTests.alger, PlayerTests.music, PlayerTests.spotify]
        for player in clients {
            let outputs = Outputs(player)
            outputs.active = [61, 62, 63]
            let source = MusicOutputMonitor(status: outputs)
            defer { source.stop() }
            source.observe([player]) { sessions in precondition(sessions?.map { $0.player } == [player]) }
            wait { source.audioRoutes[player] == [61, 62] }
            let identity = PlayerSpectrum.Target(pid: player.pid, bundleID: player.bundleID, launchDate: Date())
            var system = PlayerTests.track(.system, "示例", playing: true, duration: 180)
            system.systemBundleID = player.bundleID + ".helper.renderer"
            var tracks = [system, player.playing(icon: nil)]
            if let client = player.client {
                tracks.append(PlayerTests.track(.playerBar(client), "示例", playing: true, duration: 180))
            }
            if let scripted = player.scriptedPlayer {
                tracks.append(PlayerTests.track(scripted == .music ? .music : .spotify, "示例", playing: true, duration: 180))
            }
            for track in tracks {
                let chosen = PlayerSpectrum.Target.current(for: track, owner: player, routes: [62, 61, 62]) { _ in identity }!
                precondition(chosen.audioObjects == [61, 62])
                let objects = AudioSpectrumTap.verifiedObjects(for: chosen, status: outputs) { pid, _ in pid == 85061 }
                precondition(objects == [61])
                var unrelated = chosen
                unrelated.audioObjects = [63]
                precondition(AudioSpectrumTap.verifiedObjects(for: unrelated, status: outputs) { _, _ in true }.isEmpty)
            }
            outputs.active = [60]
            source.retryIfNeeded()
            wait { source.audioRoutes[player] == [60] }
            precondition(AudioSpectrumTap.verifiedObjects(for: identity, status: outputs) { _, _ in false } == [60])
        }
        let browser = MusicApplication(bundleID: "com.apple.Safari", pid: 94000, name: "网易云音乐")
        precondition(PlayerSpectrum.Target.current(for: browser.playing(icon: nil), owner: browser, routes: [63]) { _ in
            PlayerSpectrum.Target(pid: browser.pid, bundleID: browser.bundleID, launchDate: nil)
        } == nil)
        print("PASS seven desktop players, system, bar and output routes, verified helpers, browser exclusion")

        func observe() {
            monitor.observe([app]) { sessions in starts.append(sessions!.first!.start) }
        }
        observe()
        wait { monitor.audioRoutes[app] == [60] }
        let identity = PlayerSpectrum.Target(pid: app.pid, bundleID: app.bundleID, launchDate: Date())
        var song = PlayerTests.track(.system, "示例", playing: true, duration: 200)
        song.systemBundleID = app.bundleID
        func select(_ track: NowPlayingTrack) -> PlayerSpectrum.Target? {
            PlayerSpectrum.Target.current(for: track, owner: app, routes: monitor.audioRoutes[app] ?? []) { _ in identity }
        }
        let target = select(song)!
        precondition(target.audioObjects == [60] && select(app.playing(icon: nil)) == target)
        precondition(select(PlayerTests.track(.playerBar(.kuGou), "示例", playing:true, duration:200)) == target)
        precondition(select(PlayerTests.netease.playing(icon:nil)) == nil)
        precondition(PlayerSpectrum.Target.current(for: song, owner: app, routes: [60]) { _ in
            PlayerSpectrum.Target(pid: app.pid, bundleID: "another.player", launchDate: nil)
        } == nil)
        song.isPlaying = false
        precondition(select(song) == nil)
        song.isPlaying = true
        func verified(_ value: PlayerSpectrum.Target) -> [AudioObjectID] {
            AudioSpectrumTap.verifiedObjects(for: value, status: status) { pid, _ in pid == 85061 }
        }
        precondition(verified(target) == [60])
        status.reused = true
        precondition(verified(target).isEmpty)
        status.reused = false

        var started = [PlayerSpectrum.Target]()
        var stopped = 0, paused = 0
        var samples = [[CGFloat]]()
        let first = Tap(), second = Tap()
        for tap in [first, second] {
            tap.onStart = { started.append($0) }
            tap.onStop = { stopped += 1 }
            tap.onPause = { paused += 1 }
        }
        var taps = [first, second]
        let spectrum = PlayerSpectrum { taps.removeFirst() }
        spectrum.onBands = { samples.append($0) }
        spectrum.update(for: target)
        wait { spectrum.state == .waitingForSignal && started == [target] }
        let levels: [CGFloat] = [0.12, 0.45, 0.26, 0.64, 0.35, 0.41, 0.22]
        first.onBands?(levels)
        precondition(spectrum.state == .live && samples == [levels])
        spectrum.update(for: target)
        status.active = [61, 62, 63]
        monitor.retryIfNeeded()
        wait { monitor.audioRoutes[app] == [61, 62] }
        let next = select(song)!
        precondition(next != target && verified(next) == [61])
        precondition(starts.count == 1 && changes == [app])
        let stale = first.onBands
        spectrum.update(for: next)
        wait { spectrum.state == .waitingForSignal && started == [target, next] }
        precondition(stopped == 0)
        stale?(levels)
        precondition(samples.count == 1)
        first.onBands?(levels)
        precondition(spectrum.state == .live && samples.count == 2)
        let beforePause = first.onBands
        spectrum.pause()
        wait { paused == 1 && spectrum.state == .idle }
        beforePause?(levels)
        precondition(samples.count == 2)
        spectrum.update(for: next)
        wait { spectrum.state == .waitingForSignal && started.count == 3 }
        precondition(stopped == 0)
        first.onBands?(levels)
        precondition(samples.count == 3)
        for n in 0..<100 {
            song.title = "曲目 \(n)"
            spectrum.update(for: select(song))
        }
        let other = PlayerSpectrum.Target(pid: PlayerTests.netease.pid, bundleID: PlayerTests.netease.bundleID, launchDate: nil)
        spectrum.update(for: other)
        wait { stopped == 1 && started.count == 4 && spectrum.state == .waitingForSignal }
        first.onBands?(levels)
        precondition(samples.count == 3)
        second.onBands?(levels)
        precondition(samples.count == 4)
        spectrum.update(for: nil)
        wait { stopped == 2 && spectrum.state == .idle }
        second.onBands?(levels)
        precondition(samples.count == 4)
        print("PASS 100 same-player songs, helper handoff, PID reuse, pause/resume, source switch and stale callbacks")

        let denied = Tap()
        denied.result = .failed
        var attempts = 0, failures = 0
        denied.onStart = { _ in attempts += 1 }
        let limited = PlayerSpectrum { denied }
        limited.onCaptureFailure = { failures += 1 }
        limited.update(for: target)
        wait { limited.state == .unavailable && failures == 1 }
        for route in [next, target, other, target] {
            limited.stop()
            limited.update(for: route)
            wait { limited.state == .unavailable }
        }
        precondition(attempts == 1 && failures == 1)
        denied.result = .started
        limited.allowRetry()
        limited.update(for: next)
        wait { limited.state == .waitingForSignal && attempts == 2 }
        limited.stop()
        print("PASS failed capture does not retry across tracks or players until explicit enable")
    }
}
