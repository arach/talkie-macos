import Foundation
import Testing
@testable import TalkieKit

@Suite("Meeting capture display")
struct MeetingCaptureDisplayTests {

    @Test("placeholder title treats the ingest default as untitled")
    func placeholderTitle() {
        #expect(MeetingCaptureDisplay.isPlaceholderTitle(nil))
        #expect(MeetingCaptureDisplay.isPlaceholderTitle(""))
        #expect(MeetingCaptureDisplay.isPlaceholderTitle("Meeting"))
        #expect(MeetingCaptureDisplay.isPlaceholderTitle(" meeting "))
        #expect(!MeetingCaptureDisplay.isPlaceholderTitle("Weekly sync"))
    }

    @Test("placeholder headline uses floored minutes")
    func placeholderHeadline() {
        #expect(MeetingCaptureDisplay.placeholderHeadline(duration: 39 * 60 + 2) == "39-minute meeting")
        #expect(MeetingCaptureDisplay.placeholderHeadline(duration: 60) == "1-minute meeting")
        #expect(MeetingCaptureDisplay.placeholderHeadline(duration: 48) == "48-second meeting")
    }

    @Test("beam pending stage names the gap when there is no digest")
    func beamPendingStage() {
        // A digest means the card can draw itself; nothing to announce.
        #expect(MeetingCaptureDisplay.beamPendingStage(
            hasDigest: true, transcriptionStatus: .success, hasSpeakerTurns: true) == nil)
        // ...even for a meeting that is otherwise bare.
        #expect(MeetingCaptureDisplay.beamPendingStage(
            hasDigest: true, transcriptionStatus: .pending, hasSpeakerTurns: false) == nil)

        #expect(MeetingCaptureDisplay.beamPendingStage(
            hasDigest: false, transcriptionStatus: .pending, hasSpeakerTurns: false)
            == "Not transcribed yet.")
        #expect(MeetingCaptureDisplay.beamPendingStage(
            hasDigest: false, transcriptionStatus: .failed, hasSpeakerTurns: false)
            == "Transcription failed.")
        // The case that used to hide the meeting outright: local transcript
        // done, cloud annotation unreachable.
        #expect(MeetingCaptureDisplay.beamPendingStage(
            hasDigest: false, transcriptionStatus: .success, hasSpeakerTurns: false)
            == "Transcript ready. Speaker names pending.")
        #expect(MeetingCaptureDisplay.beamPendingStage(
            hasDigest: false, transcriptionStatus: .success, hasSpeakerTurns: true)
            == "Summary pending.")
    }

    @Test("lostFeeds prefers the typed field over feedNotes")
    func typedLostFeedsWin() {
        let meeting = MeetingCaptureInfo(
            outcome: "oneFeedLost",
            feedNotes: ["feedLost (mic) ×1"],
            lostFeeds: ["system"]
        )
        #expect(MeetingCaptureDisplay.lostFeeds(in: meeting) == [.remoteMix])
    }

    @Test("lostFeeds falls back to feedNotes when the typed field is absent")
    func feedNotesFallback() {
        let meeting = MeetingCaptureInfo(
            outcome: "oneFeedLost",
            feedNotes: ["feedLost (mic) ×2"]
        )
        #expect(MeetingCaptureDisplay.lostFeeds(in: meeting) == [.localMic])
    }

    @Test("oneFeedLost text names the surviving side")
    func oneFeedLostCopy() {
        let sysLost = MeetingCaptureInfo(outcome: "oneFeedLost", lostFeeds: ["system"])
        #expect(MeetingCaptureDisplay.oneFeedLostText(sysLost)
            == "The system audio was lost — only your microphone was captured.")

        let micLost = MeetingCaptureInfo(outcome: "oneFeedLost", lostFeeds: ["mic"])
        #expect(MeetingCaptureDisplay.oneFeedLostText(micLost)
            == "Your microphone was lost — only the other side of the call was captured.")
    }

    @Test("channel pair reports MIC and SYS independently")
    func channelPair() {
        let channels = MeetingCaptureDisplay.channels(
            in: MeetingCaptureInfo(outcome: "oneFeedLost", lostFeeds: ["system"])
        )
        #expect(channels.map(\.code) == ["MIC", "SYS"])
        #expect(channels.map(\.lost) == [false, true])
        #expect(channels.map(\.statusLabel) == ["captured", "lost"])
    }

    @Test("pending copy names the missing side of the call")
    func pendingCopy() {
        #expect(
            MeetingCaptureDisplay.pendingHeadline(duration: 39 * 60 + 2)
                == "39 minutes of audio is ready."
        )
        #expect(
            MeetingCaptureDisplay.pendingBody(lost: [.remoteMix])
                .contains("Only your microphone was captured")
        )
        #expect(
            MeetingCaptureDisplay.pendingBody(lost: [])
                .contains("Speaker names come later")
        )
    }
}
