import Testing
import TalkieKit
@testable import TalkieAgent

@MainActor
struct MeetingMenuControllerTests {
    @Test("A failed system tap is reported immediately while mic capture continues")
    func reportsMicOnlyDegradationImmediately() {
        var status = MeetingCaptureStatus(state: "recording")
        status.durationSeconds = 1
        status.micPacketCount = 1
        status.tapPacketCount = 0
        status.tapBinding = MeetingTapBinding.Phase.lost.rawValue

        let health = MeetingMenuController.feedHealth(status)

        #expect(health.dot == "🟡")
        #expect(health.text == "Mic only — system audio unavailable")
    }

    @Test("A failed system tap does not hide that the mic is still starting")
    func reportsWaitingForMicAfterSystemTapFailure() {
        var status = MeetingCaptureStatus(state: "recording")
        status.durationSeconds = 1
        status.micPacketCount = 0
        status.tapPacketCount = 0
        status.tapBinding = MeetingTapBinding.Phase.lost.rawValue

        let health = MeetingMenuController.feedHealth(status)

        #expect(health.dot == "🔴")
        #expect(health.text == "Waiting for mic — system audio unavailable")
    }

    @Test("An armed system tap keeps the normal startup grace copy")
    func preservesSystemTapStartupGrace() {
        var status = MeetingCaptureStatus(state: "recording")
        status.durationSeconds = 1
        status.micPacketCount = 1
        status.tapPacketCount = 0
        status.tapBinding = MeetingTapBinding.Phase.armed.rawValue

        let health = MeetingMenuController.feedHealth(status)

        #expect(health.dot == "🟡")
        #expect(health.text == "Mic only — no system audio yet")
    }
}
