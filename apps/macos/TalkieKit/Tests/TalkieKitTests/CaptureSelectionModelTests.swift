#if os(macOS)
import CoreGraphics
import Testing
@testable import TalkieKit

// MARK: - Fixtures

private let mainDisplay = CaptureSelectionDisplay(
    id: 1,
    frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
    scale: 2,
    name: "Built-in"
)

/// Secondary display with a negative global origin and a different scale.
private let leftDisplay = CaptureSelectionDisplay(
    id: 2,
    frame: CGRect(x: -1920, y: -180, width: 1920, height: 1080),
    scale: 1,
    name: "External"
)

private func regionModel(displays: [CaptureSelectionDisplay] = [mainDisplay]) -> CaptureSelectionModel {
    CaptureSelectionModel(mode: .region, displays: displays)
}

private func windowFixtures() -> [CaptureSelectionWindow] {
    [
        // Stable session order is frontmost-first.
        CaptureSelectionWindow(id: 10, frame: CGRect(x: 100, y: 500, width: 400, height: 300), ownerPID: 1000, appName: "Safari", title: "Docs"),
        CaptureSelectionWindow(id: 11, frame: CGRect(x: 700, y: 500, width: 400, height: 300), ownerPID: 1000, appName: "Safari", title: "Mail"),
        CaptureSelectionWindow(id: 12, frame: CGRect(x: 100, y: 80, width: 400, height: 300), ownerPID: 2000, appName: "Xcode", title: "Project"),
        CaptureSelectionWindow(id: 13, frame: CGRect(x: 700, y: 80, width: 400, height: 300), ownerPID: 2000, appName: "Xcode", title: nil),
    ]
}

private func windowModel() -> CaptureSelectionModel {
    var model = CaptureSelectionModel(mode: .window, displays: [mainDisplay], windows: windowFixtures())
    model.seedWindowSelection()
    return model
}

// MARK: - Region geometry

@Test("First region command materializes a centered default rectangle")
func regionSeedsOnFirstCommand() {
    var model = regionModel()
    #expect(model.regionRect == nil)
    let changed1 = model.moveRegion(.left)
    #expect(changed1)
    let rect = model.regionRect!
    #expect(rect.width >= CaptureSelectionModel.minimumRegionSize.width)
    #expect(mainDisplay.frame.contains(rect))
    #expect(abs(rect.midX - mainDisplay.frame.midX) < 2)
    #expect(abs(rect.midY - mainDisplay.frame.midY) < 2)
}

@Test("Region move honors normal, fine, and coarse steps")
func regionMoveSteps() {
    var model = regionModel()
    model.moveRegion(.right) // seed
    let start = model.regionRect!

    model.moveRegion(.right, step: .normal)
    #expect(model.regionRect!.minX == start.minX + 8)

    model.moveRegion(.right, step: .fine)
    #expect(model.regionRect!.minX == start.minX + 9)

    model.moveRegion(.right, step: .coarse)
    #expect(model.regionRect!.minX == start.minX + 49)

    model.moveRegion(.up, step: .fine)
    #expect(model.regionRect!.minY == start.minY + 1)
    model.moveRegion(.down, step: .fine)
    #expect(model.regionRect!.minY == start.minY)
}

@Test("Region movement clamps at the display edge without wrapping")
func regionMoveClampsAtEdge() {
    var model = regionModel()
    model.moveRegion(.left) // seed
    // Key repeat: hammer the same command far past the edge.
    for _ in 0..<200 {
        model.moveRegion(.left, step: .coarse)
    }
    let rect = model.regionRect!
    #expect(rect.minX == mainDisplay.frame.minX)
    #expect(mainDisplay.frame.contains(rect))

    for _ in 0..<200 {
        model.moveRegion(.up, step: .coarse)
    }
    #expect(model.regionRect!.maxY == mainDisplay.frame.maxY)
}

@Test("Region resize expands and contracts each edge")
func regionResizeExpandContract() {
    var model = regionModel()
    model.moveRegion(.left) // seed
    let start = model.regionRect!

    let changed2 = model.resizeRegion(.left, outward: true)
    #expect(changed2)
    #expect(model.regionRect!.minX == start.minX - 8)
    #expect(model.regionRect!.maxX == start.maxX)

    let changed3 = model.resizeRegion(.left, outward: false)
    #expect(changed3)
    #expect(model.regionRect! == start)

    let changed4 = model.resizeRegion(.up, outward: true, step: .fine)
    #expect(changed4)
    #expect(model.regionRect!.maxY == start.maxY + 1)

    let changed5 = model.resizeRegion(.up, outward: false, step: .fine)
    #expect(changed5)
    #expect(model.regionRect! == start)

    let changed6 = model.resizeRegion(.down, outward: true, step: .coarse)
    #expect(changed6)
    #expect(model.regionRect!.minY == start.minY - 40)

    let changed7 = model.resizeRegion(.right, outward: true)
    #expect(changed7)
    #expect(model.regionRect!.maxX == start.maxX + 8)
}

@Test("Region cannot shrink below the documented minimum size")
func regionMinimumSize() {
    var model = regionModel()
    model.moveRegion(.left) // seed
    for _ in 0..<500 {
        model.resizeRegion(.left, outward: false, step: .coarse)
        model.resizeRegion(.right, outward: false, step: .coarse)
        model.resizeRegion(.up, outward: false, step: .coarse)
        model.resizeRegion(.down, outward: false, step: .coarse)
    }
    let rect = model.regionRect!
    #expect(rect.width == CaptureSelectionModel.minimumRegionSize.width)
    #expect(rect.height == CaptureSelectionModel.minimumRegionSize.height)
}

@Test("Region growth clamps at display bounds")
func regionGrowthClampsAtBounds() {
    var model = regionModel()
    model.moveRegion(.left) // seed
    for _ in 0..<500 {
        model.resizeRegion(.left, outward: true, step: .coarse)
        model.resizeRegion(.right, outward: true, step: .coarse)
        model.resizeRegion(.up, outward: true, step: .coarse)
        model.resizeRegion(.down, outward: true, step: .coarse)
    }
    #expect(model.regionRect! == mainDisplay.frame)
}

@Test("Region geometry works on a display with a negative origin")
func regionOnNegativeOriginDisplay() {
    var model = CaptureSelectionModel(mode: .region, displays: [leftDisplay])
    model.moveRegion(.left) // seed
    let rect = model.regionRect!
    #expect(leftDisplay.frame.contains(rect))

    for _ in 0..<300 {
        model.moveRegion(.left, step: .coarse)
        model.moveRegion(.down, step: .coarse)
    }
    #expect(model.regionRect!.minX == leftDisplay.frame.minX)
    #expect(model.regionRect!.minY == leftDisplay.frame.minY)
}

@Test("Pointer-set rectangles share state with keyboard edits")
func regionPointerAndKeyboardShareRect() {
    var model = regionModel()
    model.setRegionRect(CGRect(x: 40, y: 40, width: 200, height: 120))
    model.moveRegion(.right, step: .fine)
    #expect(model.regionRect! == CGRect(x: 41, y: 40, width: 200, height: 120))
    model.resizeRegion(.right, outward: true)
    #expect(model.regionRect!.width == 208)
}

// MARK: - Window cycling and spatial navigation

@Test("Window selection seeds the frontmost candidate by default")
func windowSeedFrontmost() {
    let model = windowModel()
    #expect(model.selectedWindowID == 10)
    #expect(model.selectedWindowOrdinal == 1)
}

@Test("Window seed prefers the focused AX window, then pointer, then frontmost")
func windowSeedPriority() {
    var model = CaptureSelectionModel(mode: .window, displays: [mainDisplay], windows: windowFixtures())
    model.seedWindowSelection(focusedWindowID: 12, pointerLocation: CGPoint(x: 750, y: 550))
    #expect(model.selectedWindowID == 12)

    var pointerModel = CaptureSelectionModel(mode: .window, displays: [mainDisplay], windows: windowFixtures())
    pointerModel.seedWindowSelection(focusedWindowID: 999, pointerLocation: CGPoint(x: 750, y: 550))
    #expect(pointerModel.selectedWindowID == 11)

    var fallbackModel = CaptureSelectionModel(mode: .window, displays: [mainDisplay], windows: windowFixtures())
    fallbackModel.seedWindowSelection(focusedWindowID: nil, pointerLocation: CGPoint(x: -50, y: -50))
    #expect(fallbackModel.selectedWindowID == 10)
}

@Test("Tab cycling follows the stable session order and wraps")
func windowStableCycling() {
    var model = windowModel()
    let changed8 = model.selectNextWindow()
    #expect(changed8)
    #expect(model.selectedWindowID == 11)
    model.selectNextWindow()
    model.selectNextWindow()
    #expect(model.selectedWindowID == 13)
    model.selectNextWindow()
    #expect(model.selectedWindowID == 10) // wrapped

    let changed9 = model.selectPreviousWindow()
    #expect(changed9)
    #expect(model.selectedWindowID == 13) // wrapped backward
}

@Test("Spatial navigation selects the nearest candidate in each direction")
func windowSpatialNavigation() {
    var model = windowModel() // selected: 10 (top-left)
    let changed10 = model.selectWindow(inDirection: .right)
    #expect(changed10)
    #expect(model.selectedWindowID == 11) // top-right

    let changed11 = model.selectWindow(inDirection: .down)
    #expect(changed11)
    #expect(model.selectedWindowID == 13) // bottom-right

    let changed12 = model.selectWindow(inDirection: .left)
    #expect(changed12)
    #expect(model.selectedWindowID == 12) // bottom-left

    let changed13 = model.selectWindow(inDirection: .up)
    #expect(changed13)
    #expect(model.selectedWindowID == 10) // back to top-left

    // No candidate further left: the command is a clean no-op.
    let changed14 = model.selectWindow(inDirection: .left)
    #expect(!changed14)
    #expect(model.selectedWindowID == 10)
}

@Test("Spatial ties resolve to the stable session order")
func windowSpatialTies() {
    let overlapping = [
        CaptureSelectionWindow(id: 20, frame: CGRect(x: 0, y: 0, width: 300, height: 300), ownerPID: 1),
        CaptureSelectionWindow(id: 21, frame: CGRect(x: 600, y: 0, width: 300, height: 300), ownerPID: 1),
        CaptureSelectionWindow(id: 22, frame: CGRect(x: 600, y: 0, width: 300, height: 300), ownerPID: 1),
    ]
    var model = CaptureSelectionModel(mode: .window, displays: [mainDisplay], windows: overlapping)
    model.seedWindowSelection()
    let changed15 = model.selectWindow(inDirection: .right)
    #expect(changed15)
    // 21 and 22 tie exactly; the earlier stable entry wins deterministically.
    #expect(model.selectedWindowID == 21)
}

@Test("Spatial window navigation crosses displays with negative origins")
func windowSpatialNavigationAcrossDisplays() {
    let windows = [
        CaptureSelectionWindow(
            id: 50,
            frame: CGRect(x: 240, y: 280, width: 600, height: 500),
            ownerPID: 1
        ),
        CaptureSelectionWindow(
            id: 51,
            frame: CGRect(x: -1_700, y: 120, width: 900, height: 700),
            ownerPID: 2
        ),
    ]
    var model = CaptureSelectionModel(
        mode: .window,
        displays: [mainDisplay, leftDisplay],
        windows: windows
    )
    model.seedWindowSelection()

    let movedLeft = model.selectWindow(inDirection: .left)
    #expect(movedLeft)
    #expect(model.selectedWindowID == 51)
    let movedRight = model.selectWindow(inDirection: .right)
    #expect(movedRight)
    #expect(model.selectedWindowID == 50)
}

@Test("Pointer hover shares selection state with keyboard cycling")
func windowPointerKeyboardSharedState() {
    var model = windowModel()
    let changed16 = model.selectWindow(id: 13)
    #expect(changed16)
    let changed17 = model.selectNextWindow()
    #expect(changed17)
    #expect(model.selectedWindowID == 10) // continues from the hover selection
}

// MARK: - Invalidation and refresh

@Test("Removing the selected window picks the deterministic successor")
func windowRemovalSuccessor() {
    var model = windowModel()
    model.selectWindow(id: 11)
    let successor = model.removeWindow(id: 11)
    #expect(successor?.id == 12) // next in stable order
    #expect(model.windows.count == 3)

    // Removing the last entry falls back to the previous one.
    model.selectWindow(id: 13)
    let fallback = model.removeWindow(id: 13)
    #expect(fallback?.id == 12)
}

@Test("Removing every window yields an honest empty state")
func windowRemovalToEmpty() {
    var model = windowModel()
    for id in [10, 11, 12, 13] as [UInt32] {
        model.removeWindow(id: id)
    }
    #expect(model.windows.isEmpty)
    #expect(model.selectedWindow == nil)
    #expect(!model.canConfirm)
    #expect(model.confirmationTarget == nil)
}

@Test("Refreshing candidates preserves selection by stable capture identity")
func windowRefreshPreservesSelection() {
    var model = windowModel()
    model.selectWindow(id: 12)

    // Same identity, new geometry and order.
    let refreshed = [
        CaptureSelectionWindow(id: 12, frame: CGRect(x: 50, y: 60, width: 500, height: 400), ownerPID: 2000),
        CaptureSelectionWindow(id: 10, frame: CGRect(x: 100, y: 500, width: 400, height: 300), ownerPID: 1000),
    ]
    model.replaceWindows(refreshed)
    #expect(model.selectedWindowID == 12)
    #expect(model.selectedWindow?.frame.width == 500)

    // Selection vanished in the refresh: successor at the same position.
    model.replaceWindows([CaptureSelectionWindow(id: 30, frame: .init(x: 0, y: 0, width: 100, height: 100), ownerPID: 1)])
    #expect(model.selectedWindowID == 30)
}

// MARK: - Mode switching

@Test("Mode switching restores each mode's last valid target")
func modeSwitchingRestoresState() {
    var model = CaptureSelectionModel(mode: .region, displays: [mainDisplay], windows: windowFixtures())
    model.moveRegion(.left) // seed region
    let rect = model.regionRect!

    model.setMode(.window)
    model.seedWindowSelection()
    model.selectWindow(id: 11)
    guard case .window(let selected)? = model.confirmationTarget else {
        Issue.record("expected window target")
        return
    }
    #expect(selected.id == 11)

    model.setMode(.region)
    #expect(model.regionRect == rect)
    guard case .region(let restored, let displayID)? = model.confirmationTarget else {
        Issue.record("expected region target")
        return
    }
    #expect(restored == rect)
    #expect(displayID == 1)

    model.setMode(.window)
    #expect(model.selectedWindowID == 11)
}

// MARK: - Displays

@Test("Display cycling wraps and survives negative origins and mixed scales")
func displayCycling() {
    var model = CaptureSelectionModel(mode: .display, displays: [mainDisplay, leftDisplay])
    #expect(model.activeDisplayID == 1)
    let changed18 = model.selectNextDisplay()
    #expect(changed18)
    #expect(model.activeDisplayID == 2)
    #expect(model.activeDisplay?.frame.minX == -1920)
    let changed19 = model.selectNextDisplay()
    #expect(changed19)
    #expect(model.activeDisplayID == 1) // wrapped
    let changed20 = model.selectPreviousDisplay()
    #expect(changed20)
    #expect(model.activeDisplayID == 2)
    #expect(model.activeDisplayOrdinal == 2)
}

@Test("Single display refuses to cycle")
func singleDisplayNoCycle() {
    var model = CaptureSelectionModel(mode: .display, displays: [mainDisplay])
    let changed21 = model.selectNextDisplay()
    #expect(!changed21)
    #expect(model.activeDisplayID == 1)
}

@Test("Disconnecting the active display invalidates instead of redirecting silently")
func displayDisconnect() {
    var model = CaptureSelectionModel(mode: .region, displays: [mainDisplay, leftDisplay])
    model.moveRegion(.left) // seed on display 1
    let survivor = model.removeDisplay(id: 1)
    #expect(survivor?.id == 2)
    #expect(model.regionRect == nil) // stale geometry dropped, not re-homed
    #expect(model.confirmationTarget == nil)

    _ = model.removeDisplay(id: 2)
    #expect(model.activeDisplay == nil)
    #expect(!model.canConfirm)
}

// MARK: - Confirmation validity

@Test("Confirmation is refused for invalid targets")
func confirmationRefusal() {
    var model = CaptureSelectionModel(mode: .region, displays: [mainDisplay])
    #expect(!model.canConfirm) // no region yet

    model.setMode(.window)
    #expect(!model.canConfirm) // no candidates

    model.setMode(.display)
    #expect(model.canConfirm) // a display always exists here
    guard case .display(let display)? = model.confirmationTarget else {
        Issue.record("expected display target")
        return
    }
    #expect(display.id == 1)
}

// MARK: - AX matching

@Test("AX focused window matches a capture candidate by PID and frame overlap")
func axMatchByPIDAndFrame() {
    let candidates = windowFixtures()
    let match = CaptureAXWindowMatcher.match(
        pid: 1000,
        frame: CGRect(x: 705, y: 495, width: 396, height: 302), // slightly off from window 11
        title: nil,
        in: candidates
    )
    #expect(match?.id == 11)
}

@Test("AX title breaks overlap ties but is never the sole identity")
func axTitleAsSupportingSignal() {
    let twins = [
        CaptureSelectionWindow(id: 40, frame: CGRect(x: 0, y: 0, width: 400, height: 300), ownerPID: 1, title: "Alpha"),
        CaptureSelectionWindow(id: 41, frame: CGRect(x: 0, y: 0, width: 400, height: 300), ownerPID: 1, title: "Beta"),
    ]
    let match = CaptureAXWindowMatcher.match(
        pid: 1,
        frame: CGRect(x: 0, y: 0, width: 400, height: 300),
        title: "Beta",
        in: twins
    )
    #expect(match?.id == 41)

    // Title alone (wrong PID) never matches.
    let wrongPID = CaptureAXWindowMatcher.match(pid: 99, frame: nil, title: "Alpha", in: twins)
    #expect(wrongPID == nil)
}

@Test("AX match tolerates a missing frame and missing titles")
func axMatchMissingMetadata() {
    let candidates = windowFixtures()
    // No frame, title present: title among same-PID windows.
    let byTitle = CaptureAXWindowMatcher.match(pid: 1000, frame: nil, title: "Mail", in: candidates)
    #expect(byTitle?.id == 11)

    // No frame, no title: frontmost window of that process.
    let frontmost = CaptureAXWindowMatcher.match(pid: 2000, frame: nil, title: nil, in: candidates)
    #expect(frontmost?.id == 12)
}

@Test("Contradictory AX geometry falls back to no match")
func axMatchContradictoryFrame() {
    let candidates = windowFixtures()
    // Right PID but a frame that overlaps nothing of that process.
    let match = CaptureAXWindowMatcher.match(
        pid: 1000,
        frame: CGRect(x: -5000, y: -5000, width: 100, height: 100),
        title: nil,
        in: candidates
    )
    #expect(match == nil)
}
#endif
