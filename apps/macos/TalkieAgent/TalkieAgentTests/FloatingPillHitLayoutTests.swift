import AppKit
import Foundation
import Testing
@testable import TalkieAgent

struct FloatingPillHitLayoutTests {
    private var bottomCenter: FloatingPillHitLayout.Session {
        FloatingPillHitLayout.Session(
            hostingSize: CGSize(width: 240, height: 40),
            alignment: .center,
            captureTargetIsAbove: true,
            pillWidth: 160,
            pillHeight: 20,
            expandedWidth: 160,
            commandWidth: 240
        )
    }

    @Test("Idle clicks miss the transparent padding beside the sliver")
    func collapsedHitStaysOnTheSliver() {
        let session = bottomCenter
        let sliver = session.pillStripRect(isReceiving: false, commandHeld: false)

        #expect(sliver.width == FloatingPillHitLayout.collapsedWidth)
        #expect(sliver.height == FloatingPillHitLayout.collapsedHeight)
        #expect(abs(sliver.midX - 120) < 0.5)

        #expect(session.contains(
            NSPoint(x: sliver.midX, y: sliver.midY),
            isReceiving: false,
            commandHeld: false,
            captureTargetIsLocked: false
        ))
        #expect(!session.contains(
            NSPoint(x: 40, y: 10),
            isReceiving: false,
            commandHeld: false,
            captureTargetIsLocked: false
        ))
        #expect(!session.contains(
            NSPoint(x: 200, y: 10),
            isReceiving: false,
            commandHeld: false,
            captureTargetIsLocked: false
        ))
        #expect(!session.contains(
            NSPoint(x: sliver.midX, y: 10),
            isReceiving: false,
            commandHeld: false,
            captureTargetIsLocked: false
        ))
    }

    @Test("Once the pointer is on the sliver, the expanded pill stays hittable")
    func receivingUsesExpandedPill() {
        let session = bottomCenter
        let expanded = session.pillStripRect(isReceiving: true, commandHeld: false)

        #expect(expanded.width == 160)
        #expect(expanded.height == 20)
        #expect(session.contains(
            NSPoint(x: expanded.minX + 4, y: expanded.midY),
            isReceiving: true,
            commandHeld: false,
            captureTargetIsLocked: false
        ))
        #expect(!session.contains(
            NSPoint(x: expanded.minX + 4, y: expanded.midY),
            isReceiving: false,
            commandHeld: false,
            captureTargetIsLocked: false
        ))
    }

    @Test("Rendered pill bounds beat the static expanded strip")
    func renderedRectTightensHitArea() {
        var session = bottomCenter
        // 60×20 rendered capsule centered in the 240×40 host (bottom-left coords).
        session.renderedPillRect = CGRect(x: 90, y: 10, width: 60, height: 20)

        // 30pt outside the rendered rect horizontally — inside the old static
        // strip but outside the drawn capsule even with the -4 inset.
        #expect(!session.contains(
            NSPoint(x: 60, y: 20),
            isReceiving: true,
            commandHeld: false,
            captureTargetIsLocked: false
        ))
        #expect(session.contains(
            NSPoint(x: 120, y: 20),
            isReceiving: true,
            commandHeld: false,
            captureTargetIsLocked: false
        ))
    }

    @Test("Without rendered bounds the static width math still applies")
    func nilRenderedRectFallsBackToStatic() {
        let session = bottomCenter
        #expect(session.renderedPillRect == nil)
        // Expanded strip: 160 wide centered in 240 → x 40...200, and for a
        // bottom pill it occupies the lower half of the flipped host (y 20...40).
        #expect(session.contains(
            NSPoint(x: 100, y: 30),
            isReceiving: true,
            commandHeld: false,
            captureTargetIsLocked: false
        ))
    }

    @Test("A locked capture target is clickable without arming the whole window")
    func lockedCaptureTargetIsItsOwnHit() {
        let session = bottomCenter
        let badge = session.captureTargetRect
        let sliver = session.pillStripRect(isReceiving: false, commandHeld: false)

        #expect(badge.width == FloatingPillHitLayout.captureTargetWidth)
        #expect(abs(badge.midX - sliver.midX) < 0.5)
        #expect(session.contains(
            NSPoint(x: badge.midX, y: badge.midY),
            isReceiving: false,
            commandHeld: false,
            captureTargetIsLocked: true
        ))
        #expect(!session.contains(
            NSPoint(x: 40, y: badge.midY),
            isReceiving: false,
            commandHeld: false,
            captureTargetIsLocked: true
        ))
        #expect(!session.contains(
            NSPoint(x: badge.midX, y: badge.midY),
            isReceiving: false,
            commandHeld: false,
            captureTargetIsLocked: false
        ))
    }
}
