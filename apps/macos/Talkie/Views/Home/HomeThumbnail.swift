import AppKit
import SwiftUI
import TalkieKit

// MARK: - Thumbnail

/// A downsampled screenshot, decoded off-main and cached by path.
struct HomeThumbnail: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Ink.washSubtle
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Stroke.subtle, lineWidth: 1))
        .task(id: url) {
            if let cached = HomeThumbnailCache.images.object(forKey: url.path as NSString) {
                image = cached
                return
            }
            let loaded = await HomeThumbnailCache.load(url)
            guard !Task.isCancelled, let loaded else { return }
            HomeThumbnailCache.images.setObject(loaded, forKey: url.path as NSString)
            image = loaded
        }
    }
}

@MainActor
private enum HomeThumbnailCache {
    static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 24
        return cache
    }()

    /// 96px covers the 24pt slot at 2x with fill headroom.
    nonisolated private static let maxPixelSize = 96

    static func load(_ url: URL) async -> NSImage? {
        let box = await Task.detached(priority: .utility) { ImageBox(decode(url)) }.value
        guard let cgImage = box.image else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    nonisolated private static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private final class ImageBox: @unchecked Sendable {
        let image: CGImage?
        init(_ image: CGImage?) { self.image = image }
    }
}
