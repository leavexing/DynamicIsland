import AppKit

/// AppleScript 通道：直接和「音乐」/ Spotify 对话，能拿到歌曲信息、封面、播放进度，
/// 并读写随机播放与收藏。
final class ScriptedPlayerBridge {
    enum Player: String {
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
    private var artworkCache: [String: NSImage] = [:]
    private var artworkOrder: [String] = []
    private var lastArtworkKey: String = ""
    private var backoffUntil = Date.distantPast

    func hasRunningPlayer() -> Bool {
        !runningPlayers().isEmpty
    }

    func runningPlayerNames() -> String {
        let names = runningPlayers().map { $0.appName }
        return names.isEmpty ? "无" : names.joined(separator: "、")
    }

    func preferredPlayer() -> Player? {
        runningPlayers().first
    }

    func fetch(_ completion: @escaping (NowPlayingTrack?) -> Void) {
        let players = runningPlayers()
        if players.isEmpty {
            completion(nil)
            return
        }

        queue.async { [weak self] in
            guard let self = self else { return }
            if Date() < self.backoffUntil {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            var result: NowPlayingTrack?
            for player in players {
                if let track = self.readTrack(from: player) {
                    result = track
                    break
                }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: - 读取

    private func runningPlayers() -> [Player] {
        var result: [Player] = []
        for app in NSWorkspace.shared.runningApplications {
            if app.bundleIdentifier == Player.music.bundleID {
                result.append(.music)
            } else if app.bundleIdentifier == Player.spotify.bundleID {
                result.append(.spotify)
            }
        }
        return result
    }

    private func readTrack(from player: Player) -> NowPlayingTrack? {
        let source = """
        tell application "\(player.appName)"
            set trackName to ""
            try
                set trackName to name of current track
            end try
            if trackName is "" then return ""
            set playingFlag to "0"
            try
                if player state is playing then set playingFlag to "1"
            end try
            set artistName to ""
            try
                set artistName to artist of current track
            end try
            set albumName to ""
            try
                set albumName to album of current track
            end try
            set positionValue to 0
            try
                set positionValue to (player position) as integer
            end try
            set durationValue to 0
            try
                set durationValue to (duration of current track) as integer
            end try
            return playingFlag & (ASCII character 30) & trackName & (ASCII character 30) & artistName & (ASCII character 30) & albumName & (ASCII character 30) & (positionValue as string) & (ASCII character 30) & (durationValue as string)
        end tell
        """

        guard let raw = run(source, backoffOnFailure: true)?.stringValue, !raw.isEmpty else { return nil }

        let parts = raw.components(separatedBy: "\u{1E}")
        guard parts.count >= 2 else { return nil }
        let isPlaying = parts[0] == "1"
        let title = parts[1]
        if title.isEmpty { return nil }
        let artist = parts.count > 2 ? parts[2] : ""
        let album = parts.count > 3 ? parts[3] : ""
        let position = parts.count > 4 ? (Double(parts[4]) ?? 0) : 0
        var trackDuration = parts.count > 5 ? (Double(parts[5]) ?? 0) : 0
        if player == .spotify && trackDuration > 10_000 {
            trackDuration = trackDuration / 1000.0
        }

        let key = player.rawValue + "|" + title + "|" + artist
        var artwork: NSImage?
        if key == lastArtworkKey {
            artwork = artworkCache[key]
        } else {
            artwork = loadArtwork(for: player, key: key)
            lastArtworkKey = key
        }

        let flags = fetchPlaybackFlags(for: player)

        return NowPlayingTrack(
            title: title,
            artist: artist,
            album: album,
            artwork: artwork,
            isPlaying: isPlaying,
            source: player == .music ? .music : .spotify,
            elapsed: max(position, 0),
            duration: max(trackDuration, 0),
            shuffleEnabled: flags.shuffle,
            favorited: flags.favorited
        )
    }

    private func fetchPlaybackFlags(for player: Player) -> (shuffle: Bool, favorited: Bool) {
        let shuffleExpr = player == .music ? "shuffle enabled" : "shuffling"
        let favoriteExpr = player == .music ? "favorited of current track" : "loved of current track"

        let withFavorite = """
        tell application "\(player.appName)"
            set shuffleValue to false
            try
                set shuffleValue to \(shuffleExpr)
            end try
            set favoriteValue to false
            try
                set favoriteValue to \(favoriteExpr)
            end try
            return (shuffleValue as string) & "|" & (favoriteValue as string)
        end tell
        """

        if let raw = run(withFavorite)?.stringValue {
            let parts = raw.components(separatedBy: "|")
            let shuffle = parts.first == "true"
            let favorite = parts.count > 1 && parts[1] == "true"
            return (shuffle, favorite)
        }

        let withoutFavorite = """
        tell application "\(player.appName)"
            set shuffleValue to false
            try
                set shuffleValue to \(shuffleExpr)
            end try
            return (shuffleValue as string)
        end tell
        """

        if let raw = run(withoutFavorite)?.stringValue {
            return (raw == "true", false)
        }
        return (false, false)
    }

    private func loadArtwork(for player: Player, key: String) -> NSImage? {
        var image: NSImage?

        switch player {
        case .music:
            let source = """
            tell application "Music"
                try
                    return data of artwork 1 of current track
                end try
            end tell
            """
            if let descriptor = run(source) {
                let data = descriptor.data
                if !data.isEmpty {
                    image = NSImage(data: data)
                }
            }
        case .spotify:
            let source = """
            tell application "Spotify"
                try
                    return artwork url of current track
                end try
            end tell
            """
            if let urlString = run(source)?.stringValue, let url = URL(string: urlString) {
                image = NSImage(contentsOf: url)
            }
        }

        if let image = image {
            let scaled = ScriptedPlayerBridge.downscale(image, maxSide: 512)
            artworkCache[key] = scaled
            artworkOrder.append(key)
            if artworkOrder.count > 8 {
                let oldKey = artworkOrder.removeFirst()
                artworkCache.removeValue(forKey: oldKey)
            }
            return scaled
        }
        return nil
    }

    /// 封面只需要在 46pt 的框里显示，统一缩到 512，避免每张原图都占内存。
    private static func downscale(_ image: NSImage, maxSide: CGFloat) -> NSImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxSide, longest > 0 else { return image }

        let scale = maxSide / longest
        let target = NSSize(width: size.width * scale, height: size.height * scale)
        let resized = NSImage(size: target)
        resized.lockFocus()
        image.draw(
            in: NSRect(origin: .zero, size: target),
            from: NSRect(origin: .zero, size: size),
            operation: .copy,
            fraction: 1.0
        )
        resized.unlockFocus()
        return resized
    }

    // MARK: - 指令

    func togglePlayPause(for player: Player) {
        queue.async { [weak self] in
            _ = self?.run("tell application \"\(player.appName)\" to playpause")
        }
    }

    func next(for player: Player) {
        queue.async { [weak self] in
            _ = self?.run("tell application \"\(player.appName)\" to next track")
        }
    }

    func previous(for player: Player) {
        queue.async { [weak self] in
            _ = self?.run("tell application \"\(player.appName)\" to previous track")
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

    private func run(_ source: String, backoffOnFailure: Bool = false) -> NSAppleEventDescriptor? {
        if failedScripts.contains(source) { return nil }

        let script: NSAppleScript
        if let cached = compiledScripts[source] {
            script = cached
        } else if let created = NSAppleScript(source: source) {
            compiledScripts[source] = created
            script = created
        } else {
            failedScripts.insert(source)
            return nil
        }

        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if errorInfo != nil {
            if backoffOnFailure {
                backoffUntil = Date().addingTimeInterval(20)
            }
            return nil
        }
        return result
    }
}
