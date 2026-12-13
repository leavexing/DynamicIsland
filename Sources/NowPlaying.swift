import AppKit

enum PlayerSource {
    case none
    case system
    case music
    case spotify
}

struct NowPlayingTrack {
    var title: String
    var artist: String
    var album: String
    var artwork: NSImage?
    var isPlaying: Bool
    var source: PlayerSource
    var elapsed: Double
    var duration: Double
    var shuffleEnabled: Bool
    var favorited: Bool

    var isEmpty: Bool { title.isEmpty }

    static let empty = NowPlayingTrack(
        title: "",
        artist: "",
        album: "",
        artwork: nil,
        isPlaying: false,
        source: .none,
        elapsed: 0,
        duration: 0,
        shuffleEnabled: false,
        favorited: false
    )
}
