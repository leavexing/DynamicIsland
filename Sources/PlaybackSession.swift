import AppKit
import CryptoKit

/// 系统正在播放会话的一次完整状态。PID 用于发指令前再次确认接收方。
struct PlaybackSession {
    let report: PlayerReport
    let pid: pid_t
    let commands: [Int: Bool]?

    func commandID(_ command: PlaybackCommand, target: String, displayedPlaying: Bool? = nil) -> Int? {
        guard target == report.playerID, pid > 0 else { return nil }
        let code = Int(command.rawValue)
        guard let commands = commands else { return code }
        if command == .toggle, let playing = displayedPlaying ?? report.playing {
            let explicit = playing ? 1 : 0
            if commands[explicit] == true { return explicit }
        }
        return commands[code] == true ? code : nil
    }
}

/// 仅在后台读取队列使用。增量消息属于上一条完整快照，空快照清除之前的所有字段。
struct SessionDecoder {
    private var fields = [String: Any]()
    private var artwork: NSImage?
    private var digest: SHA256.Digest?

    mutating func decode(_ data: Data) throws -> PlaybackSession? {
        guard let event = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              event["type"] as? String == "data",
              let diff = event["diff"] as? Bool,
              let payload = event["payload"] as? [String: Any] else { throw CocoaError(.coderReadCorrupt) }
        return try apply(payload, diff: diff)
    }

    static func targeted(_ data: Data, player: MusicApplication) -> PlaybackSession? {
        guard let results = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var decoder = SessionDecoder()
        // 多个辅助进程都报告正在播放时，无法可靠区分哪一个对应这张卡片。
        let matches = results.compactMap { payload -> PlaybackSession? in
            guard payload["playing"] as? Bool == true, let item = try? decoder.apply(payload, diff: false),
                  item.report.playerID == player.bundleID else { return nil }
            return item
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private mutating func apply(_ values: [String: Any], diff: Bool) throws -> PlaybackSession? {
        var payload = values
        if diff {
            guard !fields.isEmpty else { throw CocoaError(.coderReadCorrupt) }
            for key in ["processIdentifier", "bundleIdentifier", "parentApplicationBundleIdentifier", "title", "artist", "album"]
                where payload[key] != nil {
                guard let old = fields[key] as? NSObject, old.isEqual(payload[key]) else {
                    throw CocoaError(.coderReadCorrupt)
                }
            }
        } else {
            fields.removeAll(keepingCapacity: true)
        }
        let cover = payload.removeValue(forKey: "artworkData")
        if !diff || cover != nil {
            if let text = cover as? String, !text.isEmpty, let bytes = Data(base64Encoded: text) {
                let hash = SHA256.hash(data: bytes)
                if hash != digest {
                    digest = hash
                    artwork = ArtworkThumbnail.make(from: bytes)
                }
            } else {
                digest = nil
                artwork = nil
            }
        }
        for (key, value) in payload {
            fields[key] = value is NSNull ? nil : value
        }
        guard !fields.isEmpty else { return nil }
        guard let number = fields["processIdentifier"] as? NSNumber, let pid = pid_t(exactly: number.int64Value),
              pid > 0, let playing = fields["playing"] as? Bool else { throw CocoaError(.coderReadCorrupt) }
        func string(_ key: String) -> String? { NowPlayingTrack.normalizedTitle(fields[key] as? String) }
        func seconds(_ key: String) -> Double? {
            guard let value = fields[key] as? NSNumber, value.doubleValue >= 0 else { return nil }
            return value.doubleValue / 1_000_000
        }
        let ids = [string("parentApplicationBundleIdentifier"), string("bundleIdentifier")].compactMap { $0 }
        guard let owner = ids.first ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return nil }
        let playerID = MusicClient.allCases.first { client in
            MusicApplication(bundleID: client.rawValue, pid: pid, name: client.name).owns(identifier: owner)
        }?.rawValue ?? owner
        let rate = (fields["playbackRate"] as? NSNumber)?.doubleValue
        let timestamp = seconds("timestampEpochMicros").map(Date.init(timeIntervalSince1970:))
        let timing = PlaybackTiming(elapsed: seconds("elapsedTimeMicros"), duration: seconds("durationMicros"),
                                    date: timestamp, rate: rate)
        var track: NowPlayingTrack?
        if let title = string("title") {
            var item = NowPlayingTrack(title: title, artist: string("artist") ?? "", album: string("album") ?? "",
                                       artwork: artwork, isPlaying: playing, source: .system, elapsed: 0, duration: 0,
                                       shuffleEnabled: false, favorited: false, systemBundleID: playerID, hasPosition: false)
            timing?.supplement(&item)
            track = item
        }
        let report = PlayerReport(track, playerID: playerID, playing: playing, timing: timing, artwork: artwork)
        let list = fields["supportedCommands"] as? [[String: Any]]
        var commands: [Int: Bool] = [:]
        for item in list ?? [] {
            if let id = item["id"] as? Int, let enabled = item["enabled"] as? Bool { commands[id] = enabled }
        }
        return PlaybackSession(report: report, pid: pid, commands: commands.isEmpty ? nil : commands)
    }
}

/// Pipe 的读取边界不一定与 JSON 行或 UTF-8 字符对齐。损坏的增量流需要重新订阅。
struct SessionLines {
    private var buffer = Data()
    private let limit: Int
    init(limit: Int = 16 * 1024 * 1024) { self.limit = limit }

    mutating func consume(_ bytes: Data, deliver: (Data) throws -> Void) throws {
        var rest = bytes[...]
        while !rest.isEmpty {
            let end = rest.firstIndex(of: 10) ?? rest.endIndex
            let part = rest[..<end]
            guard part.count <= limit - buffer.count else { throw CocoaError(.fileReadTooLarge) }
            buffer.append(part)
            if end == rest.endIndex { break }
            if !buffer.isEmpty { try deliver(buffer) }
            buffer = Data()
            rest = rest[rest.index(after: end)...]
        }
    }
}
