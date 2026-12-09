import Foundation
import Testing
@testable import TalkieKit

@Suite("Meeting capture error copy")
struct MeetingCaptureErrorCopyTests {

    @Test("maps the Core Audio restore identifier")
    func mapsResumeRequiresFreshUserAction() {
        #expect(
            MeetingCaptureErrorCopy.userFacingMessage(from: "resumeRequiresFreshUserAction")
                == MeetingCaptureErrorCopy.needsFreshClick
        )
        #expect(
            MeetingCaptureErrorCopy.userFacingMessage(
                from: "Meeting recorder failed to start: resumeRequiresFreshUserAction"
            ) == MeetingCaptureErrorCopy.needsFreshClick
        )
        #expect(
            MeetingCaptureErrorCopy.userFacingMessage(from: "requiresFreshUserAction")
                == MeetingCaptureErrorCopy.needsFreshClick
        )
    }

    @Test("bare camelCase dumps do not reach the user")
    func identifierFallback() {
        #expect(MeetingCaptureErrorCopy.looksLikeIdentifier("resumeRequiresFreshUserAction"))
        #expect(MeetingCaptureErrorCopy.looksLikeIdentifier("tapCreationFailed"))
        #expect(!MeetingCaptureErrorCopy.looksLikeIdentifier("Could not start the meeting recording."))
        #expect(
            MeetingCaptureErrorCopy.userFacingMessage(from: "tapCreationFailed")
                == MeetingCaptureErrorCopy.fallbackStart
        )
    }

    @Test("ordinary sentences pass through")
    func ordinarySentencesPassThrough() {
        let sentence = "No meeting session is recording"
        #expect(MeetingCaptureErrorCopy.userFacingMessage(from: sentence) == sentence)
    }
}
