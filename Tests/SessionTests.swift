import AppKit

enum SessionTests {
    static func event(_ payload: [String: Any], diff: Bool = false) -> Data {
        try! JSONSerialization.data(withJSONObject: ["type": "data", "diff": diff, "payload": payload])
    }

    static func run() {
        let icon = try! Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/icon-1024.png"))
        let date = Date(timeIntervalSince1970: 1_760_001_111)
        let capabilities: [[String: Any]] = [[ "id": 0, "enabled": true ], ["id": 1, "enabled": true],
                                              ["id": 2, "enabled": true], ["id": 4, "enabled": true],
                                              ["id": 5, "enabled": false]]
        var decoder = SessionDecoder()
        for client in MusicClient.allCases {
            var metadata: [String: Any] = ["processIdentifier": 70023, "bundleIdentifier": client.rawValue + ".helper.renderer",
                "playing": true, "title": "第一曲", "artist": "演示", "durationMicros": 201_500_000,
                "elapsedTimeMicros": 32_250_000, "timestampEpochMicros": date.timeIntervalSince1970 * 1_000_000,
                "playbackRate": 1.5, "supportedCommands": capabilities]
            let first = try! decoder.decode(event(metadata))!
            let track = first.report.track!
            precondition(track.playerID == client.rawValue && track.hasPosition && track.isPlaying && track.artwork == nil)
            precondition(track.duration == 201.5 && track.position(at: date.addingTimeInterval(2)) == 35.25)
            precondition(first.commandID(.toggle, target: client.rawValue) == 1)
            precondition(first.commandID(.toggle, target: client.rawValue, displayedPlaying: false) == 0)
            precondition(first.commandID(.previous, target: client.rawValue) == nil)
            precondition(first.commandID(.next, target: client.rawValue) == 4)
            precondition(first.commandID(.next, target: "other.player") == nil)
            let image = try! decoder.decode(event(["artworkData": icon.base64EncodedString()], diff: true))!
            let thumbnail = image.report.track!.artwork!
            precondition(thumbnail.size.width <= 192 && thumbnail.size.height <= 192)
            let player = MusicApplication(bundleID: client.rawValue, pid: 70023, name: client.name)
            let detailed = try! JSONSerialization.data(withJSONObject: [metadata])
            let lookup = SessionDecoder.targeted(detailed, player: player)!
            precondition(lookup.report.track?.duration == 201.5)
            let ambiguous = try! JSONSerialization.data(withJSONObject: [metadata, metadata])
            precondition(SessionDecoder.targeted(ambiguous, player: player) == nil)
            let paired = PlayerDetails.merge(first.report, with: image.report)
            precondition(paired.track?.artwork === thumbnail)
            let paused = try! decoder.decode(event(["playing": false, "elapsedTimeMicros": 59_000_000], diff: true))!
            precondition(paused.report.track?.artwork === thumbnail && paused.commandID(.toggle, target: client.rawValue) == 0)
            precondition(paused.report.track?.position(at: date.addingTimeInterval(8)) == 59)
            let seek = try! decoder.decode(event(["playing": true, "elapsedTimeMicros": 0, "timestampEpochMicros": NSNull(),
                                               "supportedCommands": [["id": 2, "enabled": true]]], diff: true))!
            precondition(seek.report.track?.elapsed == 0 && seek.report.track?.positionDate == nil)
            precondition(seek.commandID(.toggle, target: client.rawValue) == 2)
            metadata["title"] = "第二曲"
            metadata.removeValue(forKey: "elapsedTimeMicros")
            let next = try! decoder.decode(event(metadata))!
            precondition(next.report.track?.artwork == nil && next.report.track?.hasPosition == false)
            let unrelated = PlayerDetails.merge(next.report, with: image.report)
            precondition(unrelated.track?.artwork == nil && unrelated.track?.hasPosition == false)
            metadata.removeValue(forKey: "title")
            metadata["artworkData"] = icon.base64EncodedString()
            let partial = try! decoder.decode(event(metadata))!
            precondition(partial.report.track == nil && partial.report.timing?.duration == 201.5 && partial.report.artwork != nil)
            let clear = try! decoder.decode(event([:]))
            precondition(clear == nil)
            do {
                _ = try decoder.decode(event(["playing": true], diff: true))
                preconditionFailure("orphan event")
            } catch {}
        }
        let a = event(["title": "片段"]), b = event([:])
        let bytes = a + Data([10]) + b + Data([10])
        var lines = SessionLines()
        var decoded = [Data]()
        for byte in bytes { try! lines.consume(Data([byte])) { decoded.append($0) } }
        precondition(decoded == [a, b])
        var limited = SessionLines(limit: 4)
        do { try limited.consume(Data(repeating: 1, count: 5)) { _ in }; preconditionFailure() } catch {}
        print("PASS Now Playing stream across four clients, delayed cover, playback rate, microseconds, clear, seek, command support and bounded framing")
        process()
    }

    // 子进程仅发送模拟事件，验证真实管道、参数与退出码，不加载媒体框架。
    static func process() {
        let fake = #"""
        if [ "$1" = stream ]; then
            printf '%s\n' '{"type":"data","diff":false,"payload":{"processIdentifier":71230,"bundleIdentifier":"com.kugou.mac.Music","title":"测试","playing":true,"supportedCommands":[{"id":1,"enabled":true},{"id":4,"enabled":true},{"id":5,"enabled":false}]}}'
            exec /bin/sleep 6
        fi
        if [ "$1" = get ] && [ "$4" = --bundle-id=com.kugou.mac.Music ]; then
            printf '%s\n' '[{"processIdentifier":71230,"bundleIdentifier":"com.kugou.mac.Music","title":"测试","playing":true,"durationMicros":220000000,"elapsedTimeMicros":26100000}]'
            exit 0
        fi
        if [ "$1" = seek ]; then
            [ "$2" = 43250000 ] && [ "$DI_MEDIA_TARGET" = 71230 ]
            exit $?
        fi
        [ "$1" = send ] && [ "$2" = 1 ] && [ "$DI_MEDIA_TARGET" = 71230 ]
        """#
        let tool = MediaAdapterTool(executable: URL(fileURLWithPath: "/bin/sh"), prefix: ["-c", fake, "fixture"])
        let playback = SystemPlayback(tool: tool)
        func wait(line: UInt = #line, _ ready: () -> Bool) {
            let deadline = Date().addingTimeInterval(2.5)
            while !ready() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(ready(), "timeout at line \(line)")
        }
        var updates = 0
        playback.observe { updates += 1 }
        wait { updates == 1 }
        precondition(playback.session?.report.track?.title == "测试")
        var updated = false
        playback.fetchNowPlaying(checkSession: true) { updated = $0.track?.title == "测试" }
        precondition(updated)
        let player = MusicApplication(bundleID: MusicClient.kuGou.rawValue, pid: 71230, name: "酷狗音乐")
        let partial = playback.session!.report
        let pending = playback.detailsForOutput(player, system: partial)
        precondition(pending.track?.hasPosition == false)
        wait { updates == 2 }
        let filled = playback.detailsForOutput(player, system: partial)
        precondition(filled.track?.elapsed == 26.1 && filled.track?.duration == 220)
        for (command, expected) in [(PlaybackCommand.toggle, true), (.previous, false), (.next, false)] {
            var sent: Bool?
            playback.send(command, target: MusicClient.kuGou.rawValue, multiple: true, isCurrent: { true }) { sent = $0 }
            wait { sent != nil }
            precondition(sent == expected)
        }
        var sought: Bool?
        playback.seek(to:43.25, target:player.bundleID, isCurrent:{ true }) { sought = $0 }
        wait { sought != nil }
        precondition(sought == true)
        playback.seek(to:43.25, target:"other.player", isCurrent:{ true }) { sought = $0 }
        precondition(sought == false)
        playback.seek(to:43.25, target:player.bundleID, isCurrent:{ false }) { _ in preconditionFailure() }
        print("PASS media helper seek in microseconds, owner and stale selection guard")
        let nextOutput = playback.detailsForOutput(player, system: partial, outputStart: 41)
        precondition(nextOutput.track?.hasPosition == false)
        let pause = PlayerReport(nil, playerID:player.bundleID, playing:false)
        let interrupted = playback.detailsForOutput(player, system:pause, outputStart:41)
        precondition(interrupted.playing == false && interrupted.track == nil)
        RunLoop.main.run(until:Date().addingTimeInterval(0.08))
        precondition(updates == 2)
        playback.send(.toggle, target: MusicClient.kuGou.rawValue, multiple: false, isCurrent: { false }) { _ in
            preconditionFailure("stale command was delivered")
        }
        playback.observe(nil)
        precondition(playback.session == nil)
        playback.observe { updates += 1 }
        wait { updates == 3 }
        playback.observe(nil)
        precondition(playback.session == nil && updates == 3)
        let pausedFixture = #"""
        if [ "$1" = stream ]; then
            printf '%s\n' '{"type":"data","diff":false,"payload":{"processIdentifier":71230,"bundleIdentifier":"com.kugou.mac.Music","title":"暂停曲目","playing":false,"supportedCommands":[{"id":0,"enabled":true},{"id":1,"enabled":false}]}}'
            exec /bin/sleep 6
        fi
        [ "$1" = send ] && [ "$2" = 0 ] && [ "$DI_MEDIA_TARGET" = 71230 ]
        """#
        let pausedPlayback = SystemPlayback(tool: MediaAdapterTool(executable: URL(fileURLWithPath: "/bin/sh"),
                                                                  prefix: ["-c", pausedFixture, "fixture"]))
        pausedPlayback.observe {}
        wait { pausedPlayback.session?.report.playing == false }
        var resumed: Bool?
        pausedPlayback.send(.toggle, target: player.bundleID, multiple: false, displayedPlaying: false,
                            isCurrent: { true }) { resumed = $0 }
        wait { resumed != nil }
        precondition(resumed == true)
        pausedPlayback.observe(nil)
        print("PASS simulated child process, PID-scoped play and pause, disabled control, unsuccessful send, stale event rejection and restart")
    }
}
