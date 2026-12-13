import AppKit
import Darwin

/// 通过系统私有框架 MediaRemote 读取「正在播放」，覆盖其它接入系统 Now Playing 的播放器。
final class MediaRemoteBridge {
    private typealias GetInfoFunction = @convention(c) (DispatchQueue, @escaping ([String: Any]?) -> Void) -> Void
    private typealias SendCommandFunction = @convention(c) (UInt32, UnsafeMutableRawPointer?) -> Bool

    private var handle: UnsafeMutableRawPointer?
    private var getInfo: GetInfoFunction?
    private var sendCommand: SendCommandFunction?

    init() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        handle = dlopen(path, RTLD_NOW)
        guard let handle = handle else { return }

        if let symbol = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo") {
            getInfo = unsafeBitCast(symbol, to: GetInfoFunction.self)
        }
        if let symbol = dlsym(handle, "MRMediaRemoteSendCommand") {
            sendCommand = unsafeBitCast(symbol, to: SendCommandFunction.self)
        }
    }

    func fetchNowPlaying(_ completion: @escaping ([String: Any]?) -> Void) {
        guard let getInfo = getInfo else {
            completion(nil)
            return
        }

        var finished = false
        getInfo(DispatchQueue.main) { information in
            if finished { return }
            finished = true
            completion(information)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if finished { return }
            finished = true
            completion(nil)
        }
    }

    @discardableResult
    func send(command: UInt32) -> Bool {
        guard let sendCommand = sendCommand else { return false }
        return sendCommand(command, nil)
    }

    static func track(from information: [String: Any]?) -> NowPlayingTrack? {
        guard let information = information, !information.isEmpty else { return nil }

        let title = (information["kMRMediaRemoteNowPlayingInfoTitle"] as? String) ?? ""
        if title.isEmpty { return nil }

        let artist = (information["kMRMediaRemoteNowPlayingInfoArtist"] as? String) ?? ""
        let album = (information["kMRMediaRemoteNowPlayingInfoAlbum"] as? String) ?? ""
        let rate = (information["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue ?? 0.0

        var artwork: NSImage?
        if let data = information["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data, !data.isEmpty {
            artwork = NSImage(data: data)
        }

        let shuffleMode = (information["kMRMediaRemoteNowPlayingInfoShuffleMode"] as? NSNumber)?.intValue ?? 1
        let liked = (information["kMRMediaRemoteNowPlayingInfoIsLiked"] as? NSNumber)?.boolValue ?? false
        let elapsed = (information["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? NSNumber)?.doubleValue ?? 0
        let duration = (information["kMRMediaRemoteNowPlayingInfoDuration"] as? NSNumber)?.doubleValue ?? 0

        return NowPlayingTrack(
            title: title,
            artist: artist,
            album: album,
            artwork: artwork,
            isPlaying: rate > 0.001,
            source: .system,
            elapsed: elapsed.isFinite ? max(elapsed, 0) : 0,
            duration: duration.isFinite ? max(duration, 0) : 0,
            shuffleEnabled: shuffleMode != 1 && shuffleMode != 0,
            favorited: liked
        )
    }
}
