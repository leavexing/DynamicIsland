import AppKit
import ApplicationServices
import Darwin

/// 仅在用户为对应客户端开启兼容模式且检测到播放时，由播放服务请求读取。
final class PlayerBarReader {
    private let queue = DispatchQueue(label: "com.local.dynamicisland.playerbar", qos: .utility)

    static func isTrusted(_ client: MusicClient, prompt: Bool) -> Bool {
        var options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt]
        if #available(macOS 27.3, *) {
            // 兼容旧 SDK。新系统没有找到专用选项时，不退回申请所有应用的权限。
            guard let key = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                  "kAXTrustedCheckOptionTargetBundleIdentifier") else { return false }
            options[key.assumingMemoryBound(to: CFString.self).pointee as String] = client.rawValue
        }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    func fetch(player: MusicApplication, completion: @escaping (PlayerReport) -> Void) {
        queue.async {
            let result = Self.read(player) ?? .empty
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func read(_ player: MusicApplication) -> PlayerReport? {
        guard let client = player.client, player.pid > 0,
              let app = NSRunningApplication(processIdentifier: player.pid),
              app.bundleIdentifier == client.rawValue, !app.isTerminated, isTrusted(client, prompt: false) else { return nil }
        let root = AXUIElementCreateApplication(player.pid)
        let end = ProcessInfo.processInfo.systemUptime + 0.20
        func prepare(_ element: AXUIElement) -> Bool {
            var pid: pid_t = 0
            return ProcessInfo.processInfo.systemUptime < end && AXUIElementGetPid(element, &pid) == .success
                && pid == player.pid && AXUIElementSetMessagingTimeout(element, 0.045) == .success
        }
        func attributes(_ element: AXUIElement, _ names: [String]) -> [Any]? {
            var raw: CFArray?
            guard prepare(element), AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &raw) == .success,
                  let values = raw as? [Any], values.count == names.count else { return nil }
            return values
        }
        func children(_ element: AXUIElement, _ name: String, limit: Int) -> [AXUIElement] {
            var values: CFArray?
            guard prepare(element), AXUIElementCopyAttributeValues(element, name as CFString, 0, limit, &values) == .success
            else { return [] }
            return values as? [AXUIElement] ?? []
        }

        var windows: [AXUIElement] = []
        if let main = attributes(root, [kAXMainWindowAttribute])?.first,
           CFGetTypeID(main as CFTypeRef) == AXUIElementGetTypeID() {
            windows = [main as! AXUIElement]
        } else {
            windows = children(root, kAXWindowsAttribute, limit: 1)
        }
        guard let window = windows.first, let frame = bounds(of: attributes(window, [kAXPositionAttribute, kAXSizeAttribute])),
              frame.height > 0 else { return nil }
        let bottom = CGRect(x: frame.minX, y: frame.maxY - 118, width: frame.width, height: 118)
        var fields = [Field]()
        var remaining = 96
        func visit(_ item: AXUIElement, depth: Int, panel: Bool) {
            guard depth < 10, remaining > 0 else { return }
            remaining -= 1
            guard let info = attributes(item, [kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXIdentifierAttribute]),
                  let role = info[2] as? String else { return }
            let id = (info[3] as? String ?? "").lowercased()
            let rect = bounds(of: info)
            switch role {
            case kAXGroupRole, kAXToolbarRole, kAXSplitGroupRole, "AXWebArea", kAXScrollAreaRole:
                // 汽水、网易云的桌面版会把底栏放在主内容容器下。只穿过覆盖窗口底边的
                // 主容器，不读取页面文本、歌曲列表、搜索框或任意第三方应用。
                if role == "AXWebArea" || role == kAXScrollAreaRole {
                    guard client == .soda || client == .netease, let r = rect,
                          r.width >= frame.width * 0.8, r.maxY >= frame.maxY - 10 else { return }
                }
                let isPanel = panel || ["playerbar", "playbar", "nowplaying", "playbackcontrols", "player-bar", "play-bar", "playercontrol"].contains(id)
                guard isPanel || rect?.intersects(bottom) != false else { return }
                for node in children(item, kAXChildrenAttribute, limit: 32) {
                    visit(node, depth: depth + 1, panel: isPanel)
                }
            case kAXStaticTextRole, kAXSliderRole, kAXProgressIndicatorRole, kAXButtonRole:
                guard panel || (rect.map { bottom.contains(CGPoint(x: $0.midX, y: $0.midY)) } == true),
                      let data = attributes(item, [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute,
                                                   kAXValueDescriptionAttribute, kAXMinValueAttribute, kAXMaxValueAttribute])
                else { return }
                let label = (data[0] as? String) ?? ""
                let text = NowPlayingTrack.normalizedTitle(data[2] as? String)
                    ?? NowPlayingTrack.normalizedTitle(data[1] as? String) ?? ""
                fields.append(Field(role: role, text: text, label: label, id: id, x: rect?.midX ?? 0,
                                    detail: data[3] as? String ?? "", value: data[2] as? Double,
                                    min: data[4] as? Double, max: data[5] as? Double, frame: rect))
            default: break // 不展开列表、表格、按钮内容、输入框等。
            }
        }
        for node in children(window, kAXChildrenAttribute, limit: 40) {
            visit(node, depth: 0, panel: false)
        }
        guard !app.isTerminated else { return nil }
        return report(fields, client: client)
    }

    private static func bounds(of values: [Any]?) -> CGRect? {
        guard let values = values, CFGetTypeID(values[0] as CFTypeRef) == AXValueGetTypeID(),
              CFGetTypeID(values[1] as CFTypeRef) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(values[0] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(values[1] as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    struct Field {
        let role: String
        var text = ""
        var label = ""
        var id = ""
        var x: CGFloat = 0
        var detail = ""
        var value: Double?
        var min: Double?
        var max: Double?
        var frame: CGRect?
    }

    private static func seconds(_ raw: String) -> Double? {
        let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts[0].count <= 3,
              parts.dropFirst().allSatisfy({ $0.count == 2 && (Int($0) ?? 60) < 60 }),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        return parts.reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
    }

    // 只接受播放器区域的时间证据。滑杆上限可能是 1、100 或毫秒，绝不直接当作时长。
    static func report(_ fields: [Field], client: MusicClient) -> PlayerReport {
        var states = Set<Bool>()
        var hasSkipButton = false
        for field in fields where field.role == kAXButtonRole {
            let actions = [field.label, field.id, field.text].map { $0.lowercased() }
            if actions.contains(where: ["暂停", "暫停", "pause"].contains) { states.insert(true) }
            if actions.contains(where: ["播放", "play"].contains) { states.insert(false) }
            if actions.contains(where: ["上一首", "下一首", "previous", "next", "previous track", "next track"].contains) {
                hasSkipButton = true
            }
        }
        let state = states.count == 1 ? states.first : nil
        let (track, timing) = parse(fields, state: state, client: client)
        return PlayerReport(track, playerID: client.rawValue, playing: hasSkipButton ? state : nil, timing: timing)
    }

    private static func parse(_ fields: [Field], state: Bool?, client: MusicClient) -> (NowPlayingTrack?, PlaybackTiming?) {
        var titles = Set<String>(), artists = Set<String>(), other = Set<String>()
        var unlabelled: [(String, CGRect)] = []
        var clocks = [(CGFloat, Double)]()
        var duration: Double?, position: Double?, remaining: Double?
        var fractions = Set<Double>()
        for field in fields {
            let tags = [field.label.lowercased(), field.id.lowercased()]
            let slider = field.role == kAXSliderRole || field.role == kAXProgressIndicatorRole
            guard slider || field.role == kAXStaticTextRole else { continue }
            if slider {
                guard !tags.contains(where: ["音量", "volume", "音量调节", "volumeslider"].contains),
                      tags.contains(where: ["播放进度", "播放進度", "进度", "進度", "播放进度条", "播放進度條",
                          "歌曲进度", "歌曲進度", "seek", "seekbar", "progress", "playback progress",
                          "progressslider", "playbackprogress", "playprogress"].contains) else { continue }
                if let v = field.value, let low = field.min, let high = field.max,
                   low.isFinite, high.isFinite, low < high, (high - low).isFinite, v >= low, v <= high {
                    fractions.insert((v - low) / (high - low))
                }
            }
            // 有些 AppKit / Catalyst 控件只提供 AXDescription 或百分比形式的 AXValueDescription。
            let raw = slider ? (field.detail.isEmpty ? field.text : field.detail) : field.text
            let clockLabel = raw.isEmpty && field.label.contains(where: { $0 == ":" || $0 == "：" })
            guard let text = NowPlayingTrack.normalizedTitle(clockLabel ? field.label : raw), text.count <= 180 else { continue }
            let normalized = text.replacingOccurrences(of: "／", with: "/").replacingOccurrences(of: "：", with: ":")
            if slider, (normalized.hasSuffix("%") || normalized.hasSuffix("％")) {
                if fractions.isEmpty, let value = Double(normalized.dropLast().trimmingCharacters(in: .whitespaces)),
                   (0...100).contains(value) { fractions.insert(value / 100) }
                continue
            }
            let pair = normalized.components(separatedBy: "/")
            if pair.count == 2, let a = seconds(pair[0]), let b = seconds(pair[1]) {
                position = a
                duration = b
            } else if normalized.hasPrefix("-"), let time = seconds(String(normalized.dropFirst())) {
                remaining = time
            } else if let time = seconds(normalized) {
                if tags.contains(where: ["总时长", "總時長", "duration", "totaltime"].contains) { duration = time }
                else if tags.contains(where: ["剩余时间", "剩餘時間", "remaining", "remainingtime"].contains) { remaining = time }
                else if slider || tags.contains(where: ["已播放", "elapsed", "currenttime"].contains) { position = time }
                else { clocks.append((field.x, time)) }
            } else if !slider && !clockLabel {
                if tags.contains(where: ["歌曲", "歌名", "歌曲名", "歌曲名称", "曲名", "songtitle", "songname", "tracktitle", "title"].contains) { titles.insert(text) }
                else if tags.contains(where: ["歌手", "艺术家", "藝人", "artist", "singer", "artistname"].contains) { artists.insert(text) }
                else if text != client.name && !["酷狗音樂", "QQ音乐", "汽水音樂", "網易雲音樂", "歌词", "歌詞", "音质", "标准", "高品", "无损", "HQ", "SQ", "MV", "VIP", "/"].contains(text) {
                    other.insert(text)
                    if let frame = field.frame { unlabelled.append((text, frame)) }
                }
            }
        }
        if clocks.count == 2, clocks[0].0 != clocks[1].0, position == nil, duration == nil {
            let sorted = clocks.sorted { $0.0 < $1.0 }
            position = sorted[0].1
            duration = sorted[1].1
        }
        let fraction = fractions.count == 1 ? fractions.first : nil
        if let remaining = remaining {
            if position == nil, clocks.count == 1 { position = clocks.first?.1 }
            if duration == nil, let elapsed = position { duration = elapsed + remaining }
            if position == nil, let length = duration, remaining <= length { position = length - remaining }
        }
        if let length = duration, position == nil, let fraction = fraction { position = length * fraction }
        let timing = PlaybackTiming(elapsed: position, duration: duration, fraction: fraction)
        // 两个无标签文本只在紧邻、同列且有明确播放按钮和时间时解释为上下排列的歌名、歌手。
        if titles.isEmpty, artists.isEmpty, state != nil, other.count == 2, unlabelled.count == 2 {
            let rows = unlabelled.sorted { $0.1.minY < $1.1.minY }
            let top = rows[0].1, bottom = rows[1].1
            if abs(top.minX - bottom.minX) <= 4, (-2...10).contains(bottom.minY - top.maxY),
               top.height >= bottom.height - 1, top.height <= 36, bottom.height >= 9 {
                titles.insert(rows[0].0)
                artists.insert(rows[1].0)
            }
        }
        let candidates = titles.isEmpty && state != nil ? other : titles
        guard candidates.count == 1, let title = candidates.first, let total = duration, total > 0,
              let elapsed = position, elapsed.isFinite, elapsed >= 0, elapsed <= total else { return (nil, timing) }
        let track = NowPlayingTrack(title: title, artist: artists.count == 1 ? artists.first! : "", album: "",
                               artwork: nil, isPlaying: state ?? true, source: .playerBar(client), elapsed: elapsed,
                               duration: total, shuffleEnabled: false, favorited: false, hasPlaybackState: state != nil)
        return (track, nil)
    }
}
