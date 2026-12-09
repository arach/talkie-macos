//
//  CaptureSelectionModel.swift
//  TalkieKit
//
//  Pure selection state for keyboard- and pointer-driven capture target
//  selection (TLK-037). Owns region geometry, the frozen window candidate
//  list, and display cycling. Independent of NSEvent/NSPanel/drawing so the
//  full command grammar is unit-testable; AppKit translates events into the
//  commands below and draws whatever this model says.
//
//  All geometry uses Cocoa global coordinates (bottom-left origin), the same
//  space as NSScreen.frame. Callers convert CGWindowList / AX top-left
//  coordinates before handing frames to the model.
//

import CoreGraphics
import Foundation

// MARK: - Value types

public enum CaptureTargetMode: String, Sendable, Equatable {
    case region
    case window
    case display
}

public struct CaptureSelectionDisplay: Equatable, Sendable, Identifiable {
    public let id: UInt32 // CGDirectDisplayID
    public let frame: CGRect
    public let scale: CGFloat
    public let name: String?

    public init(id: UInt32, frame: CGRect, scale: CGFloat = 2, name: String? = nil) {
        self.id = id
        self.frame = frame
        self.scale = scale
        self.name = name
    }
}

public struct CaptureSelectionWindow: Equatable, Sendable, Identifiable {
    public let id: UInt32 // CGWindowID
    public let frame: CGRect
    public let ownerPID: Int32
    public let appName: String?
    public let title: String?

    public init(id: UInt32, frame: CGRect, ownerPID: Int32 = 0, appName: String? = nil, title: String? = nil) {
        self.id = id
        self.frame = frame
        self.ownerPID = ownerPID
        self.appName = appName
        self.title = title
    }
}

public enum CaptureRegionStep: Sendable, Equatable {
    /// Default nudge.
    case normal
    /// Precise alignment (⌥).
    case fine
    /// Fast travel (⇧).
    case coarse

    public var amount: CGFloat {
        switch self {
        case .normal: 8
        case .fine: 1
        case .coarse: 40
        }
    }
}

public enum CaptureDirection: Sendable, Equatable {
    case left
    case right
    case up
    case down
}

public enum CaptureSelectionTarget: Equatable, Sendable {
    case region(CGRect, displayID: UInt32)
    case window(CaptureSelectionWindow)
    case display(CaptureSelectionDisplay)
}

// MARK: - Model

public struct CaptureSelectionModel: Sendable, Equatable {

    /// Documented floor for keyboard-resized regions. Pointer drags shorter
    /// than this are already rejected by the overlay's existing >5pt rule.
    public static let minimumRegionSize = CGSize(width: 32, height: 32)

    public private(set) var mode: CaptureTargetMode
    public private(set) var displays: [CaptureSelectionDisplay]
    public private(set) var activeDisplayID: UInt32?

    /// Region geometry, when one has been materialized (drag or keyboard).
    public private(set) var regionRect: CGRect?

    /// Stable candidate order for the selection session, frontmost first.
    /// Frozen at session start; refreshed only explicitly or on invalidation.
    public private(set) var windows: [CaptureSelectionWindow]
    public private(set) var selectedWindowID: UInt32?

    public init(
        mode: CaptureTargetMode,
        displays: [CaptureSelectionDisplay],
        activeDisplayID: UInt32? = nil,
        windows: [CaptureSelectionWindow] = []
    ) {
        self.mode = mode
        self.displays = displays
        self.activeDisplayID = activeDisplayID ?? displays.first?.id
        self.windows = windows
    }

    public var activeDisplay: CaptureSelectionDisplay? {
        displays.first(where: { $0.id == activeDisplayID }) ?? displays.first
    }

    public var selectedWindow: CaptureSelectionWindow? {
        guard let selectedWindowID else { return nil }
        return windows.first(where: { $0.id == selectedWindowID })
    }

    /// 1-based position of the selected window in the stable candidate order.
    public var selectedWindowOrdinal: Int? {
        guard let selectedWindowID,
              let index = windows.firstIndex(where: { $0.id == selectedWindowID }) else { return nil }
        return index + 1
    }

    /// 1-based position of the active display.
    public var activeDisplayOrdinal: Int? {
        guard let activeDisplayID,
              let index = displays.firstIndex(where: { $0.id == activeDisplayID }) else { return nil }
        return index + 1
    }

    // MARK: Mode

    /// Switch target mode, retaining per-mode state so returning to a mode
    /// restores its last valid target.
    public mutating func setMode(_ newMode: CaptureTargetMode) {
        mode = newMode
    }

    // MARK: Confirmation

    /// The capture contract: Return must capture exactly this, or nothing.
    public var confirmationTarget: CaptureSelectionTarget? {
        switch mode {
        case .region:
            guard let regionRect, let display = activeDisplay,
                  regionRect.width >= Self.minimumRegionSize.width,
                  regionRect.height >= Self.minimumRegionSize.height else { return nil }
            return .region(regionRect, displayID: display.id)
        case .window:
            guard let selectedWindow else { return nil }
            return .window(selectedWindow)
        case .display:
            guard let display = activeDisplay else { return nil }
            return .display(display)
        }
    }

    public var canConfirm: Bool { confirmationTarget != nil }

    // MARK: Region

    /// Materialize the default rectangle if none is selected: centered on the
    /// active display, roughly a third of it, clamped to sane bounds.
    /// Returns true when a rectangle was created.
    @discardableResult
    public mutating func seedRegionIfNeeded() -> Bool {
        guard regionRect == nil, let display = activeDisplay else { return false }
        let frame = display.frame
        let width = min(max(frame.width / 3, 320), 800, frame.width)
        let height = min(max(frame.height / 3, 200), 500, frame.height)
        let rect = CGRect(
            x: (frame.midX - width / 2).rounded(),
            y: (frame.midY - height / 2).rounded(),
            width: width.rounded(),
            height: height.rounded()
        )
        regionRect = clamp(rect: rect, to: frame)
        return true
    }

    /// Replace region geometry from a pointer drag. Keyboard edits continue
    /// from this same rectangle.
    public mutating func setRegionRect(_ rect: CGRect?) {
        guard let rect else {
            regionRect = nil
            return
        }
        guard let display = activeDisplay else {
            regionRect = rect.standardized
            return
        }
        regionRect = clamp(rect: rect.standardized, to: display.frame)
    }

    /// Move the whole rectangle. Clamped to the active display; reaching an
    /// edge stops cleanly and never wraps to another display.
    /// Returns true when geometry changed (or was seeded).
    @discardableResult
    public mutating func moveRegion(_ direction: CaptureDirection, step: CaptureRegionStep = .normal) -> Bool {
        if seedRegionIfNeeded() { return true }
        guard var rect = regionRect, let display = activeDisplay else { return false }
        let amount = step.amount
        switch direction {
        case .left: rect.origin.x -= amount
        case .right: rect.origin.x += amount
        case .up: rect.origin.y += amount
        case .down: rect.origin.y -= amount
        }
        let clamped = clamp(rect: rect, to: display.frame)
        guard clamped != regionRect else { return false }
        regionRect = clamped
        return true
    }

    /// Resize by pushing one side of the rectangle outward (grow) or pulling
    /// it inward (shrink). Growth clamps at the display edge; shrinking clamps
    /// at `minimumRegionSize`.
    /// Returns true when geometry changed (or was seeded).
    @discardableResult
    public mutating func resizeRegion(
        _ direction: CaptureDirection,
        outward: Bool,
        step: CaptureRegionStep = .normal
    ) -> Bool {
        if seedRegionIfNeeded() { return true }
        guard var rect = regionRect, let display = activeDisplay else { return false }
        let bounds = display.frame
        let delta = outward ? step.amount : -step.amount
        let minW = Self.minimumRegionSize.width
        let minH = Self.minimumRegionSize.height

        switch direction {
        case .left:
            var newMinX = rect.minX - delta
            newMinX = max(bounds.minX, min(newMinX, rect.maxX - minW))
            rect = CGRect(x: newMinX, y: rect.minY, width: rect.maxX - newMinX, height: rect.height)
        case .right:
            var newMaxX = rect.maxX + delta
            newMaxX = min(bounds.maxX, max(newMaxX, rect.minX + minW))
            rect = CGRect(x: rect.minX, y: rect.minY, width: newMaxX - rect.minX, height: rect.height)
        case .down:
            var newMinY = rect.minY - delta
            newMinY = max(bounds.minY, min(newMinY, rect.maxY - minH))
            rect = CGRect(x: rect.minX, y: newMinY, width: rect.width, height: rect.maxY - newMinY)
        case .up:
            var newMaxY = rect.maxY + delta
            newMaxY = min(bounds.maxY, max(newMaxY, rect.minY + minH))
            rect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: newMaxY - rect.minY)
        }

        guard rect != regionRect else { return false }
        regionRect = rect
        return true
    }

    private func clamp(rect: CGRect, to bounds: CGRect) -> CGRect {
        var result = rect
        result.size.width = min(result.width, bounds.width)
        result.size.height = min(result.height, bounds.height)
        if result.minX < bounds.minX { result.origin.x = bounds.minX }
        if result.maxX > bounds.maxX { result.origin.x = bounds.maxX - result.width }
        if result.minY < bounds.minY { result.origin.y = bounds.minY }
        if result.maxY > bounds.maxY { result.origin.y = bounds.maxY - result.height }
        return result
    }

    // MARK: Window candidates

    /// Install the frozen candidate list for this session (frontmost first).
    /// Preserves the current selection by stable capture identity when the
    /// selected window survives the refresh; otherwise selects the
    /// deterministic successor.
    public mutating func replaceWindows(_ newWindows: [CaptureSelectionWindow]) {
        let previousID = selectedWindowID
        let previousIndex = windows.firstIndex(where: { $0.id == previousID })
        windows = newWindows
        if let previousID, newWindows.contains(where: { $0.id == previousID }) {
            return
        }
        guard !newWindows.isEmpty else {
            selectedWindowID = nil
            return
        }
        // Successor: same position in the refreshed order, clamped.
        let index = min(previousIndex ?? 0, newWindows.count - 1)
        selectedWindowID = newWindows[index].id
    }

    /// Initial candidate priority: matched focused AX window, then the window
    /// under the pointer, then the frontmost remaining candidate.
    public mutating func seedWindowSelection(
        focusedWindowID: UInt32? = nil,
        pointerLocation: CGPoint? = nil
    ) {
        guard selectedWindowID == nil || selectedWindow == nil else { return }
        if let focusedWindowID, windows.contains(where: { $0.id == focusedWindowID }) {
            selectedWindowID = focusedWindowID
            return
        }
        if let pointerLocation,
           let under = windows.first(where: { $0.frame.contains(pointerLocation) }) {
            selectedWindowID = under.id
            return
        }
        selectedWindowID = windows.first?.id
    }

    /// Pointer hover / click share the same selection state as the keyboard.
    @discardableResult
    public mutating func selectWindow(id: UInt32) -> Bool {
        guard windows.contains(where: { $0.id == id }), selectedWindowID != id else { return false }
        selectedWindowID = id
        return true
    }

    /// Stable front-to-back cycling. Wraps.
    @discardableResult
    public mutating func selectNextWindow() -> Bool {
        cycleWindow(offset: 1)
    }

    @discardableResult
    public mutating func selectPreviousWindow() -> Bool {
        cycleWindow(offset: -1)
    }

    private mutating func cycleWindow(offset: Int) -> Bool {
        guard !windows.isEmpty else { return false }
        guard let selectedWindowID,
              let index = windows.firstIndex(where: { $0.id == selectedWindowID }) else {
            self.selectedWindowID = windows.first?.id
            return self.selectedWindowID != nil
        }
        guard windows.count > 1 else { return false }
        let next = (index + offset + windows.count) % windows.count
        self.selectedWindowID = windows[next].id
        return true
    }

    /// Nearest viable candidate in the requested spatial direction, measured
    /// between window centers. Primary-axis distance plus a weighted
    /// orthogonal penalty; ties resolve to the stable session order so the
    /// same keystroke always lands on the same window.
    @discardableResult
    public mutating func selectWindow(inDirection direction: CaptureDirection) -> Bool {
        guard let current = selectedWindow else {
            seedWindowSelection()
            return selectedWindowID != nil
        }
        let origin = CGPoint(x: current.frame.midX, y: current.frame.midY)

        var best: (index: Int, score: CGFloat)?
        for (index, candidate) in windows.enumerated() where candidate.id != current.id {
            let center = CGPoint(x: candidate.frame.midX, y: candidate.frame.midY)
            let dx = center.x - origin.x
            let dy = center.y - origin.y

            let primary: CGFloat
            let orthogonal: CGFloat
            switch direction {
            case .left: primary = -dx; orthogonal = abs(dy)
            case .right: primary = dx; orthogonal = abs(dy)
            case .up: primary = dy; orthogonal = abs(dx)
            case .down: primary = -dy; orthogonal = abs(dx)
            }
            guard primary > 0.5 else { continue }

            let score = primary + orthogonal * 1.5
            if let currentBest = best {
                if score < currentBest.score { best = (index, score) }
            } else {
                best = (index, score)
            }
        }

        guard let best else { return false }
        selectedWindowID = windows[best.index].id
        return true
    }

    /// The selected window closed or became uncapturable: remove it and pick
    /// the deterministic successor (next in stable order, else previous,
    /// else empty).
    /// Returns the new selection, or nil when no candidates remain.
    @discardableResult
    public mutating func removeWindow(id: UInt32) -> CaptureSelectionWindow? {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return selectedWindow }
        let wasSelected = selectedWindowID == id
        windows.remove(at: index)
        if wasSelected {
            if windows.isEmpty {
                selectedWindowID = nil
            } else {
                selectedWindowID = windows[min(index, windows.count - 1)].id
            }
        }
        return selectedWindow
    }

    // MARK: Displays

    @discardableResult
    public mutating func selectNextDisplay() -> Bool {
        cycleDisplay(offset: 1)
    }

    @discardableResult
    public mutating func selectPreviousDisplay() -> Bool {
        cycleDisplay(offset: -1)
    }

    private mutating func cycleDisplay(offset: Int) -> Bool {
        guard displays.count > 1 else { return false }
        guard let activeDisplayID,
              let index = displays.firstIndex(where: { $0.id == activeDisplayID }) else {
            self.activeDisplayID = displays.first?.id
            return self.activeDisplayID != nil
        }
        let next = (index + offset + displays.count) % displays.count
        self.activeDisplayID = displays[next].id
        return true
    }

    /// A display disconnected. The target is invalidated visibly (the caller
    /// re-homes the overlay), never redirected silently.
    /// Returns the new active display, or nil when none remain.
    @discardableResult
    public mutating func removeDisplay(id: UInt32) -> CaptureSelectionDisplay? {
        guard let index = displays.firstIndex(where: { $0.id == id }) else { return activeDisplay }
        let wasActive = activeDisplayID == id
        displays.remove(at: index)
        if wasActive {
            activeDisplayID = displays.isEmpty ? nil : displays[min(index, displays.count - 1)].id
            // Region geometry belonged to the vanished display.
            regionRect = nil
        }
        return activeDisplay
    }

    /// Displays changed wholesale (reconnect, resolution change). Preserve the
    /// active selection by ID when it survives.
    public mutating func replaceDisplays(_ newDisplays: [CaptureSelectionDisplay]) {
        let previousID = activeDisplayID
        displays = newDisplays
        if let previousID, newDisplays.contains(where: { $0.id == previousID }) {
            return
        }
        activeDisplayID = newDisplays.first?.id
        regionRect = nil
    }
}

// MARK: - AX matching

/// Matches an accessibility-reported window to a capturable candidate.
/// AX enriches the candidate set; it can never manufacture a capture ID —
/// a failed match returns nil and the caller falls back to the candidate list.
public enum CaptureAXWindowMatcher {

    /// Match by owning PID plus substantial frame overlap (both frames in the
    /// same normalized coordinate space). Title is only a supporting signal:
    /// it breaks overlap ties but is never the sole identity. Tolerates
    /// missing titles, sheets/panels, and slightly disagreeing frames.
    public static func match(
        pid: Int32,
        frame: CGRect?,
        title: String?,
        in candidates: [CaptureSelectionWindow]
    ) -> CaptureSelectionWindow? {
        let sameProcess = candidates.filter { $0.ownerPID == pid }
        guard !sameProcess.isEmpty else { return nil }

        guard let frame, frame.width > 1, frame.height > 1 else {
            // No usable geometry: title among same-PID windows, else the
            // frontmost window of that process.
            if let title, !title.isEmpty,
               let byTitle = sameProcess.first(where: { $0.title == title }) {
                return byTitle
            }
            return sameProcess.first
        }

        var best: (window: CaptureSelectionWindow, overlap: CGFloat)?
        for candidate in sameProcess {
            let intersection = candidate.frame.intersection(frame)
            guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else { continue }
            let overlapArea = intersection.width * intersection.height
            let smallerArea = min(
                candidate.frame.width * candidate.frame.height,
                frame.width * frame.height
            )
            guard smallerArea > 0 else { continue }
            let overlap = overlapArea / smallerArea
            guard overlap >= 0.5 else { continue }

            if let currentBest = best {
                let beats = overlap > currentBest.overlap + 0.001
                let ties = abs(overlap - currentBest.overlap) <= 0.001
                let titleWins = ties && title != nil && candidate.title == title
                    && currentBest.window.title != title
                if beats || titleWins {
                    best = (candidate, overlap)
                }
            } else {
                best = (candidate, overlap)
            }
        }

        return best?.window
    }
}
