extension NowPlayingService {
    static func testKuGou() {
        let id = MusicApplication.kuGouID
        let app = MusicApplication(bundleID: id, pid: 70100, name: "酷狗音乐")
        precondition(MusicApplication.recognizes(id: id, name:"-", category: nil))
        let output = app.playing(icon: nil)
        let bridge = MediaRemoteBridge()
        let key = "kMRMediaRemoteNowPlayingInfo"
        let base = Date(timeIntervalSince1970: 1760000000)
        var fields: [String:Any] = [key+"Title":"窗口测试", key+"Artist":"演示", key+"Duration":240,
                                   key+"Timestamp": base, key+"ElapsedTime":35.0]
        func resolving(_ track: NowPlayingTrack?) -> NowPlayingTrack {
            select(player:app, output:output, scripted:[PlayerTests.track(.music,"其他",playing:false,duration:200)],
                   system:track, bar:nil)
        }
        let fallback = bridge.track(from:fields, bundleID:id)!
        precondition(!fallback.hasPlaybackState)
        let active = resolving(fallback)
        precondition(active.isPlaying && active.source == .system && active.position(at:base.addingTimeInterval(4)) == 39)
        let other = bridge.track(from:fields,bundleID:"com.apple.Music",playing:false)
        precondition(resolving(other).source.isOutputOnly)
        let unknown = bridge.track(from:fields,bundleID:nil,playing:true)!
        precondition(resolving(unknown).source.isOutputOnly)
        fields[key+"PlaybackRate"] = 0
        let paused = resolving(bridge.track(from:fields,bundleID:id,playing:true))
        precondition(!paused.isPlaying && paused.source == .system && paused.position(at:base.addingTimeInterval(4)) == 35)
        fields[key+"PlaybackRate"] = 1.5
        let fast = resolving(bridge.track(from:fields,bundleID:id))
        precondition(fast.position(at:base.addingTimeInterval(4)) == 41)
        precondition(fast.position(at:base.addingTimeInterval(900)) == 240)
        precondition(fast.position(at:base.addingTimeInterval(-5)) == 35)
        let local = MediaRemoteBridge.Snapshot(info:[key+"Title":"窗口测试",key+"Artist":"演示"],bundleID:id,playing:true)
        let recovered = bridge.combine(legacy:fields, local:local)!
        precondition(recovered.isPlaying && recovered.duration == 240 && recovered.elapsed == 35 && recovered.hasPosition)
        let service = NowPlayingService()
        var noRate = bridge.track(from:[key+"Title":"同一曲目",key+"ElapsedTime":31.0])!
        precondition(!service.resolvePlaybackState(noRate, at:0)!.isPlaying)
        noRate.elapsed = 32.5
        precondition(service.resolvePlaybackState(noRate, at:1.5)!.isPlaying)
        noRate.elapsed = 100
        precondition(!service.resolvePlaybackState(noRate, at:3)!.isPlaying)
        precondition(!service.resolvePlaybackState(paused, at:4)!.isPlaying)
        let statusOnly = bridge.report(legacy:nil, local:.init(info:[:],bundleID:id,playing:false))
        precondition(statusOnly.track == nil && statusOnly.playing == false && statusOnly.playerID == id)
        let legacyStatus = bridge.report(legacy:[key+"ClientBundleIdentifier":id,key+"PlaybackRate":1.0],local:nil)
        precondition(legacyStatus.track == nil && legacyStatus.playing == true && legacyStatus.playerID == id)
        let ownerOnly = MediaRemoteBridge.Snapshot(info:[:],bundleID:id,playing:nil)
        let named = bridge.combine(legacy:[key+"Title":"legacy"],local:ownerOnly)
        precondition(named?.playerID == id && resolving(named).isPlaying)
        service.activeOutput = app
        service.publish(recovered)
        service.publish(bridge.combine(legacy:nil,local:local)!)
        precondition(service.current.duration == 240 && service.current.hasPosition)
        fields[key+"ClientBundleIdentifier"] = "another.player"
        let standalone = bridge.combine(legacy:fields, local:local)!
        precondition(!standalone.hasPosition && standalone.duration == 0)
        var next = standalone
        next.title = "下一首"
        service.publish(next)
        precondition(service.current.duration == 0 && !service.current.hasPosition)
        fields[key+"Duration"] = Double.infinity
        fields[key+"ElapsedTime"] = Double.nan
        fields[key+"PlaybackRate"] = -1.0
        let invalid = bridge.track(from:fields)!
        precondition(!invalid.hasPosition && !invalid.hasPlaybackState && invalid.duration == 0)
        var extra = PlayerTests.track(.playerBar(.kuGou), "窗口测试", playing:true, duration:232)
        extra.artist = "演示"
        precondition(supplement(selected:output, from:extra)?.source == .playerBar(.kuGou))
        precondition(supplement(selected:standalone, from:extra)?.duration == 232)
        precondition(supplement(selected:next, from:extra) == nil)
        precondition(supplement(selected:other!, from:extra) == nil)
        precondition(supplement(selected:active, from:extra) == nil)
        precondition(PlayerSpectrum.Target.current(for: extra, owner:nil, routes:[]) == nil)
        print("PASS KuGou rate, owner, missing data, pause, timestamps, invalid values, session merge, no cross-player metadata")
    }
}

final class MockMedia: SystemMedia {
    var requests = [(PlayerReport) -> Void]()
    var commands = [(PlaybackCommand, String?, Bool)]()
    var jobs: [() -> Void] = []
    var seeks: [(Double, String)] = []
    var acceptSeek = true
    func seek(to seconds: Double, target: String, isCurrent: @escaping () -> Bool,
              completion: @escaping (Bool) -> Void) {
        jobs.append {
            guard isCurrent() else { return }
            self.seeks.append((seconds, target))
            completion(self.acceptSeek)
        }
    }
    func fetchNowPlaying(checkSession: Bool, completion: @escaping (PlayerReport) -> Void) {
        requests.append(completion)
    }
    func send(_ command: PlaybackCommand, target: String?, multiple: Bool, displayedPlaying: Bool?,
              isCurrent: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
        jobs.append {
            guard isCurrent() else { return }
            self.commands.append((command,target,multiple))
            completion(true)
        }
    }
    func finish() {
        let work = jobs
        jobs.removeAll()
        work.forEach { $0() }
    }
}

extension NowPlayingService {
    static func testPlaybackHandoff() {
        let mock = MockMedia()
        let service = NowPlayingService(mediaRemote:mock)
        service.running = true
        service.enabledReaders = []
        let a = OutputSession(player:PlayerTests.netease,start:1)
        let b = OutputSession(player:PlayerTests.kuGou,start:2)
        let id = b.player.bundleID
        var main = PlayerTests.track(.system, "A", playing:true, duration:260)
        main.systemBundleID = a.player.bundleID
        var latest = PlayerTests.track(.system, "B", playing:true, duration:180)
        latest.systemBundleID = id
        var events = [NowPlayingTrack]()
        service.onUpdate = { events.append($0) }
        func request(_ sessions:[OutputSession], _ item:NowPlayingTrack?) {
            service.outputsChanged(sessions)
            mock.requests.removeFirst()(PlayerReport(item))
        }
        func more(_ item:NowPlayingTrack?) {
            service.requestRefresh()
            mock.requests.removeFirst()(PlayerReport(item))
        }
        func controls() {
            for cmd:PlaybackCommand in [.previous,.toggle,.next] { precondition(service.perform(cmd)) }
            mock.finish()
            precondition(mock.commands.map { $0.0 } == [.previous,.toggle,.next])
            precondition(mock.commands.allSatisfy { $0.1 == id && $0.2 })
            mock.commands.removeAll()
            service.commandRefresh?.cancel()
        }
        request([], main)
        precondition(service.current.isEmpty && events.isEmpty && !service.perform(.toggle))
        request([a], main)
        precondition(service.current.title == "A")
        service.requestRefresh()
        service.outputsChanged([a,b])
        precondition(service.perform(.next))
        mock.requests.removeLast()(PlayerReport(main))
        precondition(service.current.title == "A")
        mock.requests.removeFirst()(PlayerReport(main))
        mock.finish()
        precondition(mock.commands.count == 1 && mock.commands[0].1 == a.player.bundleID)
        mock.commands.removeAll()
        var anonymous = main
        anonymous.systemBundleID = nil
        more(anonymous)
        precondition(service.current.title == "A")
        let bar = PlayerTests.track(.playerBar(.kuGou), "B", playing:true, duration:180)
        service.resolve(scripted: [], system:PlayerReport(main), bar:PlayerReport(bar), at:90)
        precondition(service.current.source == .playerBar(.kuGou))
        controls()
        service.resolve(scripted:[],system:PlayerReport(latest),at:100)
        precondition(service.current.playerID == id && service.current.source == .system)
        controls()
        let count = events.count
        service.resolve(scripted:[],system:.empty,at:101.4)
        precondition(service.current.title == "B" && events.count == count)
        service.resolve(scripted:[],system:.empty,at:103.2)
        precondition(service.current.title == "B" && events.count == count && service.pendingSilence != nil)
        more(latest)
        precondition(service.perform(.next))
        request([a],main)
        mock.finish()
        precondition(mock.commands.isEmpty && service.current.playerID == id && service.pendingSilence != nil)
        request([a,b],latest)
        latest.isPlaying = false
        more(latest)
        precondition(service.current.playerID == id && service.current.title == "B" && !service.current.isPlaying)
        precondition(service.perform(.toggle))
        mock.finish()
        precondition(mock.commands.count == 1 && mock.commands[0].1 == id && mock.commands[0].0 == .toggle)
        service.commandRefresh?.cancel()
        latest.isPlaying = true
        more(latest)
        precondition(service.current.title == "B")
        service.requestRefresh()
        mock.requests.removeFirst()(PlayerReport(nil,playerID:id,playing:false))
        precondition(service.current.playerID == id && !service.current.isPlaying)
        more(latest)
        precondition(service.current.title == "B")
        request([],latest)
        precondition(!service.perform(.toggle))
        request([b],nil)
        precondition(service.current.title == "B")
        more(latest)
        RunLoop.main.run(until:Date().addingTimeInterval(0.52))
        precondition(service.current.title == "B" && events.allSatisfy { !$0.isEmpty })
        request([],latest)
        let deadline = CACurrentMediaTime() + 2
        while service.current.isPlaying && CACurrentMediaTime() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(!service.current.isPlaying && service.current.title == "B" && !events.last!.isEmpty)
        request([a],main)
        precondition(service.current.title == "A" && service.current.isPlaying)
        service.outputsChanged([a])
        service.stop()
        mock.requests.removeFirst()(PlayerReport(main))
        RunLoop.main.run(until:Date().addingTimeInterval(0.35))
        precondition(service.current.isEmpty && service.pendingSilence == nil && service.activeOutput == nil)
        precondition(MediaRoute.choose(target:id,owner:nil,multiple:false) == .player(id))
        precondition(MediaRoute.choose(target:id,owner:a.player.bundleID,multiple:false) == .player(id))
        precondition(MediaRoute.choose(target:id,owner:nil,multiple:true) == .player(id))
        precondition(MediaRoute.choose(target:nil,owner:nil,multiple:true) == .unavailable)
        print("PASS real service with mock commands, no silent entry, stale response and stale tap rejection, three buttons on each source, song gap, held pause, scoped resume, new source")
    }
}

extension NowPlayingService {
    func feedOnlyForTest(_ outputs: [OutputSession]) {
        running = true
        enabledReaders = []
        outputsChanged(outputs)
    }
}

extension NowPlayingService {
    func testBar(_ client: MusicClient) {
        let bar = PlayerTests.track(.playerBar(client),"Demo",playing:true,duration:221)
        resolve(scripted:[],system:.empty,bar:PlayerReport(bar),at:CACurrentMediaTime())
    }
}

extension NowPlayingService {
    static func testKuGouRecovery() {
        let player = PlayerTests.kuGou
        let kg = OutputSession(player:player,start:1)
        let other = OutputSession(player:PlayerTests.netease,start:2)
        let playing = PlayerReport(nil,playerID:player.bundleID,playing:true,timing:PlaybackTiming(elapsed:20,duration:180),
                                   artwork:NSImage(size:NSSize(width:24,height:24)))
        let paused = PlayerReport(nil,playerID:player.bundleID,playing:false)
        let unrelated = PlayerReport(nil,playerID:other.player.bundleID,playing:true)
        var live = PlaybackObservation()
        func seen(_ active: OutputSession?, _ token: UInt64?, _ time: Double) -> Bool {
            live.reconcile(player: player, output: active, outputKnown: true, system: playing,
                           bar: .empty, now: time, mediaStart: token).additional != nil
        }
        precondition(!seen(nil, nil, 0))
        precondition(seen(nil, 1, 1) && seen(nil, 1, 2))
        precondition(!seen(kg, 1, 3) && !seen(nil, 1, 4) && !seen(nil, 1, 5))
        precondition(seen(nil, 2, 6))
        var check = PlaybackObservation()
        func validate(_ status: PlayerReport, _ output: OutputSession?, _ known: Bool, _ now: Double) -> MusicApplication? {
            check.reconcile(player:player,output:output,outputKnown:known,system:status,bar:.empty,now:now).additional
        }
        precondition(validate(.empty,nil,false,0) == nil)
        precondition(validate(unrelated,nil,false,1) == nil)
        precondition(validate(playing,nil,true,2) == nil)
        precondition(validate(playing,nil,false,3) == nil)
        precondition(validate(paused,nil,false,4) == nil)
        precondition(validate(playing,nil,false,5) == player)
        precondition(validate(playing,kg,true,6) == nil)
        precondition(validate(playing,nil,false,7) == nil)
        var clock = PlayerReport(nil,playerID:player.bundleID,timing:PlaybackTiming(elapsed:40,duration:180))
        precondition(validate(clock,nil,false,8) == nil)
        clock = PlayerReport(nil,playerID:player.bundleID,timing:PlaybackTiming(elapsed:41,duration:180))
        precondition(validate(clock,nil,false,9) == player)
        precondition(validate(clock,nil,false,13) == nil)

        let mock = MockMedia()
        let service = NowPlayingService(mediaRemote:mock)
        service.running = true
        service.enabledReaders = []
        service.applications = [player,other.player]
        defer { service.stop() }
        func poll(_ outputs: [OutputSession]?, _ report:PlayerReport) {
            if let outputs = outputs { service.outputsChanged(outputs) }
            else { service.requestRefresh() }
            mock.requests.removeFirst()(report)
        }
        poll([], .empty)
        precondition(service.current.isEmpty)
        poll(nil,playing)
        precondition(service.current.playerID == player.bundleID && service.current.isPlaying)
        poll([other],playing)
        precondition(service.current.playerID == player.bundleID && service.order.outputCount == 2)
        poll([kg,other],PlayerReport(nil,playerID:other.player.bundleID,playing:true,timing:PlaybackTiming(elapsed:2,duration:210)))
        precondition(service.current.playerID == other.player.bundleID && service.order.outputCount == 2)
        poll([kg],playing)
        precondition(service.current.playerID == other.player.bundleID && service.pendingSilence != nil)
        poll([OutputSession(player: player, start: 3)],playing)
        precondition(service.current.playerID == player.bundleID)
        poll([],playing)
        precondition(service.pendingSilence != nil && !service.perform(.toggle))
        poll([OutputSession(player:player,start:3)],paused)
        precondition(service.pendingSilence == nil && !service.current.isPlaying)
        poll(nil,playing)
        poll(nil,paused)
        precondition(service.pendingSilence == nil && !service.current.isPlaying && service.current.playerID == player.bundleID)
        poll(nil,playing)
        precondition(service.pendingSilence == nil && service.current.isPlaying)
        print("PASS KuGou recovery, stale pause, intentional pause, other owner, missed stream, moving clock, simultaneous handoff")
    }
}

extension NowPlayingService {
    static func testAllClients() {
        let players = MusicClient.allCases.enumerated().map { n, client in
            MusicApplication(bundleID: client.rawValue, pid:pid_t(82001 + n), name:client.name)
        }
        let bridge = MediaRemoteBridge()
        let prefix = "kMRMediaRemoteNowPlayingInfo"
        let now = Date()
        let base: [String:Any] = [prefix+"ElapsedTime":78.0, prefix+"Duration":213.0,
                                  prefix+"PlaybackRate":1, prefix+"Timestamp":now]
        let firstID = players[0].bundleID
        precondition(Set(MusicClient.allCases.map(\.readerKey)).count == 4)
        var pairs = 0
        for player in players {
            let client = player.client!
            let id = player.bundleID
            precondition(MusicApplication.recognizes(id:id, name:"x", category:"public.app-category.developer-tools"))
            precondition(player.owns(identifier:id+".helper.renderer"))
            precondition(!player.owns(identifier:id+".loginhelper"))
            let mock = MockMedia()
            let service = NowPlayingService(mediaRemote:mock)
            service.running = true
            service.applications = players
            service.enabledReaders = [client]
            defer { service.stop() }
            let session = OutputSession(player:player,start:1)
            service.order.observe([session])
            let timed = bridge.report(legacy:nil,local:.init(info:base,bundleID:id))
            precondition(timed.track == nil && timed.playing == true && timed.timing?.elapsed == 78)
            service.resolve(scripted:[],system:timed,at:0)
            precondition(service.current.isPlaying && service.current.playerID == id)
            precondition(service.current.hasPosition && service.current.duration == 213)
            precondition(service.current.position(at:now.addingTimeInterval(2)) == 80)
            let onlyID = MediaRemoteBridge.Snapshot(info:[:],bundleID:id)
            let old = bridge.report(legacy:base,local:onlyID)
            precondition(old.timing?.elapsed == 78 && old.timing?.duration == 213 && old.playerID == id)
            var named = base
            named[prefix+"Title"] = "Example"
            let full = bridge.report(legacy:nil,local:.init(info:named,bundleID:id))
            precondition(service.readerTarget(for:full) == nil)
            precondition(service.readerTarget(for:.empty) == player)
            service.enabledReaders = []
            precondition(service.readerTarget(for:.empty) == nil)
            let bar = PlayerReport(nil,playerID:id,timing:PlaybackTiming(elapsed:nil,duration:nil,fraction:0.62))
            service.resolve(scripted:[],system:.empty,bar:bar,at:1)
            precondition(service.current.reportedFraction == 0.62 && !service.current.hasPosition)
            let withDuration = bridge.report(legacy:nil,local:.init(info:[prefix+"Title":"A",prefix+"Duration":200],bundleID:id))
            service.resolve(scripted:[],system:withDuration,bar:bar,at:2)
            precondition(service.current.title == "A" && service.current.hasPosition && service.current.elapsed == 124)
            let renderer = bridge.report(legacy:nil,local:.init(info:base,bundleID:id + ".helper.renderer"))
            service.resolve(scripted:[],system:renderer,at:6)
            precondition(service.current.playerID == id && service.current.title == "A" && service.current.elapsed == 124)

            for second in players where second != player {
                pairs += 1
                let other = OutputSession(player:second,start:2)
                let priorTitle = service.current.title
                service.order.observe([session,other])
                service.resolve(scripted:[],system:timed,bar:bar,at:10)
                precondition(service.current.playerID == id && service.current.title == priorTitle)
                let conflict = bridge.report(legacy:base.merging([prefix+"ClientBundleIdentifier":id]) { _, new in new },
                    local:.init(info:[:],bundleID:second.bundleID,playing:true))
                precondition(conflict.playerID == second.bundleID && conflict.timing == nil)
                let playing = bridge.report(legacy:nil,local:.init(info:named,bundleID:second.bundleID))
                service.resolve(scripted:[],system:playing,at:11)
                precondition(service.current.playerID == second.bundleID && service.current.duration == 213)
                for command:PlaybackCommand in [.previous,.toggle,.next] { precondition(service.perform(command)) }
                mock.finish()
                precondition(mock.commands.map { $0.0 } == [.previous,.toggle,.next])
                precondition(mock.commands.allSatisfy { $0.1 == second.bundleID && $0.2 })
                mock.commands.removeAll()
                service.commandRefresh?.cancel()
                service.resolve(scripted:[],system:PlayerReport(nil,playerID:second.bundleID,playing:false),at:12)
                precondition(service.current.playerID == second.bundleID && !service.current.isPlaying)
                service.order.observe([session])
                service.resolve(scripted:[],system:timed,at:13)
                precondition(service.current.playerID == second.bundleID && !service.current.isPlaying)
                service.order.observe([])
                service.order.observe([session])
                service.resolve(scripted:[],system:timed,at:14)
            }
            // 冷启动时 HAL 无可读进程，仅有明确属于应用的系统播放状态。
            let fallback = NowPlayingService(mediaRemote: MockMedia())
            fallback.running = true
            fallback.applications = players
            fallback.order.observe([])
            fallback.resolve(scripted:[],system:.empty,at:0)
            precondition(fallback.current.isEmpty)
            fallback.resolve(scripted:[],system:timed,at:1)
            precondition(fallback.current.playerID == id && fallback.current.elapsed == 78 && fallback.current.isPlaying)
            fallback.stop()
        }
        precondition(pairs == 12 && firstID == MusicApplication.kuGouID)
        print("PASS four clients, 12 ordered pairs, 36 scoped control requests, title-free clocks, session-only recovery, independent permissions")
    }
}

extension NowPlayingService {
    static func testIdleClientAndLastSong() {
        let kg = PlayerTests.kuGou
        let net = PlayerTests.netease
        let kgOutput = OutputSession(player: kg, start: 22)
        let netOutput = OutputSession(player: net, start: 10)
        let remote = MockMedia()
        let service = NowPlayingService(mediaRemote: remote)
        service.running = true
        service.enabledReaders = []
        service.applications = [kg, net]
        defer { service.stop() }
        let idle = PlayerReport(nil, playerID:kg.bundleID, playing:true)
        var label = PlayerTests.track(.system, kg.name, playing:true, duration:0)
        label.systemBundleID = kg.bundleID
        label.artist = ""
        label.album = ""
        service.outputsChanged([kgOutput])
        precondition(service.current.isEmpty && !service.perform(.toggle))
        remote.requests.removeFirst()(.empty)
        RunLoop.main.run(until: Date().addingTimeInterval(0.38))
        for (index, report) in [idle,PlayerReport(label),.empty,PlayerReport(nil,playerID:kg.bundleID,playing:false)].enumerated() {
            service.resolve(scripted:[],system:report,at:Double(index))
            precondition(service.current.isEmpty && service.order.latest == nil && service.cardOwner == nil)
        }
        let cover = NSImage(size:NSSize(width:24,height:24))
        var song = PlayerTests.track(.system,"Last Song",playing:false,duration:203)
        song.artwork = cover
        song.elapsed = 54
        song.systemBundleID = net.bundleID
        service.resolve(scripted:[],system:PlayerReport(song),at:4)
        precondition(service.current.sameSong(as:song) && !service.current.isPlaying)
        precondition(service.current.artwork === cover && service.cardOwner == net)
        precondition(service.perform(.toggle))
        service.order.observe([kgOutput, netOutput])
        service.resolve(scripted:[],system:idle,at:120)
        remote.finish()
        precondition(remote.commands.count == 1 && remote.commands.first?.1 == net.bundleID && remote.commands.first?.2 == false)
        service.commandRefresh?.cancel()
        precondition(service.current.elapsed == 54 && service.current.artwork === cover && !service.current.isPlaying)
        song.artwork = nil
        song.album = ""
        song.isPlaying = true
        service.resolve(scripted:[],system:PlayerReport(song),at:121)
        precondition(service.current.isPlaying && service.current.artwork === cover && service.current.album == "Album")
        service.resolve(scripted:[],system:.empty,at:150)
        RunLoop.main.run(until: Date().addingTimeInterval(0.55))
        precondition(service.current.sameSong(as:song) && !service.current.isPlaying && service.current.artwork === cover)
        service.resolve(scripted:[],system:idle,at:2000)
        precondition(service.current.sameSong(as:song) && service.current.elapsed == 54 && service.current.positionDate == nil)
        var newSong = song
        newSong.systemBundleID = kg.bundleID
        service.resolve(scripted:[],system:PlayerReport(newSong),at:2010)
        precondition(service.current.isPlaying && service.current.playerID == kg.bundleID && service.current.artwork == nil)
        newSong.isPlaying = false
        newSong.artwork = cover
        newSong.elapsed = 62
        service.resolve(scripted:[],system:PlayerReport(newSong),at:2011)
        service.resolve(scripted:[],system:PlayerReport(label),at:2020)
        precondition(!service.current.isPlaying && service.current.title == song.title && service.current.artwork === cover)
        precondition(service.current.elapsed == 62 && service.canControl && service.perform(.toggle))
        remote.finish()
        precondition(remote.commands.count == 2 && remote.commands.last?.1 == kg.bundleID)
        service.commandRefresh?.cancel()
        newSong.isPlaying = true
        newSong.title = "Different Song"
        newSong.artwork = nil
        service.resolve(scripted:[],system:PlayerReport(newSong),at:2030)
        precondition(service.current.artwork == nil && service.current.title == newSong.title)
        service.releaseCard()
        service.resolve(scripted:[],system:PlayerReport(nil,playerID:kg.bundleID,playing:true,
                        timing:PlaybackTiming(elapsed:1,duration:120)),at:2040)
        precondition(service.current.hasPosition && service.current.isPlaying)
        service.resolve(scripted:[],system:PlayerReport(nil,playerID:kg.bundleID,playing:false),at:2041)
        precondition(service.current.isEmpty && !service.canControl)
        var native = PlayerTests.track(.music, "Already paused", playing:false, duration:180)
        native.artwork = cover
        service.resolve(scripted:[PlayerReport(native)],system:idle,at:2042)
        precondition(service.current.title == native.title && service.current.artwork === cover && service.scriptTarget == .music)
        let legacy = NowPlayingService(mediaRemote: MockMedia())
        legacy.running = true
        legacy.applications = [net,kg]
        defer { legacy.stop() }
        song.artwork = cover
        legacy.resolve(scripted:[],system:PlayerReport(song),at:1)
        let partial = PlayerReport(nil,playerID:net.bundleID,playing:true,timing:PlaybackTiming(elapsed:67,duration:203))
        legacy.resolve(scripted:[],system:partial,at:2)
        precondition(legacy.current.artwork === cover && legacy.current.title == song.title && legacy.current.elapsed == 67)
        legacy.resolve(scripted:[],system:PlayerReport(nil,playerID:net.bundleID,playing:false),at:3)
        legacy.resolve(scripted:[],system:PlayerReport(label),at:4)
        precondition(legacy.current.artwork === cover && legacy.current.elapsed == 67 && !legacy.current.isPlaying)
        print("PASS idle KuGou, no placeholder, cold paused song, 30-minute gap, real cover and controls, owner change, late artwork, native pause")
    }
}

extension NowPlayingService {
    func expireSeekForTest() {
        precondition(seekTimeout != nil)
        seekTimeout?.perform()
    }
}
