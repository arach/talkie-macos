//
//  HomeNowPane.swift
//  Talkie macOS
//
//  Pieces of Home's inspector: the activity grid and the app mark that
//  rows and stats share.
//

import SwiftUI
import TalkieKit

// MARK: - Activity

/// Dictations per day as a weeks-by-days grid that fills its width: one
/// column per week, the newest day at the bottom right with an accent ring.
/// Shading matches the Library's week grid.
struct HomeActivityBars: View {
    let days: [Int]

    private let gap: CGFloat = 2

    private var weeks: Int { max((days.count + 6) / 7, 1) }

    var body: some View {
        Canvas { context, size in
            let cell = (size.width - CGFloat(weeks - 1) * gap) / CGFloat(weeks)
            let peak = days.max() ?? 0
            // Pad the front so the last day lands in the bottom row.
            let offset = weeks * 7 - days.count
            for (index, value) in days.enumerated() {
                let slot = index + offset
                let rect = CGRect(x: CGFloat(slot / 7) * (cell + gap),
                                  y: CGFloat(slot % 7) * (cell + gap),
                                  width: cell, height: cell)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                             with: .color(ActivityShade.fill(ActivityShade.level(value, max: peak))))
                if index == days.count - 1 {
                    context.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 1.5),
                                   with: .color(Accent.solid), lineWidth: 1)
                }
            }
        }
        .aspectRatio(CGFloat(weeks) / 7, contentMode: .fit)
        .accessibilityLabel("\(days.reduce(0, +)) dictations over the last \(weeks) weeks")
    }
}

// MARK: - Pieces

/// The source app's real icon when it is installed, a lettered tile otherwise.
struct HomeAppMark: View {
    let context: AppContext?
    var size: CGFloat = 22

    var body: some View {
        if let bundleId = context?.bundleId,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: 5)
                .fill(Ink.wash)
                .frame(width: size, height: size)
                .overlay(
                    Text(String(context?.name?.prefix(1) ?? "T"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Ink.muted)
                )
        }
    }
}
