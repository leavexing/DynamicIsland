
extension IslandController {
    static func testExternalPlayerUI() {
        let c = IslandController()
        c.isUserClosed = false
        c.realSpectrumEnabled = true
        defer { c.stop() }
        let view = c.islandView
        c.panel.contentView = view
        let open = view.subviews.compactMap { $0 as? NSButton }.first!
        var actions = [Int]()
        view.onPrevious = { actions.append(5) }
        view.onPlayPause = { actions.append(2) }
        view.onNext = { actions.append(4) }
        var opens = 0
        view.onOpenPlayer = { opens += 1 }
        let buttons = view.subviews.compactMap { $0 as? IslandButton }
        let row = view.subviews.first { $0 is ProgressRowView } as! ProgressRowView
        let wave = view.subviews.first { $0 is WaveformView }!
        let card = view.subviews.first { $0 is TrackCardView }!
        let labels = card.subviews.compactMap { $0 as? NSTextField }
        let art = card.subviews.compactMap { $0 as? ArtworkView }.last!
        let app = PlayerTests.netease
        let icon = NSImage(size: NSSize(width: 32, height: 32))
        let output = app.playing(icon: icon)
        var session = PlayerTests.track(.system, "External", playing: true, duration: 225)
        func render(_ t: CGFloat, floating: Bool = false) {
            c.progress = t
            c.targetProgress = t
            c.isFloating = floating
            view.isFloating = floating
            view.progress = t
            view.frame.size = floating ? NSSize(width: 330, height: 144) :
                NSSize(width: 254 + 148 * t, height: 32 + 130 * t)
            view.layoutSubtreeIfNeeded()
        }
        c.isAutoHidden = true
        c.panel.alphaValue = 0
        c.panelAlpha = 0
        c.panel.ignoresMouseEvents = true
        c.handle(track: output)
        precondition(!c.isAutoHidden && !c.panel.ignoresMouseEvents && c.timer != nil)
        c.updatePanelAlpha(delta: 0.2)
        precondition(c.panel.alphaValue == 1)
        render(0)
        precondition(open.isHidden && row.isHidden && art.image === icon)
        precondition(c.spectrum.state == .idle && wave.layer!.sublayers!.allSatisfy { $0.animation(forKey:"rhythm") != nil })
        for floating in [false, true, false] {
            render(1, floating: floating)
            precondition(!open.isHidden && open.isEnabled && view.bounds.contains(open.frame))
            c.updateProgressIfVisible(now:CACurrentMediaTime())
            precondition(!row.isHidden && row.isPlaying)
            precondition(!row.frame.intersects(open.frame))
            let indicator = row.subviews.compactMap { $0 as? ProgressBarView }.first!
            precondition(indicator.isIndeterminate && indicator.fraction == 0)
            let active = buttons.filter { !$0.isHidden && $0.acceptsInput }
            precondition(active.count == 3 && active.allSatisfy { view.bounds.contains($0.frame) })
            precondition(active.map { $0.accessibilityLabel()! } == ["上一首","暂停","下一首"])
            active.forEach { $0.onClick?() }
            precondition(actions == [5,2,4])
            actions.removeAll()
            precondition(labels.map(\.stringValue) == [app.name, "正在播放"])
            precondition(labels[0].alphaValue == 1 && art.image === icon)
            precondition(!c.liked && !c.shuffleOn)
            c.handleFavorite()
            c.handleShuffle()
            precondition(!c.liked && !c.shuffleOn)
            _ = open.sendAction(open.action, to: open.target)
        }
        precondition(opens == 3)
        c.handle(track: session)
        render(1)
        precondition(open.isHidden && !row.isHidden && row.isPlaying && c.spectrum.state == .idle)
        precondition(labels[0].stringValue == session.title)
        precondition(buttons.filter { !$0.isHidden && $0.acceptsInput }.count == 3)
        precondition(buttons.first!.isHidden && buttons.last!.isHidden)
        session.source = .playerBar(.kuGou)
        c.handle(track: session)
        render(0)
        precondition(open.isHidden && row.isHidden && !row.isPlaying)
        for floating in [false, true, false] {
            render(1, floating:floating)
            precondition(!row.isHidden && !open.isHidden && row.isPlaying)
            precondition(!row.frame.intersects(open.frame) && view.bounds.contains(open.frame))
            let active = buttons.filter { !$0.isHidden && $0.acceptsInput }
            precondition(active.count == 3 && active.allSatisfy { view.bounds.contains($0.frame) })
            active.forEach { $0.onClick?() }
            precondition(actions == [5,2,4])
            actions.removeAll()
        }
        session.source = .music
        c.realSpectrumEnabled = false
        c.handle(track: session)
        render(1)
        precondition(buttons.allSatisfy { !$0.isHidden && $0.acceptsInput })
        c.handle(track: output)
        render(1)
        precondition(!open.isHidden && !row.isHidden && row.isPlaying && art.image === icon)
        c.handle(track: .empty)
        render(0)
        precondition(c.currentTrack.isEmpty && c.isAutoHidden && open.isHidden && buttons.allSatisfy { $0.isHidden && !$0.acceptsInput })
        c.tick()
        precondition(c.isAutoHidden)
        c.handle(track: PlayerTests.alger.playing(icon: nil))
        render(1)
        precondition(!c.isAutoHidden && !open.isHidden && art.image == nil)
        precondition(labels[0].stringValue == PlayerTests.alger.name && c.spectrum.state == .idle)
        print("PASS automatic reappearance, compact/expanded/floating, open button, metadata upgrade, per-player controls, no audio tap")
    }
}

extension IslandController {
    static func testKuGouTiming() {
        let c = IslandController()
        c.isUserClosed = false
        c.panel.contentView = c.islandView
        defer { c.stop() }
        var track = PlayerTests.track(.system, "演示", playing:true, duration:204)
        track.elapsed = 35
        track.systemBundleID = MusicApplication.kuGouID
        c.handle(track:track)
        c.anchorTime -= 4.2
        let reference = c.anchorTime
        c.handle(track:track)
        precondition(reference == c.anchorTime && c.liveElapsed(at:reference + 4.2) > 39)
        track.isPlaying = false
        c.handle(track:track)
        let frozen = c.liveElapsed(at:CACurrentMediaTime()+10)
        precondition(frozen >= 39 && frozen < 40)
        track.isPlaying = true
        c.handle(track:track)
        precondition(abs(c.liveElapsed(at:c.anchorTime)-frozen) < 0.1)
        track.elapsed = 0
        c.handle(track:track)
        precondition(c.anchorElapsed == 0)
        c.anchorTime -= 3
        c.handle(track:track)
        precondition(c.liveElapsed(at:CACurrentMediaTime()) >= 3)
        track.title = "另一首"
        track.elapsed = 12
        track.positionDate = Date(timeIntervalSinceNow:-6)
        c.handle(track:track)
        precondition(abs(c.anchorElapsed - 18) < 0.1)
        print("PASS static elapsed, pause/resume, seek to zero, same zero, new timestamp on change")
    }
}

extension IslandController {
    static func testButtonEvents() {
        for client in MusicClient.allCases {
            testButtonEvents(client)
        }
        print("PASS 72 mouse clicks through each client and provider, plus a pressed button cancelled on handoff")
    }

    private static func testButtonEvents(_ client: MusicClient) {
        let media = MockMedia()
        let service = NowPlayingService(mediaRemote:media)
        let c = IslandController(service:service)
        c.lastHapticDate = .distantFuture
        c.isUserClosed = false
        c.realSpectrumEnabled = false
        c.panel.contentView = c.islandView
        c.connectControls()
        defer { c.stop() }
        let player = MusicApplication(bundleID:client.rawValue,pid:83124,name:client.name)
        let first = OutputSession(player:player,start:1)
        let second = OutputSession(player:PlayerTests.alger,start:2)
        let buttons = c.islandView.subviews.compactMap { $0 as? IslandButton }
        func event(_ button:IslandButton, _ type:NSEvent.EventType) -> NSEvent {
            let pt = button.convert(NSPoint(x:button.bounds.midX, y:button.bounds.midY),to:nil)
            return NSEvent.mouseEvent(with:type,location:pt,modifierFlags:[],timestamp:0,
                                      windowNumber:c.panel.windowNumber,context:nil,eventNumber:1,
                                      clickCount:1,pressure:1)!
        }
        for floating in [false,true] {
            c.isFloating = floating
            c.progress = 1
            c.targetProgress = 1
            c.islandView.isFloating = floating
            c.islandView.progress = 1
            c.panel.setContentSize(floating ? NSSize(width:330,height:144) : NSSize(width:402,height:162))
            for level in 0...2 {
                service.feedOnlyForTest([first])
                if level == 0 {
                    media.requests.removeFirst()(PlayerReport(nil, playerID:player.bundleID, playing:true,
                        artwork:NSImage(size:NSSize(width:24,height:24))))
                } else if level == 1 {
                    var track = PlayerTests.track(.system,"Demo",playing:true,duration:221)
                    track.systemBundleID = first.player.bundleID
                    media.requests.removeFirst()(PlayerReport(track))
                } else {
                    media.requests.removeFirst()(.empty)
                    service.testBar(client)
                }
                c.islandView.layoutSubtreeIfNeeded()
                for button in buttons[1...3] {
                    precondition(button.acceptsInput && !button.isHidden)
                    let center = NSPoint(x:button.frame.midX, y:button.frame.midY)
                    let inWindow = c.islandView.convert(center, to:c.islandView.superview)
                    let hit = c.islandView.hitTest(inWindow)
                    precondition(hit === button, "Control intercepted by " + String(describing: hit))
                    hit?.mouseDown(with:event(button,.leftMouseDown))
                    hit?.mouseUp(with:event(button,.leftMouseUp))
                }
                media.finish()
                precondition(media.commands.map { $0.0 } == [.previous,.toggle,.next])
                precondition(media.commands.allSatisfy { $0.1 == client.rawValue && !$0.2 })
                media.commands.removeAll()
            }
        }
        c.islandView.disabledCommands = [.previous, .next]
        c.islandView.layoutSubtreeIfNeeded()
        precondition(!buttons[1].acceptsInput && !buttons[3].acceptsInput && buttons[2].acceptsInput)
        precondition(!buttons[1].accessibilityPerformPress() && !buttons[3].accessibilityPerformPress())
        precondition(buttons[1].alphaValue < buttons[2].alphaValue)
        c.islandView.disabledCommands = []
        c.islandView.layoutSubtreeIfNeeded()
        precondition(buttons[1].acceptsInput && buttons[3].acceptsInput)
        precondition(buttons[2].accessibilityPerformPress())
        precondition(!buttons[0].accessibilityPerformPress())
        media.finish()
        precondition(media.commands.map { $0.0 } == [.toggle])
        media.commands.removeAll()
        buttons[1].mouseDown(with:event(buttons[1],.leftMouseDown))
        service.feedOnlyForTest([first,second])
        var nextSong = PlayerTests.track(.system,"Next",playing:true,duration:240)
        nextSong.systemBundleID = second.player.bundleID
        media.requests.removeFirst()(PlayerReport(nextSong))
        buttons[1].mouseUp(with:event(buttons[1],.leftMouseUp))
        media.finish()
        precondition(media.commands.isEmpty)
    }
}

extension IslandController {
    static func testFourPlayerRows() {
        let media = MockMedia()
        let service = NowPlayingService(mediaRemote:media)
        let c = IslandController(service:service)
        c.isUserClosed = false
        c.realSpectrumEnabled = false
        c.panel.contentView = c.islandView
        c.connectControls()
        defer { c.stop() }
        let view = c.islandView
        let row = view.subviews.compactMap { $0 as? ProgressRowView }.first!
        let controls = view.subviews.compactMap { $0 as? IslandButton }
        let bar = row.subviews.compactMap { $0 as? ProgressBarView }.first!
        let labels = row.subviews.compactMap { $0 as? NSTextField }
        let glow = bar.layer!.sublayers!.first { $0.name == "progressGlow" }!
        let sweep = bar.layer!.sublayers!.first!.sublayers!.first!
        func render(_ floating: Bool,_ expanded: Bool = true) {
            c.isFloating = floating
            c.progress = expanded ? 1 : 0
            c.targetProgress = c.progress
            view.isFloating = floating
            view.progress = c.progress
            view.frame.size = floating ? NSSize(width:330,height:144) :
                (expanded ? NSSize(width:402,height:162) : NSSize(width:254,height:32))
            c.nextProgressUpdate = 0
            c.updateProgressIfVisible(now:CACurrentMediaTime())
            view.layoutSubtreeIfNeeded()
            c.adjustTimerIfNeeded()
        }
        for (index,client) in MusicClient.allCases.enumerated() {
            let player = MusicApplication(bundleID:client.rawValue,pid:pid_t(81001+index),name:client.name)
            let output = OutputSession(player:player,start:UInt64(index+1))
            for floating in [false,true] {
                service.feedOnlyForTest([output])
                media.requests.removeFirst()(PlayerReport(nil,playerID:player.bundleID,playing:true,
                    artwork:NSImage(size:NSSize(width:24,height:24))))
                render(floating)
                precondition(!c.isAutoHidden && !row.isHidden && row.isPlaying && view.bounds.contains(row.frame))
                precondition(bar.fraction == 0 && bar.isIndeterminate && !sweep.isHidden && glow.opacity == 0)
                precondition(labels.allSatisfy(\.isHidden) && (c.timer == nil || !floating))
                precondition(controls.filter { !$0.isHidden }.allSatisfy { !row.frame.intersects($0.frame) })
                let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                precondition((sweep.animation(forKey:"progressSweep") != nil) == !reduced)
                view.setOptimisticPlaying(false)
                precondition(sweep.isHidden && sweep.animationKeys()?.isEmpty != false)
                view.setOptimisticPlaying(true)
                precondition(!sweep.isHidden)
                service.feedOnlyForTest([output])
                media.requests.removeFirst()(PlayerReport(nil,playerID:player.bundleID,playing:true,
                    timing:PlaybackTiming(elapsed:nil,duration:nil,fraction:0.625)))
                view.layoutSubtreeIfNeeded()
                precondition(bar.fraction == 0.625 && !bar.isIndeterminate && sweep.isHidden && glow.opacity > 0)
                precondition(labels[0].isHidden && !labels[1].isHidden && labels[1].stringValue == "63%")
                service.feedOnlyForTest([output])
                media.requests.removeFirst()(PlayerReport(nil,playerID:player.bundleID,playing:true,
                    timing:PlaybackTiming(elapsed:78,duration:213)))
                view.layoutSubtreeIfNeeded()
                precondition(abs(bar.fraction - 78.0/213) < 0.01 && glow.opacity > 0)
                precondition(labels.map(\.stringValue) == (floating ? ["01:18","-02:15"] : ["1:18","-2:15"]))
                precondition(bar.frame.minX > labels[0].frame.maxX && bar.frame.maxX < labels[1].frame.minX)
                render(false,false)
                precondition(row.isHidden && !row.isPlaying && glow.opacity == 0 && sweep.isHidden)
            }
        }
        print("PASS expanded and floating for all four apps, no stale progress, 8 timing/percent/sweep transitions, collapse and pause stop animation")
    }
}

extension IslandController {
    static func testRetainedCard() {
        let media = MockMedia()
        let service = NowPlayingService(mediaRemote: media)
        let c = IslandController(service: service)
        c.isUserClosed = false
        c.realSpectrumEnabled = false
        let view = c.islandView
        c.panel.contentView = view
        c.connectControls()
        defer { c.stop() }
        let kg = PlayerTests.kuGou
        let first = OutputSession(player: kg, start: 1)
        let other = OutputSession(player: PlayerTests.netease, start: 2)
        let row = view.subviews.compactMap { $0 as? ProgressRowView }.first!
        let bar = row.subviews.compactMap { $0 as? ProgressBarView }.first!
        let wave = view.subviews.compactMap { $0 as? WaveformView }.first!
        let play = view.subviews.compactMap { $0 as? IslandButton }[2]
        let card = view.subviews.compactMap { $0 as? TrackCardView }.first!
        let subtitle = card.subviews.compactMap { $0 as? NSTextField }[1]
        func render(_ expanded: Bool, floating: Bool = false) {
            c.progress = expanded ? 1 : 0
            c.targetProgress = c.progress
            c.isFloating = floating
            view.isFloating = floating
            view.progress = c.progress
            view.frame.size = floating ? NSSize(width: 330, height: 144) :
                (expanded ? NSSize(width: 402, height: 162) : NSSize(width: 254, height: 32))
            c.nextProgressUpdate = 0
            c.updateProgressIfVisible(now: CACurrentMediaTime())
            view.layoutSubtreeIfNeeded()
            c.adjustTimerIfNeeded()
        }

        var song = PlayerTests.track(.system,"保留的曲目",playing:true,duration:200)
        song.systemBundleID = kg.bundleID
        let cover = NSImage(size: NSSize(width: 24, height: 24))
        song.artwork = cover
        service.feedOnlyForTest([])
        var history = song
        history.isPlaying = false
        media.requests.removeFirst()(PlayerReport(history))
        precondition(service.current.isEmpty)
        service.feedOnlyForTest([first])
        precondition(service.current.isEmpty)
        media.requests.removeFirst()(PlayerReport(song))
        render(true)
        precondition(row.isPlaying && play.accessibilityLabel() == "暂停")

        song.isPlaying = false
        song.elapsed = 57
        song.artwork = nil
        service.feedOnlyForTest([])
        media.requests.removeFirst()(PlayerReport(song))
        precondition(!service.current.isPlaying && service.current.artwork === cover)
        for (expanded, floating) in [(false,false), (true,false), (true,true)] {
            render(expanded, floating:floating)
            precondition(!c.isAutoHidden && !c.panel.ignoresMouseEvents && c.targetPanelAlpha == 1)
            precondition(c.currentTrack.title == song.title && c.currentTrack.artwork === cover)
            precondition(c.liveElapsed(at:c.anchorTime + 120) == 57 && !row.isPlaying)
            precondition(c.spectrum.state == .idle && wave.layer!.sublayers!.allSatisfy { $0.animation(forKey:"rhythm") == nil })
            if expanded {
                precondition(abs(bar.fraction - 57.0 / 200) < 0.0001)
                precondition(play.acceptsInput && play.accessibilityLabel() == "播放")
            }
        }
        precondition(play.accessibilityPerformPress())
        media.finish()
        precondition(media.commands.count == 1 && media.commands.first?.1 == kg.bundleID)
        service.feedOnlyForTest([first])
        media.requests.removeFirst()(.empty)
        precondition(c.currentTrack.title == song.title && c.currentTrack.artwork === cover)
        precondition(!c.currentTrack.isPlaying && !row.isPlaying && c.isFloating)
        song.isPlaying = true
        service.feedOnlyForTest([first])
        media.requests.removeFirst()(PlayerReport(song))
        precondition(c.currentTrack.isPlaying && row.isPlaying && c.isFloating && c.currentTrack.artwork === cover)
        service.feedOnlyForTest([first,other])
        media.requests.removeFirst()(.empty)
        precondition(c.currentTrack.playerID == kg.bundleID)
        service.feedOnlyForTest([first,other])
        media.requests.removeFirst()(PlayerReport(nil, playerID:other.player.bundleID, playing:true,
            timing:PlaybackTiming(elapsed:12,duration:200),artwork:NSImage(size:NSSize(width:24,height:24))))
        service.feedOnlyForTest([first,other])
        media.requests.removeFirst()(PlayerReport(nil, playerID:other.player.bundleID, playing:false))
        precondition(!c.currentTrack.isPlaying && subtitle.stringValue == "已暂停")
        precondition(c.currentTrack.playerID == other.player.bundleID && !c.isAutoHidden)
        print("PASS paused card and progress remain visible in three modes, controls resume same owner, audio first and previous source stays behind")
    }
}

extension IslandController {
    static func testScrubbing() {
        let media = MockMedia()
        let service = NowPlayingService(mediaRemote: media)
        let c = IslandController(service: service)
        let view = c.islandView
        c.isUserClosed = false
        c.realSpectrumEnabled = false
        c.panel.contentView = view
        c.connectControls()
        defer { c.stop() }
        let row = view.progressRow
        let bar = row.subviews.compactMap { $0 as? ProgressBarView }.first!
        let labels = row.subviews.compactMap { $0 as? NSTextField }
        let output = OutputSession(player: PlayerTests.kuGou, start: 1)
        var song = PlayerTests.track(.system, "Test Track", playing:true, duration:200)
        song.systemBundleID = output.player.bundleID
        func receive(_ item: NowPlayingTrack) {
            service.feedOnlyForTest([output])
            media.requests.removeLast()(PlayerReport(item))
            view.layoutSubtreeIfNeeded()
        }
        func event(_ type: NSEvent.EventType, _ fraction: CGFloat) -> NSEvent {
            let point = NSPoint(x: bar.frame.minX + bar.frame.width * fraction, y: bar.frame.midY)
            let location = row.convert(point, to:nil)
            return NSEvent.mouseEvent(with:type, location:location, modifierFlags:[], timestamp:0,
                                      windowNumber:c.panel.windowNumber, context:nil, eventNumber:1,
                                      clickCount:1, pressure:1)!
        }
        func down(_ fraction: CGFloat) {
            let e = event(.leftMouseDown, fraction)
            let target = view.hitTest(e.locationInWindow)
            precondition(target === row, "unexpected progress hit \(String(describing: target))")
            target?.mouseDown(with:e)
            precondition(row.isScrubbing && !c.isDragging)
        }
        let track = bar.layer!.sublayers![0], fill = bar.layer!.sublayers![1]
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func checkTimeScale(pressed: Bool, checkSpring: Bool = false) {
            let expected: CGFloat = pressed ? (reduced ? 1.05 : 1.12) : 1
            for label in labels {
                let layer = label.layer!
                let t = layer.transform
                precondition(abs(t.m11 - expected) < 0.001 && abs(t.m22 - expected) < 0.001)
                let dx = (0.5 - layer.anchorPoint.x) * layer.bounds.width
                let dy = (0.5 - layer.anchorPoint.y) * layer.bounds.height
                precondition(abs(t.m41 + dx * (t.m11 - 1)) < 0.001 && abs(t.m42 + dy * (t.m22 - 1)) < 0.001)
                if checkSpring {
                    let spring = layer.animation(forKey:"scrubSpring") as? CASpringAnimation
                    let other = track.animation(forKey:"scrubSpring") as? CASpringAnimation
                    precondition((spring != nil) == !reduced)
                    precondition(spring?.duration == other?.duration && spring?.stiffness == other?.stiffness &&
                                 spring?.damping == other?.damping && spring?.mass == other?.mass)
                }
            }
        }
        func checkTimeAxis() {
            let axis = bar.frame.midY
            precondition(abs(track.position.y - bar.bounds.midY) < 0.001 &&
                         abs(fill.position.y - track.position.y) < 0.001)
            for label in labels {
                let baseline = label.frame.minY + label.firstBaselineOffsetFromTop
                precondition(abs(baseline - label.font!.capHeight / 2 - axis) <= 0.26)
            }
        }
        for floating in [false, true] {
            c.progress = 1
            c.targetProgress = 1
            c.isFloating = floating
            view.isFloating = floating
            view.progress = 1
            view.frame.size = floating ? NSSize(width:330,height:144) : NSSize(width:402,height:162)
            song.isPlaying = true
            song.elapsed = 18
            receive(song)
            c.refreshProgress()
            view.layoutSubtreeIfNeeded()
            let frame = bar.frame
            let count = media.seeks.count
            checkTimeAxis()
            checkTimeScale(pressed:false)
            down(0.25)
            checkTimeAxis()
            checkTimeScale(pressed:true, checkSpring:true)
            precondition(abs(track.transform.m22 - (reduced ? 1.25 : 1.72)) < 0.001)
            precondition(abs(bar.fraction - 0.25) < 0.001 && track.transform.m22 > 1)
            precondition(track.transform.m22 == fill.transform.m22 && track.transform.m11 == 1)
            precondition((track.animation(forKey:"scrubSpring") is CASpringAnimation) == !reduced)
            for step in 0...100 {
                row.mouseDragged(with:event(.leftMouseDragged, CGFloat(step) / 100))
            }
            row.mouseDragged(with:event(.leftMouseDragged, -0.5))
            precondition(bar.fraction == 0)
            row.mouseDragged(with:event(.leftMouseDragged, 1.1))
            precondition(labels.last!.stringValue == (floating ? "-00:00" : "-0:00"))
            precondition(bar.fraction == 1)
            row.mouseDragged(with:event(.leftMouseDragged, 0.75))
            c.updateExpansionTarget(now: CACurrentMediaTime()+1)
            song.elapsed = 19
            receive(song)
            c.refreshProgress()
            precondition(bar.frame == frame && abs(bar.fraction-0.75) < 0.0001 && c.targetProgress == 1,
                         "geometry \(bar.frame) vs \(frame), ratio \(bar.fraction), target \(c.targetProgress)")
            checkTimeScale(pressed:true)
            precondition(labels.first!.stringValue == (floating ? "02:30" : "2:30"))
            precondition(labels.last!.stringValue == (floating ? "-00:50" : "-0:50"))
            precondition(media.jobs.isEmpty && media.seeks.count == count)
            // 模拟长按，在未显示的测试面板提交图层前核对松开动画。
            Thread.sleep(forTimeInterval:0.11)
            row.mouseUp(with:event(.leftMouseUp, 0.75))
            checkTimeScale(pressed:false, checkSpring:true)
            media.finish()
            precondition(!row.isScrubbing && !c.isDragging && media.seeks.count == count+1)
            precondition(abs(media.seeks.last!.0 - 150) < 0.01 && media.seeks.last!.1 == song.playerID)
            receive(song)
            precondition(abs(bar.fraction - 0.75) < 0.01 && service.seekPreview != nil)
            song.elapsed = 150
            receive(song)
            precondition(service.seekPreview == nil && abs(bar.fraction - 0.75) < 0.01)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            precondition(track.transform.m22 == 1 && fill.transform.m22 == 1)
            checkTimeAxis()
            checkTimeScale(pressed:false)
            song.isPlaying = false
            receive(song)
            down(0.4)
            row.mouseUp(with:event(.leftMouseUp, 0.4))
            media.finish()
            precondition(abs(media.seeks.last!.0 - 80) < 0.01 && media.commands.isEmpty && !row.isPlaying)
            song.elapsed = 80
            receive(song)
            precondition(labels.last!.stringValue == (floating ? "-02:00" : "-2:00"))
            precondition(service.seekPreview == nil && abs(bar.fraction-0.4) < 0.001)
            media.acceptSeek = false
            down(0.6)
            row.mouseUp(with:event(.leftMouseUp, 0.6))
            media.finish()
            precondition(service.seekPreview == nil && abs(bar.fraction-0.4) < 0.001)
            media.acceptSeek = true
            song.isPlaying = true
            receive(song)
            down(0.52)
            song.title += "a"
            receive(song)
            precondition(!row.isScrubbing && track.transform.m22 == 1)
            checkTimeScale(pressed:false)
            row.mouseUp(with:event(.leftMouseUp, 0.91))
            precondition(media.jobs.isEmpty)
            down(0.2)
            row.mouseUp(with:event(.leftMouseUp, 0.2))
            song.title += "b"
            receive(song)
            media.finish()
            precondition(media.seeks.count == count + 3 && service.seekPreview == nil)
        }
        song.isPlaying = false
        song.elapsed = 50
        receive(song)
        let attempts = media.seeks.count
        for fraction: CGFloat in [0.3, 0.85] {
            down(fraction)
            row.mouseUp(with:event(.leftMouseUp, fraction))
        }
        media.finish()
        precondition(media.seeks.count == attempts + 1 && abs(media.seeks.last!.0 - 170) < 0.01)
        precondition(abs(bar.fraction - 0.85) < 0.001)
        service.expireSeekForTest()
        precondition(abs(bar.fraction - 0.25) < 0.001 && service.seekPreview == nil)
        precondition(service.playbackStatus.contains("未确认跳转"))
        precondition(!service.seek(to:.infinity) && !service.seek(to:.nan))
        song.isPlaying = true
        song.title = "No clock"
        song.duration = 0
        song.hasPosition = false
        receive(song)
        precondition(!service.canSeek && !service.seek(to:10))
        row.mouseDown(with:event(.leftMouseDown, 0.2))
        precondition(!row.isScrubbing && !service.seek(to:.nan))
        print("PASS click/drag in both modes, synchronized time label scale and spring, limits, live labels, playback during drag, pause, failed seek and track change")
    }
}
