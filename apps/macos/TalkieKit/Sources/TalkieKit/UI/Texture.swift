//
//  Texture.swift
//  TalkieKit
//
//  An optional surface texture laid over a Scope plane: a fine grain or a
//  dot grid. It sits under content at a few percent ink so text never
//  reads on noise. The choice lives in UserDefaults under
//  `Texture.defaultsKey` ("none", "grain", "dots").
//

import SwiftUI
import AppKit

public enum TextureStyle: String, CaseIterable, Sendable {
    case none, grain, dots
}

public struct Texture: View {
    public static let defaultsKey = "scopeTexture"

    @AppStorage(Texture.defaultsKey) private var raw = TextureStyle.none.rawValue
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        switch TextureStyle(rawValue: raw) ?? .none {
        case .none:
            Color.clear
        case .grain:
            Image(nsImage: GrainTile.shared)
                .resizable(resizingMode: .tile)
                .opacity(colorScheme == .dark ? 0.045 : 0.035)
                .blendMode(colorScheme == .dark ? .screen : .multiply)
                .allowsHitTesting(false)
        case .dots:
            Canvas { ctx, size in
                let step: CGFloat = 14
                let dot = Path(ellipseIn: CGRect(x: -0.6, y: -0.6, width: 1.2, height: 1.2))
                var y = step / 2
                while y < size.height {
                    var x = step / 2
                    while x < size.width {
                        ctx.fill(dot.offsetBy(dx: x, dy: y), with: .color(Ink.primary.opacity(colorScheme == .dark ? 0.10 : 0.09)))
                        x += step
                    }
                    y += step
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// A 192pt monochrome noise tile, generated once from a fixed seed so
/// renders are repeatable.
private enum GrainTile {
    static let shared: NSImage = {
        let px = 384
        var state: UInt64 = 0x5EED_7A1C
        var bytes = [UInt8](repeating: 0, count: px * px)
        for i in bytes.indices {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            bytes[i] = UInt8(truncatingIfNeeded: z >> 56)
        }
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceWhite, bytesPerRow: px, bitsPerPixel: 8
        )!
        bytes.withUnsafeBufferPointer { src in
            rep.bitmapData!.update(from: src.baseAddress!, count: src.count)
        }
        let image = NSImage(size: NSSize(width: px / 2, height: px / 2))
        image.addRepresentation(rep)
        return image
    }()
}
