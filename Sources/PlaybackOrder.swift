import Foundation

/// 音频流只提供候选应用，确认有曲目在播才改变顺序。轮询、切歌、封面更新都不会抢占。
struct PlaybackOrder {
    private(set) var outputs: [OutputSession]?
    private(set) var priority: [MusicApplication] = []
    private(set) var sessionOnly: MusicApplication?
    private var fallbackOrder: [String] = []
    private var chooseInitialOwner = false

    // 当前卡片暂停时，已经在后台播放的来源不能自动接手。
    // 只有新的输出序号或由暂停变为播放的事件才解除限制。
    private var previousSources = Set<String>()
    var latest: MusicApplication? { priority.last { !previousSources.contains($0.bundleID) } }

    mutating func didDisplay(_ id: String) {
        let active = outputs == nil ? fallbackOrder : priority.map(\.bundleID)
        previousSources = Set(active.filter { $0 != id })
    }

    mutating func releaseCard() {
        previousSources.removeAll()
    }
    var outputCount: Int { (outputs?.count ?? 0) + (sessionOnly == nil ? 0 : 1) }
    var scripts: Set<ScriptedPlayerBridge.Player>? {
        outputs.map { Set($0.compactMap { $0.player.scriptedPlayer }) }
    }

    mutating func observe(_ new: [OutputSession]?) {
        chooseInitialOwner = outputs == nil && (new?.count ?? 0) > 1
        let previous = outputs ?? []
        outputs = new
        guard let new = new else { priority.removeAll(); sessionOnly = nil; return }
        fallbackOrder.removeAll()
        var retained = Set(new.filter(previous.contains).map(\.player))
        if let player = sessionOnly {
            // 音频进程信息迟到时，保留已由控制中心确认的起播顺序。
            retained.insert(player)
            if new.contains(where: { $0.player == player }) { sessionOnly = nil }
        }
        priority.removeAll { !retained.contains($0) }
        // 打开设备、预加载和静音占用都可能产生新序号。等播放器确认后再加入 priority。
    }

    mutating func update(scripted: [PlayerReport], system: PlayerReport, bar: PlayerReport,
                         confirmedSession: MusicApplication? = nil, detail: PlayerReport = .empty) {
        guard let outputs = outputs else { return }
        if sessionOnly != confirmedSession {
            if let previous = sessionOnly { priority.removeAll { $0 == previous } }
            sessionOnly = confirmedSession
            if let player = confirmedSession, !priority.contains(player) {
                previousSources.remove(player.bundleID)
                priority.append(player)
            }
        }
        let reports = scripted + [bar, detail, system]
        for session in outputs {
            let player = session.player
            let own = reports.filter { player.owns(identifier: $0.playerID) }
            let state = own.compactMap(\.playing).first
            if state == false {
                priority.removeAll { $0 == player }
            } else if !priority.contains(player), own.contains(where: { $0.confirmsSong(for: player) }) {
                previousSources.remove(player.bundleID)
                priority.append(player)
            }
        }
        // 首次扫描时没有过往的输出时间。仅这一次采用控制中心当前会话打破平局。
        if chooseInitialOwner, system.playing != false,
           let i = priority.firstIndex(where: { $0.owns(identifier: system.playerID) }) {
            let initial = priority.remove(at: i)
            priority.append(initial)
        }
        chooseInitialOwner = false
    }

    /// 老系统或 Core Audio 明确不可用时，先挑选正在播放的会话。
    mutating func fallback(scripted: [NowPlayingTrack], system: NowPlayingTrack?) -> NowPlayingTrack {
        var candidates = scripted.filter(\.isPlaying)
        if let system = system, system.isPlaying,
           !scripted.contains(where: { $0.playerID == system.playerID }) {
            candidates.append(system)
        }
        let ids = candidates.map { $0.playerID ?? "" }
        fallbackOrder.removeAll { !ids.contains($0) }
        for id in ids where !fallbackOrder.contains(id) {
            previousSources.remove(id)
            fallbackOrder.append(id)
        }
        guard let last = fallbackOrder.last(where: { !previousSources.contains($0) }) else { return .empty }
        return candidates.first { ($0.playerID ?? "") == last } ?? .empty
    }
}
