//
//  VideoFrameThumbnailer.swift
//  TalkieKit
//
//  Small shared helper for showing at least one real video frame in capture
//  previews.
//

#if os(macOS)
import AppKit
import AVFoundation
import CoreMedia
import Foundation

private final class VideoThumbnailCache: @unchecked Sendable {
    private let images = NSCache<NSString, NSImage>()

    init() {
        images.countLimit = 256
        images.totalCostLimit = 64 * 1_024 * 1_024
    }

    func image(for key: String) -> NSImage? {
        images.object(forKey: key as NSString)
    }

    func insert(_ image: NSImage, for key: String, cost: Int) {
        images.setObject(image, forKey: key as NSString, cost: cost)
    }
}

public enum VideoFrameThumbnailer {
    private static let cache = VideoThumbnailCache()

    public static func thumbnail(for url: URL, maxSize: CGFloat = 180) -> NSImage? {
        let key = cacheKey(for: url, maxSize: maxSize)
        if let cached = cache.image(for: key) {
            return cached
        }
        let generator = makeGenerator(for: url, maxSize: maxSize)

        for time in previewTimes {
            if let image = try? generator.copyCGImage(at: time, actualTime: nil) {
                return cachedImage(from: image, key: key)
            }
        }

        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        for time in previewTimes {
            if let image = try? generator.copyCGImage(at: time, actualTime: nil) {
                return cachedImage(from: image, key: key)
            }
        }

        return nil
    }

    public static func thumbnailAsync(for url: URL, maxSize: CGFloat = 180) async -> NSImage? {
        let key = cacheKey(for: url, maxSize: maxSize)
        if let cached = cache.image(for: key) {
            return cached
        }
        let generator = makeGenerator(for: url, maxSize: maxSize)

        for time in previewTimes {
            if let result = try? await generator.image(at: time) {
                return cachedImage(from: result.image, key: key)
            }
        }

        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        for time in previewTimes {
            if let result = try? await generator.image(at: time) {
                return cachedImage(from: result.image, key: key)
            }
        }

        return nil
    }

    private static var previewTimes: [CMTime] {
        [
            .zero,
            CMTime(seconds: 0.05, preferredTimescale: 600),
            CMTime(seconds: 0.2, preferredTimescale: 600),
            CMTime(seconds: 0.5, preferredTimescale: 600),
        ]
    }

    private static func makeGenerator(for url: URL, maxSize: CGFloat) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSize, height: maxSize)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .positiveInfinity
        return generator
    }

    private static func cacheKey(for url: URL, maxSize: CGFloat) -> String {
        "\(url.standardizedFileURL.path)|\(Int(maxSize.rounded(.up)))"
    }

    private static func cachedImage(from cgImage: CGImage, key: String) -> NSImage {
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.insert(image, for: key, cost: cgImage.bytesPerRow * cgImage.height)
        return image
    }
}
#endif
