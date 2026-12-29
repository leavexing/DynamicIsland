import AppKit
import CoreAudio

enum PlayerTests {
    static let netease = MusicApplication(bundleID: "com.netease.163music", pid: 60101, name: "网易云音乐")
    static let alger = MusicApplication(bundleID: "com.alger.music", pid: 60102, name: "AlgerMusicPlayer")

    static func track(_ source: PlayerSource, _ title: String, playing: Bool, duration: Double) -> NowPlayingTrack {
        NowPlayingTrack(title: title, artist: "Artist", album: "Album", artwork: nil,
                        isPlaying: playing, source: source, elapsed: 18, duration: duration,
                        shuffleEnabled: false, favorited: false)
    }

    static let music = MusicApplication(bundleID:"com.apple.Music", pid: 71001, name:"Music")
    static let spotify = MusicApplication(bundleID:"com.spotify.client", pid: 71002, name:"Spotify")
    static let kuGou = MusicApplication(bundleID:MusicApplication.kuGouID, pid:71003, name:"酷狗音乐")

    static func selection() {
        let apple = OutputSession(player:music, start:1)
        let dog = OutputSession(player:kuGou, start:2)
        let spot = OutputSession(player:spotify, start:3)
        let a = track(.music, "A", playing:true, duration:230)
        let b = track(.spotify, "B", playing:true, duration:195)
        var remote = track(.system, "C", playing:true, duration:260)
        remote.systemBundleID = kuGou.bundleID
        var startup = PlaybackOrder()
        startup.observe([dog,apple])
        startup.update(scripted:[PlayerReport(a)],system:PlayerReport(remote),bar:.empty)
        precondition(startup.latest == kuGou)
        startup.update(scripted:[PlayerReport(a)],system:PlayerReport(a),bar:.empty)
        precondition(startup.latest == kuGou)
        startup.update(scripted:[PlayerReport(a)],system:PlayerReport(nil,playerID:kuGou.bundleID,playing:false),bar:.empty)
        precondition(startup.latest == music)
        startup.update(scripted:[PlayerReport(a)],system:.empty,bar:PlayerReport(nil,playerID:kuGou.bundleID,playing:true,timing:PlaybackTiming(elapsed:18,duration:260)))
        precondition(startup.latest == kuGou)
        startup.update(scripted:[PlayerReport(a)],system:.empty,bar:PlayerReport(nil,playerID:kuGou.bundleID,playing:false))
        precondition(startup.latest == music)
        startup.update(scripted:[PlayerReport(nil,playerID:music.bundleID,playing:false)],system:.empty,bar:.empty)
        precondition(startup.latest == nil)
        print("PASS cold start with two existing streams, status-only responses and pauses held open")
        var order = PlaybackOrder()
        order.observe([])
        order.update(scripted:[a,b].map { PlayerReport($0) },system:PlayerReport(remote),bar:.empty)
        precondition(order.priority.isEmpty)
        order.observe([apple])
        precondition(order.latest == nil)
        order.update(scripted:[PlayerReport(a)],system:.empty,bar:.empty)
        precondition(order.latest == music && order.scripts == [.music])
        order.observe([apple,dog])
        order.update(scripted:[a,b].map { PlayerReport($0) },system:PlayerReport(remote),bar:.empty)
        precondition(order.latest == kuGou)
        order.observe([apple,dog,spot])
        precondition(order.latest == kuGou)
        order.update(scripted:[PlayerReport(a),PlayerReport(b)],system:PlayerReport(remote),bar:.empty)
        precondition(order.latest == spotify && order.scripts == [.music,.spotify])
        var paused = b
        paused.isPlaying = false
        order.update(scripted:[a,paused].map { PlayerReport($0) },system:PlayerReport(remote),bar:.empty)
        precondition(order.latest == kuGou)
        order.observe([apple,dog,spot])
        precondition(order.latest == kuGou)
        order.update(scripted:[a,b].map { PlayerReport($0) },system:PlayerReport(remote),bar:.empty)
        precondition(order.latest == spotify)
        order.observe([apple,dog])
        precondition(order.latest == kuGou)
        remote.isPlaying = false
        order.update(scripted:[a].map { PlayerReport($0) },system:PlayerReport(remote),bar:.empty)
        precondition(order.latest == music)
        remote.isPlaying = true
        order.update(scripted:[a].map { PlayerReport($0) },system:PlayerReport(remote),bar:.empty)
        precondition(order.latest == kuGou)
        let restart = OutputSession(player:music,start:4)
        order.observe([dog,restart])
        precondition(order.latest == kuGou)
        order.update(scripted:[PlayerReport(a)],system:PlayerReport(remote),bar:.empty)
        precondition(order.latest == music)
        order.observe([])
        precondition(order.priority.isEmpty && order.latest == nil)
        order.observe(nil)
        precondition(order.fallback(scripted:[paused],system:nil).isEmpty)
        precondition(order.fallback(scripted:[a],system:nil).source == .music)
        precondition(order.fallback(scripted:[a],system:remote).source == .system)
        precondition(order.fallback(scripted:[a,b],system:remote).source == .spotify)
        precondition(order.fallback(scripted:[a,paused],system:remote).source == .system)
        var system = remote
        system.title = a.title
        var native = a
        native.duration = 0
        native.elapsed = 45
        func selected() -> NowPlayingTrack {
            NowPlayingService.select(player:music, output:music.playing(icon:nil),scripted:[b,native],
                                     system:system, bar:nil)
        }
        precondition(selected().elapsed == 45 && selected().duration == 0)
        system.systemBundleID = music.bundleID
        precondition(selected().duration == 260 && selected().elapsed == 18)
        system.album = "Other album"
        precondition(selected().duration == 0)
        system.album = native.album
        system.artist = "Another"
        precondition(selected().duration == 0)
        precondition(PlayerSpectrum.Target.current(for: kuGou.playing(icon:nil), owner:nil, routes:[]) == nil)
        precondition(!PlayerSource.playerBar(.kuGou).supportsLibraryActions && !PlayerSource.system.supportsLibraryActions)
        print("PASS latest active wins across Music, Spotify, KuGou, explicit pauses and resumes, timestamp order, older OS playback and matching timing")
    }

    static func recognition() {
        for name in ["QQ音乐", "酷狗音乐", "汽水音樂", "酷我音乐", "AlgerMusicPlayer", "NeteaseMusic"] {
            precondition(MusicApplication.recognizes(id: "sample", name: name, category: nil))
        }
        for app in [netease, alger] {
            precondition(MusicApplication.recognizes(id: app.bundleID, name: "Other", category: nil))
            precondition(app.owns(pid: app.pid, identifier: nil))
            precondition(app.owns(pid: 0, identifier: app.bundleID + ".helper.Renderer"))
            precondition(!app.owns(pid: 0, identifier: app.bundleID + ".helperImposter"))
            precondition(!app.owns(pid: 1, identifier: "com.apple.messages"))
        }
        precondition(MusicApplication.recognizes(id: "other", name: "Other", category: "public.app-category.music"))
        precondition(MusicApplication.recognizes(id: "com.apple.Music", name: "Music", category: "public.app-category.music"))
        precondition(MusicApplication.recognizes(id: "com.spotify.client", name: "Spotify", category: "public.app-category.music"))
        precondition(!MusicApplication.recognizes(id: "com.tencent.qq", name: "QQ", category: nil))
        precondition(!MusicApplication.recognizes(id: "com.apple.Safari", name: "Safari", category: nil))
        print("PASS category, player and helper recognition, unrelated chat/browser excluded")
    }

    static func monitor() {
        guard #available(macOS 14.2, *) else { return }
        let test = SimulatedStatus()
        let monitor = MusicOutputMonitor(status: test)
        var received: [[OutputSession]] = []
        func waitFor(_ ready: () -> Bool) {
            let deadline = CACurrentMediaTime() + 2
            while !ready() && CACurrentMediaTime() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        func settle() {
            // A quiet period is relevant only when verifying that no new event was delivered.
            let until = CACurrentMediaTime() + 0.12
            waitFor { CACurrentMediaTime() >= until }
        }
        let callback: MusicOutputMonitor.Report = { value in
            precondition(Thread.isMainThread)
            received.append(value!)
        }
        func check(_ expected: [MusicApplication], line: UInt = #line) {
            if received.last?.map(\.player) == expected {
                settle()
            } else {
                waitFor { received.last?.map(\.player) == expected }
            }
            precondition(received.last?.map(\.player) == expected,
                         "Line \(line): wanted \(expected.map(\.name)), history \(received.map { $0.map { $0.player.name } })")
        }
        monitor.observe([netease, alger], onChange: callback)
        check([])
        precondition(received.count == 1 && test.watchIDs() == [1,10,11,12])
        test.signal(10,playing:true)
        check([netease])
        test.signal(12,playing:true)
        check([netease,alger])
        let stable = received.count
        test.signal(11,playing:true)
        test.signal(10,playing:false)
        test.signal(12,playing:true)
        check([netease,alger])
        precondition(received.count == stable)
        test.signal(11,playing:false)
        test.signal(10,playing:true)
        check([netease,alger])
        precondition(received.count == stable)
        monitor.observe([alger,netease],onChange:callback)
        check([netease,alger])
        precondition(received.count == stable)
        test.signal(12,playing:false)
        check([netease])
        test.signal(10,playing:false)
        check([])
        test.signal(12,playing:true)
        test.signal(10,playing:true)
        check([alger,netease])
        test.signal(10,playing:false)
        check([alger])
        test.signal(12,playing:false)
        check([])
        test.signal(10,playing:true)
        test.signal(12,playing:true)
        check([netease,alger])
        let count = received.count
        test.signal(12,playing:false)
        monitor.stop()
        waitFor { test.watchIDs().isEmpty }
        settle()
        precondition(received.count == count && test.watchIDs().isEmpty)
        monitor.observe([netease,alger],onChange:callback)
        check([netease])
        monitor.observe([],onChange:callback)
        check([])
        precondition(test.watchIDs().isEmpty)
        monitor.stop()
        print("PASS overlapping outputs in both start orders, helper deduplication, staggered stops, restart, rescan, stop and wake")
    }
}

private final class SimulatedStatus: OutputStatusReading {
    private let mutex = NSLock()
    private var watched: [AudioObjectID:(DispatchQueue, AudioObjectPropertyListenerBlock)] = [:]
    private var active: Set<AudioObjectID> = [13]
    func processList() -> [AudioObjectID]? { [10,11,12,13] }
    func number(_ id: AudioObjectID, _ key: AudioObjectPropertySelector) -> UInt32? {
        if key == kAudioProcessPropertyPID { return id == 10 ? UInt32(PlayerTests.netease.pid) : 60000 + id }
        precondition(key == kAudioProcessPropertyIsRunningOutput)
        mutex.lock()
        defer { mutex.unlock() }
        return active.contains(id) ? 1 : 0
    }
    func bundleID(_ id: AudioObjectID) -> String? {
        [11:"com.netease.163music.helper",12:"com.alger.music.helper.Renderer",13:"com.chat.helper"][id]
    }
    func listen(_ id: AudioObjectID, _ key: AudioObjectPropertySelector, start: Bool,
                queue: DispatchQueue, handler: @escaping AudioObjectPropertyListenerBlock) -> Bool {
        precondition(key == (id == 1 ? kAudioHardwarePropertyProcessObjectList : kAudioProcessPropertyIsRunningOutput))
        mutex.lock()
        defer { mutex.unlock() }
        if start { precondition(watched[id] == nil); watched[id] = (queue, handler) }
        else { precondition(watched.removeValue(forKey: id) != nil) }
        return true
    }
    func watchIDs() -> Set<AudioObjectID> {
        mutex.lock()
        defer { mutex.unlock() }
        return Set(watched.keys)
    }
    func signal(_ id: AudioObjectID, playing: Bool) {
        mutex.lock()
        if playing { active.insert(id) } else { active.remove(id) }
        let (q, callback) = watched[id]!
        mutex.unlock()
        q.async {
            var property = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            callback(1, &property)
        }
    }
}

extension SimulatedStatus {
    func processObject(for pid: pid_t) -> AudioObjectID? {
        pid == PlayerTests.kuGou.pid ? 44 : nil
    }

    func setSilently(_ id: AudioObjectID, _ playing: Bool) {
        mutex.lock()
        defer { mutex.unlock() }
        if playing { active.insert(id) } else { active.remove(id) }
    }
}

extension PlayerTests {
    static func testUnlistedKuGou() {
        guard #available(macOS 14.2, *) else { return }
        let status = SimulatedStatus()
        let monitor = MusicOutputMonitor(status: status)
        defer { monitor.stop() }
        var events = [[MusicApplication]]()
        func waitFor(_ expected: [MusicApplication]) {
            let deadline = CACurrentMediaTime() + 2
            while events.last != expected && CACurrentMediaTime() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(events.last == expected && monitor.knownOutputs.contains(kuGou))
        }
        monitor.observe([kuGou]) { events.append($0!.map(\.player)) }
        waitFor([])
        precondition(status.watchIDs() == [1,44])
        status.setSilently(44,true)
        monitor.retryIfNeeded()
        waitFor([kuGou])
        status.setSilently(44,false)
        monitor.retryIfNeeded()
        waitFor([])
        status.signal(44,playing:true)
        waitFor([kuGou])
        precondition(events.count == 4)
        print("PASS unlisted KuGou process found by PID, missed start and stop notifications, normal restart")
    }
}
