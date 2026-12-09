import Foundation
import Testing
@testable import TalkieAgent

@MainActor
struct CaptureTargetOptionsPopoverTests {
    @Test("AXTextField maps to Text field")
    func textField() {
        #expect(CaptureTargetOptionsPopover.fieldDescription(for: "AXTextField") == "Text field")
    }

    @Test("AXTextArea maps to Text area")
    func textArea() {
        #expect(CaptureTargetOptionsPopover.fieldDescription(for: "AXTextArea") == "Text area")
    }

    @Test("AXComboBox maps to Combo box")
    func comboBox() {
        #expect(CaptureTargetOptionsPopover.fieldDescription(for: "AXComboBox") == "Combo box")
    }

    @Test("nil role reports unavailable details")
    func nilRole() {
        #expect(CaptureTargetOptionsPopover.fieldDescription(for: nil) == "Field details unavailable")
    }

    @Test("Unknown role falls back to generic linked input")
    func unknownRole() {
        #expect(CaptureTargetOptionsPopover.fieldDescription(for: "AXScrollArea") == "Linked input")
    }
}

@MainActor
struct CaptureTargetOptionsCopyTests {
    @Test("Queue title pluralizes")
    func queueTitle() {
        #expect(CaptureTargetOptionsPopover.queueTitle(for: 0) == "No screenshots queued")
        #expect(CaptureTargetOptionsPopover.queueTitle(for: 1) == "1 screenshot queued")
        #expect(CaptureTargetOptionsPopover.queueTitle(for: 3) == "3 screenshots queued")
    }

    @Test("Empty queue detail depends on whether a field is linked")
    func queueDetail() {
        #expect(CaptureTargetOptionsPopover.queueDetail(for: 0, isLocked: true) == "Take a screenshot and it lands here.")
        #expect(CaptureTargetOptionsPopover.queueDetail(for: 0, isLocked: false) == "Focus a field and arm AppShot to start.")
        #expect(CaptureTargetOptionsPopover.queueDetail(for: 2, isLocked: true) == "Ready to deliver to this field.")
    }

    @Test("Disarm names what it discards")
    func disarmTitle() {
        #expect(CaptureTargetOptionsPopover.disarmTitle(for: 0) == "DISARM")
        #expect(CaptureTargetOptionsPopover.disarmTitle(for: 2) == "DISARM & DISCARD 2")
        #expect(CaptureTargetOptionsPopover.disarmHelp(for: 1).contains("1 queued screenshot"))
        #expect(CaptureTargetOptionsPopover.disarmHelp(for: 0).contains("nothing is discarded"))
    }

    @Test("Field icons are distinct per role")
    func fieldIcons() {
        #expect(CaptureTargetOptionsPopover.fieldIcon(for: "AXTextField") == "character.cursor.ibeam")
        #expect(CaptureTargetOptionsPopover.fieldIcon(for: nil) == "questionmark.circle")
    }

    @Test("Capture treatment options are offered by title")
    func treatmentOptions() {
        let options = CursorMicrophoneIndicator.shared.captureTreatmentOptions
        #expect(options.count == 4)
        #expect(options.contains("Border Ticks"))
    }
}
