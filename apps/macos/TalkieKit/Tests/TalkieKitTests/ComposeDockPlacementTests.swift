import CoreGraphics
import XCTest
@testable import TalkieKit

final class ComposeDockPlacementTests: XCTestCase {
    private let page = CGSize(width: 1600, height: 900)
    // The cluster lying flat (handle · wand · mic · ⌘K · …) and standing up.
    private let box = CGSize(width: 208, height: 36)
    private let upright = CGSize(width: 52, height: 236)
    private let margin: CGFloat = 4

    private func center(_ spot: ComposeDockSpot) -> CGPoint {
        spot.center(page: page, box: box, upright: upright, margin: margin)
    }

    private func land(_ spot: ComposeDockSpot, dx: CGFloat, dy: CGFloat) -> ComposeDockSpot {
        let start = center(spot)
        return ComposeDockSpot.nearest(
            to: CGPoint(x: start.x + dx, y: start.y + dy),
            page: page, box: box, upright: upright, margin: margin
        )
    }

    func testDefaultIsBottomCentre() {
        XCTAssertEqual(ComposeDockSpot.default, .bottomCenter)
    }

    func testCentersSitTheMarginInFromTheirEdge() {
        XCTAssertEqual(center(.bottomCenter), CGPoint(x: 800, y: 878))
        XCTAssertEqual(center(.topCenter), CGPoint(x: 800, y: 22))
        XCTAssertEqual(center(.bottomLeading), CGPoint(x: 108, y: 878))
        XCTAssertEqual(center(.bottomTrailing), CGPoint(x: 1492, y: 878))
        XCTAssertEqual(center(.leftCenter), CGPoint(x: 30, y: 450))
        XCTAssertEqual(center(.rightCenter), CGPoint(x: 1570, y: 450))
    }

    func testSideSpotsStandUpright() {
        XCTAssertEqual(ComposeDockSpot.leftCenter.axis, .vertical)
        XCTAssertEqual(ComposeDockSpot.rightCenter.axis, .vertical)
        for spot in [ComposeDockSpot.bottomCenter, .topCenter, .bottomLeading, .bottomTrailing] {
            XCTAssertEqual(spot.axis, .horizontal, "\(spot) should lie flat")
        }
    }

    func testUprightDefaultsToTheFlatBoxTurned() {
        let c = ComposeDockSpot.leftCenter.center(page: page, box: box, margin: margin)
        XCTAssertEqual(c, CGPoint(x: 22, y: 450))
    }

    func testSmallNudgeStaysPut() {
        XCTAssertEqual(land(.bottomCenter, dx: 60, dy: -40), .bottomCenter)
    }

    func testDragUpLandsAtTop() {
        XCTAssertEqual(land(.bottomCenter, dx: 30, dy: -800), .topCenter)
    }

    func testDragSidewaysAlongTheBottomLandsInCorners() {
        XCTAssertEqual(land(.bottomCenter, dx: -620, dy: 0), .bottomLeading)
        XCTAssertEqual(land(.bottomCenter, dx: 620, dy: 0), .bottomTrailing)
    }

    func testDragToTheMiddleOfASideStandsItUp() {
        XCTAssertEqual(land(.bottomCenter, dx: -760, dy: -420), .leftCenter)
        XCTAssertEqual(land(.bottomCenter, dx: 760, dy: -420), .rightCenter)
    }

    func testDragFromASideBackToTheBottom() {
        XCTAssertEqual(land(.leftCenter, dx: 770, dy: 420), .bottomCenter)
        XCTAssertEqual(land(.rightCenter, dx: -60, dy: 420), .bottomTrailing)
    }

    func testDragFromTopReturnsToBottom() {
        XCTAssertEqual(land(.topCenter, dx: 690, dy: 850), .bottomTrailing)
        XCTAssertEqual(land(.topCenter, dx: 0, dy: 700), .bottomCenter)
    }

    func testNarrowPageFoldsCornersIntoCentre() {
        let narrow = CGSize(width: 200, height: 700)
        XCTAssertEqual(ComposeDockSpot.bottomLeading.center(page: narrow, box: box, margin: margin).x, 100)
        XCTAssertEqual(ComposeDockSpot.bottomTrailing.center(page: narrow, box: box, margin: margin).x, 100)
        let spot = ComposeDockSpot.nearest(
            to: CGPoint(x: 100, y: 690), page: narrow, box: box, upright: upright, margin: margin
        )
        XCTAssertEqual(spot, .bottomCenter)
    }

    func testStoredValuesRoundTrip() {
        XCTAssertEqual(ComposeDockSpot.allCases.count, 6)
        for spot in ComposeDockSpot.allCases {
            XCTAssertEqual(ComposeDockSpot(rawValue: spot.rawValue), spot)
        }
        XCTAssertNil(ComposeDockSpot(rawValue: "middle"))
        XCTAssertNil(ComposeDockSpot(rawValue: "caret"))
    }
}
