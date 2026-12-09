//
//  ComposeDockPlacement.swift
//  TalkieKit
//
//  Where Compose's voice cluster rests on the page, and which resting spot
//  a drag lands on. Pure geometry, so the snap can be tested without a
//  window or a pointer.
//
//  Six spots: the middle of the top and bottom edges, the two bottom
//  corners, and the middle of the left and right edges. On a side edge the
//  cluster stands upright; everywhere else it lies flat.
//

import CoreGraphics

public enum ComposeDockSpot: String, CaseIterable, Sendable {
    case bottomCenter
    case topCenter
    case bottomLeading
    case bottomTrailing
    case leftCenter
    case rightCenter

    public static let `default`: ComposeDockSpot = .bottomCenter

    /// How the cluster lies at a spot: flat along a top or bottom edge,
    /// upright along a side edge.
    public enum Axis: Sendable {
        case horizontal
        case vertical
    }

    public var axis: Axis {
        switch self {
        case .leftCenter, .rightCenter: return .vertical
        default: return .horizontal
        }
    }

    public var isUpright: Bool { axis == .vertical }

    /// True for the spots along the bottom edge.
    public var isBottom: Bool {
        switch self {
        case .bottomCenter, .bottomLeading, .bottomTrailing: return true
        default: return false
        }
    }

    /// The cluster's centre at this spot, `margin` in from the edge it
    /// snaps to. `box` is the cluster lying flat; `upright` is its size
    /// standing up (the flat size turned on its side when not given).
    /// On a page too narrow for a corner, the corners fold into the centre.
    public func center(
        page: CGSize,
        box: CGSize,
        upright: CGSize? = nil,
        margin: CGFloat
    ) -> CGPoint {
        let size = isUpright ? (upright ?? CGSize(width: box.height, height: box.width)) : box
        let halfWidth = min(size.width, page.width) / 2
        let halfHeight = min(size.height, page.height) / 2
        let top = margin + halfHeight
        let bottom = max(top, page.height - margin - halfHeight)
        let middle = page.width / 2
        switch self {
        case .bottomCenter:
            return CGPoint(x: middle, y: bottom)
        case .topCenter:
            return CGPoint(x: middle, y: top)
        case .bottomLeading:
            return CGPoint(x: min(margin + halfWidth, middle), y: bottom)
        case .bottomTrailing:
            return CGPoint(x: max(page.width - margin - halfWidth, middle), y: bottom)
        case .leftCenter:
            return CGPoint(x: margin + halfWidth, y: page.height / 2)
        case .rightCenter:
            return CGPoint(x: max(page.width - margin - halfWidth, margin + halfWidth), y: page.height / 2)
        }
    }

    /// The spot whose centre lies nearest `point`, the cluster's centre
    /// where a drag let go. Ties go to the earlier case, so the default wins.
    public static func nearest(
        to point: CGPoint,
        page: CGSize,
        box: CGSize,
        upright: CGSize? = nil,
        margin: CGFloat
    ) -> ComposeDockSpot {
        func distance(_ spot: ComposeDockSpot) -> CGFloat {
            let c = spot.center(page: page, box: box, upright: upright, margin: margin)
            return hypot(c.x - point.x, c.y - point.y)
        }
        return allCases.min { distance($0) < distance($1) } ?? .default
    }
}
