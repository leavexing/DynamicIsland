import AppKit
import ImageIO

enum ArtworkThumbnail {
    /// 46pt 的封面在高分屏上也只需要一张小图，避免解码并保留原始尺寸。
    static func make(from data: Data) -> NSImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: 192
              ] as CFDictionary) else { return nil }

        return NSImage(cgImage: thumbnail, size: .zero)
    }
}
