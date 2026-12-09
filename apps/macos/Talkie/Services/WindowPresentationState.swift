import Observation

/// Transient overlays owned by one window's navigation state.
/// App commands resolve the active window before changing these values;
/// views bind to their own instance, including while another window is key.
@MainActor @Observable
final class WindowPresentationState {
    var isContentSearchPresented = false
    var isCommandPalettePresented = false
    var isVoiceCommandPresented = false
    var isKeyboardHelpPresented = false
    var isReportSheetPresented = false
    var areInlineKeyboardHintsPresented = false

    /// Single-key navigation yields while one of these surfaces owns input.
    var capturesKeyboardInput: Bool {
        isCommandPalettePresented || isVoiceCommandPresented || isKeyboardHelpPresented
    }
}
