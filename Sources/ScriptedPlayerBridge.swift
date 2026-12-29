import AppKit

/// AppleScript 通道：直接和「音乐」/ Spotify 对话，能拿到歌曲信息、封面、播放进度，
/// 并读写随机播放与收藏。
final class ScriptedPlayerBridge {
    enum Player: String, CaseIterable {
        case music
        case spotify

        var bundleID: String {
            switch self {
            case .music: return "com.apple.Music"
            case .spotify: return "com.spotify.client"
            }
        }

        var appName: String {
            switch self {
            case .music: return "Music"
            case .spotify: return "Spotify"
            }
        }
    }

    private let queue = DispatchQueue(label: "com.local.dynamicisland.applescript", qos: .utility)
    private var compiledScripts: [String: NSAppleScript] = [:]
    private var failedScripts: Set<String> = []
    private struct CachedArtwork {
        let title: String
        let artist: String
        let album: String
        let image: NSImage?
        let readAt: CFTimeInterval
    }
    private var artworkCache: [Player: CachedArtwork] = [:]
    private var backoffUntil: [Player: Date] = [:]
    private var readInFlight = false  // 仅主线程访问

    /// 同时播放时需要知道每一个应用的状态，暂停但保留音频设备的应用不能占据灵动岛。
    func fetch(only allowed: Set<Player>?, completion: @escaping ([PlayerReport]) -> Void) {
        guard !readInFlight, allowed?.isEmpty != true else { completion([]); return }
        let players = runningPlayers().filter { allowed?.contains($0) ?? true }
        guard !players.isEmpty else { completion([]); return }
        // 等待自动化授权或网络封面时，不能阻塞另一个播放器上岛，也不积压读取任务。
        readInFlight = true
        let timeout = Timer(timeInterval: 0.8, repeats: false) { _ in completion([]) }
        RunLoop.main.add(timeout, forMode: .common)
        queue.async { [weak self] in
            guard let self = self else { return }
            var result: [PlayerReport] = []
            for player in players where Date() >= (self.backoffUntil[player] ?? .distantPast) {
                if let track = self.readTrack(from: player) { result.append(track) }
            }
            DispatchQueue.main.async {
                self.readInFlight = false
                guard timeout.isValid else { return }
                timeout.invalidate()
                completion(result)
            }
        }
    }

    // MARK: - 读取

    private func runningPlayers() -> [Player] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            Player.allCases.first { $0.bundleID == app.bundleIdentifier }
        }
    }

    private func readTrack(from player: Player) -> PlayerReport? {
        let application = player == .music ? "/System/Applications/Music.app" : player.appName
        let shuffleExpression = player == .music ? "shuffle enabled" : "shuffling"
        let tempoExpression = player == .music ? "bpm of trackRef" : "0"
        let favoriteExpression = player == .music ? "favorited of trackRef" : "loved of trackRef"

        func metadataScript(includeFavorite: Bool) -> String {
            let readFavorite = includeFavorite ? """
                try
                    set favoriteValue to \(favoriteExpression)
                end try
            """ : ""
            return """
            tell application "\(application)"
                set trackRef to missing value
                set trackName to ""
                try
                    set trackRef to current track
                    set trackName to name of trackRef
                end try
                set playingFlag to missing value
                try
                    set playingFlag to (player state is playing)
                end try
                if trackName is "" then return {playingFlag, "", "", "", 0, 0, false, false, 0}
                set artistName to ""
                try
                    set artistName to artist of trackRef
                end try
                set albumName to ""
                try
                    set albumName to album of trackRef
                end try
                set positionValue to 0
                try
                    set positionValue to player position
                end try
                set durationValue to 0
                try
                    set durationValue to duration of trackRef
                end try
                set shuffleValue to false
                try
                    set shuffleValue to \(shuffleExpression)
                end try
                set favoriteValue to false
            \(readFavorite)
                set tempoValue to 0
                try
                    set tempoValue to \(tempoExpression)
                end try
                return {playingFlag, trackName, artistName, albumName, positionValue, durationValue, shuffleValue, favoriteValue, tempoValue}
            end tell
            """
        }

        let withFavorite = metadataScript(includeFavorite: true)
        let source = compiledScript(withFavorite) != nil ? withFavorite : metadataScript(includeFavorite: false)
        guard let fields = run(source, backoffOnFailure: player), fields.numberOfItems == 9 else { return nil }
        let flag = fields.atIndex(1)
        let hasState = flag?.descriptorType == typeBoolean || flag?.descriptorType == typeTrue
            || flag?.descriptorType == typeFalse
        let isPlaying = flag?.booleanValue ?? false
        guard let title = NowPlayingTrack.normalizedTitle(fields.atIndex(2)?.stringValue) else {
            return PlayerReport(nil, playerID: player.bundleID, playing: hasState ? isPlaying : nil)
        }
        let tempo = Int(fields.atIndex(9)?.int32Value ?? 0)
        let artist = fields.atIndex(3)?.stringValue ?? ""
        let album = fields.atIndex(4)?.stringValue ?? ""
        let position = fields.atIndex(5)?.doubleValue ?? 0
        var trackDuration = fields.atIndex(6)?.doubleValue ?? 0
        if player == .spotify && trackDuration > 10_000 {
            trackDuration = trackDuration / 1000.0
        }

        let artwork: NSImage?
        // 先收到曲名时封面可能尚未就绪。缺图时低频重试，成功后沿用到下一首。
        if let cached = artworkCache[player], cached.title == title, cached.artist == artist, cached.album == album,
           cached.image != nil || CACurrentMediaTime() - cached.readAt < 15 {
            artwork = cached.image
        } else {
            artwork = loadArtwork(for: player)
            artworkCache[player] = CachedArtwork(title: title, artist: artist, album: album, image: artwork,
                                                  readAt: CACurrentMediaTime())
        }

        return PlayerReport(NowPlayingTrack(
            title: title,
            artist: artist,
            album: album,
            artwork: artwork,
            isPlaying: isPlaying,
            source: player == .music ? .music : .spotify,
            elapsed: position.isFinite ? max(position, 0) : 0,
            duration: trackDuration.isFinite ? max(trackDuration, 0) : 0,
            shuffleEnabled: fields.atIndex(7)?.booleanValue ?? false,
            favorited: fields.atIndex(8)?.booleanValue ?? false,
            beatsPerMinute: (30...300).contains(tempo) ? tempo : nil,
            hasPlaybackState: hasState
        ))
    }

    private func loadArtwork(for player: Player) -> NSImage? {
        switch player {
        case .music:
            let source = """
            tell application "Music"
                try
                    return data of artwork 1 of current track
                end try
            end tell
            """
            guard let data = run(source)?.data else { return nil }
            return ArtworkThumbnail.make(from: data)
        case .spotify:
            let source = """
            tell application "Spotify"
                try
                    return artwork url of current track
                end try
            end tell
            """
            guard let urlString = run(source)?.stringValue,
                  let url = URL(string: urlString),
                  let data = try? Data(contentsOf: url) else { return nil }
            return ArtworkThumbnail.make(from: data)
        }
    }

    // MARK: - 指令

    func send(_ command: PlaybackCommand, to player: Player) {
        let action: String
        switch command {
        case .toggle: action = "playpause"
        case .previous: action = "previous track"
        case .next: action = "next track"
        }
        let time = CACurrentMediaTime()
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).first else { return }
        queue.async { [weak self] in
            guard !running.isTerminated, CACurrentMediaTime() - time < 1.5 else { return }
            _ = self?.run("tell application \"\(player.appName)\" to \(action)")
        }
    }

    func seek(to seconds: Double, in player: Player, isCurrent: @escaping () -> Bool,
              completion: @escaping (Bool) -> Void) {
        guard seconds.isFinite, seconds >= 0,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).first else {
            completion(false)
            return
        }
        let deadline = CACurrentMediaTime() + 1
        queue.async {
            // 每次位置不同，不能将临时脚本存进常驻脚本缓存。
            let value = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), seconds)
            let source = "tell application \"\(player.appName)\" to set player position to \(value)"
            let script = NSAppleScript(source: source)
            guard DispatchQueue.main.sync(execute: isCurrent) else { return }
            guard !app.isTerminated, CACurrentMediaTime() < deadline, let script = script else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            var error: NSDictionary?
            script.executeAndReturnError(&error)
            let success = error == nil
            DispatchQueue.main.async { if isCurrent() { completion(success) } }
        }
    }

    func setShuffle(_ enabled: Bool, for player: Player) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let value = enabled ? "true" : "false"
            if player == .music {
                if self.run("tell application \"Music\" to set shuffle enabled to \(value)") != nil {
                    return
                }
                _ = self.run("tell application \"Music\" to set shuffle mode to \(enabled ? "songs" : "off")")
            } else {
                _ = self.run("tell application \"Spotify\" to set shuffling to \(value)")
            }
        }
    }

    func setFavorite(_ enabled: Bool, for player: Player) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let value = enabled ? "true" : "false"
            if player == .music {
                if self.run("tell application \"Music\" to set favorited of current track to \(value)") != nil {
                    return
                }
                _ = self.run("tell application \"Music\" to set loved of current track to \(value)")
            } else {
                _ = self.run("tell application \"Spotify\" to set loved of current track to \(value)")
            }
        }
    }

    // MARK: - 执行

    private func compiledScript(_ source: String) -> NSAppleScript? {
        if let cached = compiledScripts[source] { return cached }
        guard !failedScripts.contains(source) else { return nil }
        guard let script = NSAppleScript(source: source),
              script.compileAndReturnError(nil) else {
            failedScripts.insert(source)
            return nil
        }
        compiledScripts[source] = script
        return script
    }

    private func run(_ source: String, backoffOnFailure: Player? = nil) -> NSAppleEventDescriptor? {
        guard let script = compiledScript(source) else { return nil }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if errorInfo != nil {
            if let player = backoffOnFailure {
                backoffUntil[player] = Date().addingTimeInterval(20)
            }
            return nil
        }
        return result
    }
}
