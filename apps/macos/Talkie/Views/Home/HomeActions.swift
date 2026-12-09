import AppKit
import TalkieKit

/// Home's mutations use the repository directly. Database observation updates
/// its snapshot, without loading or retaining another screen's view model.
@MainActor
struct HomeActions {
    let navigation: NavigationState
    let reportError: (String) -> Void

    func open(_ recording: TalkieObject, in section: NavigationSection) {
        navigation.navigateToRecording(recording, in: section)
    }

    func openMeeting(_ id: UUID) {
        navigation.navigateToMeeting(id)
    }

    func delete(_ recording: TalkieObject) {
        Task {
            do {
                let repository = TalkieObjectRepository()
                if recording.type == .dictation {
                    try await repository.hardDeleteRecording(id: recording.id)
                } else {
                    try await repository.softDeleteRecording(id: recording.id)
                }
            } catch {
                failed("delete this item", error: error)
            }
        }
    }

    func promoteToMemo(_ recording: TalkieObject) {
        Task {
            do {
                _ = try await TalkieObjectRepository().promoteToMemo(id: recording.id)
                DictationStore.shared.refresh()
            } catch {
                failed("promote this dictation", error: error)
            }
        }
    }

    /// Saves a blank note and supplies it to the destination immediately.
    func createNote() {
        Task {
            do {
                let note = TalkieObject.newNote(id: UUID(), text: "")
                try await TalkieObjectRepository().saveRecording(note)
                navigation.navigateToRecording(note)
            } catch {
                failed("create a note", error: error)
            }
        }
    }

    /// Same path as ⌃⇧⌘D.
    func triggerDictation() {
        ServiceManager.shared.live.toggleRecording()
    }

    /// Same region capture the hotkey runs.
    func triggerCapture() {
        Task {
            guard let delegate = NSApp.delegate as? AppDelegate else { return }
            _ = await delegate.executeCapture(mode: .region)
        }
    }

    private func failed(_ action: String, error: Error) {
        Log(.ui).error("Home: failed to \(action): \(error)")
        reportError("Could not \(action). \(error.localizedDescription)")
    }

    static func copyToPasteboard(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func share(string: String?) {
        guard let string, !string.isEmpty,
              let contentView = NSApp.keyWindow?.contentView else { return }
        NSSharingServicePicker(items: [string]).show(relativeTo: .zero, of: contentView, preferredEdge: .minY)
    }

    static func copyImage(at url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }
}
