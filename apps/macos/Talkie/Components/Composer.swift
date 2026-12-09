//
//  Composer.swift
//  Talkie macOS
//
//  The one input box for every Scope surface that sends text to a model
//  or an agent — Compose's edit instruction, the Workflow builder's turn,
//  the Skills landing chat. Anatomy, top to bottom:
//
//    text field          "Describe an edit…" · "Tell the builder…"
//    attachment strip    only while files are pending
//    hairline
//    control row         attach · status ··· model · mic · send
//
//  Callers own their state (draft text, attachments, dictation, the model
//  selection) and pass it in; the box owns only its file-importer sheet.
//  Slots are omitted by passing nil, and the layout stays identical
//  whichever slots are present, so the box reads the same everywhere.
//

import SwiftUI
import TalkieKit
import UniformTypeIdentifiers

private let log = Log(.ui)

// MARK: - Slots

/// The model chip: the current selection and where a pick goes. The
/// chip captions itself from the catalog.
struct ComposerModel {
    let currentModelId: String?
    let onPick: (LLMModel) -> Void
}

/// The mic: capture state and the toggle. `isDisabled` lets a caller park
/// the mic while another capture owns the microphone.
struct ComposerDictation {
    let isRecording: Bool
    let isTranscribing: Bool
    var isDisabled: Bool = false
    let toggle: () -> Void
}

/// Live state beside the controls — "listening", "revising · GPT-5.5",
/// or the last error.
struct ComposerStatus {
    enum Tone { case working, error }

    let text: String
    let tone: Tone

    static func working(_ text: String) -> ComposerStatus {
        ComposerStatus(text: text, tone: .working)
    }

    static func error(_ text: String) -> ComposerStatus {
        ComposerStatus(text: text, tone: .error)
    }

    var color: Color {
        switch tone {
        case .working: return Signal.text
        case .error:   return Composer.errorRed
        }
    }
}

/// One-tap actions mounted INSIDE the box, on a strip above the field.
/// They are shorthand for the instruction you would otherwise type, so
/// they belong on the same plate as the field rather than on furniture
/// of their own. `label` names the relationship in chrome caps.
///
/// Type-erased rather than generic: the composer is used with and
/// without this slot, and a generic parameter would force every call
/// site that omits it to spell out an empty type.
struct ComposerActions {
    let label: String
    let content: AnyView

    init<Content: View>(label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = AnyView(content())
    }
}

// MARK: - Composer

struct Composer: View {
    let placeholder: String
    @Binding var text: String
    /// Pass a binding to get the attach control and the pending-file
    /// strip; nil hides both.
    var attachments: Binding<[URL]>? = nil
    var model: ComposerModel? = nil
    var dictation: ComposerDictation? = nil
    /// Optional strip of one-tap actions above the field; nil hides it.
    var actions: ComposerActions? = nil
    var status: ComposerStatus? = nil
    /// The caller's request is in flight: the field locks and, when
    /// `onCancel` is given, a cancel control appears beside the status.
    var isBusy: Bool = false
    let canSend: Bool
    let onSend: () -> Void
    var onCancel: (() -> Void)? = nil
    var lineLimit: ClosedRange<Int> = 1...5
    var focus: FocusState<Bool>.Binding? = nil
    /// One-line box: send, status and cancel sit at the end of the field
    /// and the control footer goes away. Ignored when the box has
    /// attachments, a model picker or dictation, which need the footer.
    var inlineSend: Bool = false
    var style: Style = .plate

    /// `.plate` is the raised box with a tinted control footer. `.pill`
    /// is one rounded surface, field over controls with no seam, for
    /// pages where the composer is the whole page.
    enum Style { case plate, pill }

    @State private var isImporterPresented = false

    /// The recording/error red. No Scope token exists for it, so it lives
    /// here once instead of as a literal in every composer.
    static let errorRed = Color(red: 0.72, green: 0.32, blue: 0.18)

    /// Text inset from the box edge; the control row and its rule sit
    /// 4pt tighter so the attach button's own frame lands on the same
    /// visual margin as the first character.
    static let inset: CGFloat = 18
    static let radius: CGFloat = 10
    /// The control row's shared height — attach, chip, mic and send all
    /// stand this tall so the row reads as one line.
    static let controlHeight: CGFloat = 32

    private var radius: CGFloat { style == .pill ? 22 : Self.radius }

    private var isRecording: Bool { dictation?.isRecording ?? false }
    private var isTranscribing: Bool { dictation?.isTranscribing ?? false }
    private var fieldDisabled: Bool { isBusy || isRecording || isTranscribing }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let actions {
                actionsStrip(actions)
                // Quieter than the seam above the controls: this one
                // divides two kinds of input, not input from chrome.
                Rectangle()
                    .fill(Stroke.subtle)
                    .frame(height: 0.5)
            }

            if usesInlineSend {
                HStack(alignment: .center, spacing: 10) {
                    field
                    statusAndCancel
                    sendButton
                }
                .padding(.leading, Self.inset)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
            } else {
            field
                .padding(.horizontal, Self.inset)
                .padding(.top, 16)
                .padding(.bottom, style == .pill ? 6 : 14)

            if let attachments, !attachments.wrappedValue.isEmpty {
                AttachmentStrip(attachments: attachments.wrappedValue) { url in
                    attachments.wrappedValue.removeAll { $0 == url }
                }
                .padding(.horizontal, Self.inset)
                .padding(.bottom, 10)
            }

            // Full width, because it now caps the tinted footer below
            // rather than floating in paper: an inset rule would stop
            // short of a tint that does not, and the mismatch reads as a
            // mistake. It is the seam between field and controls.
            if style == .plate {
                Rectangle()
                    .fill(Stroke.faint)
                    .frame(height: 0.5)
            }

            // A bottom bar rather than more of the same paper: the
            // controls are chrome for the field above them, so they get
            // their own tinted footer. The tint is a wash on the pane,
            // not the sunken bay gray of a well — the box stays one
            // raised plate with a darker strip along its base. Only the
            // bottom corners round, so it meets the plate's edge exactly.
            controlRow
                .padding(.horizontal, Self.inset - 4)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    UnevenRoundedRectangle(
                        cornerRadii: .init(
                            bottomLeading: radius,
                            bottomTrailing: radius
                        )
                    )
                    .fill(style == .plate ? Ink.washSubtle : Color.clear)
                )
            }
        }
        .background(
            RoundedRectangle(cornerRadius: radius)
                .fill(Surface.pane)
        )
        // A raised plate like the page above it: hairline edge, quiet
        // shadow. The ember edge while recording is the one loud state.
        .overlay(
            RoundedRectangle(cornerRadius: radius)
                .stroke(isRecording ? Signal.solid : Stroke.faint, lineWidth: isRecording ? 1 : 0.5)
        )
        .cardLift(.card)
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true,
            onCompletion: handleImport
        )
    }

    /// The mirror of the control row: same tint, same insets, rounded
    /// on the top corners instead of the bottom. Field between them.
    private func actionsStrip(_ actions: ComposerActions) -> some View {
        HStack(spacing: 10) {
            Text(actions.label)
                .font(TypeScale.chrome)
                .foregroundStyle(Ink.subtle)

            actions.content

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Self.inset - 4)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            UnevenRoundedRectangle(
                cornerRadii: .init(
                    topLeading: Self.radius,
                    topTrailing: Self.radius
                )
            )
            .fill(Ink.washSubtle)
        )
    }

    @ViewBuilder
    private var field: some View {
        let base = TextField(placeholder, text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(usesInlineSend ? .system(size: 13) : Theme.current.typeBody)
            .foregroundStyle(Ink.primary)
            .lineLimit(lineLimit)
            .onSubmit { if canSend { onSend() } }
            .disabled(fieldDisabled)

        if let focus {
            base.focused(focus)
        } else {
            base
        }
    }

    private var controlRow: some View {
        HStack(alignment: .center, spacing: 10) {
            if let attachments {
                AttachButton(count: attachments.wrappedValue.count, systemImage: "plus") {
                    isImporterPresented = true
                }
            }

            statusAndCancel

            Spacer(minLength: 8)

            // The model reads as a setting of the send, so it sits with the
            // verbs on the right: model · mic · send. Borderless — the
            // caption and chevron are enough at this weight.
            if let model {
                ModelPickerChip(
                    currentModelId: model.currentModelId,
                    onPick: model.onPick
                )
            }

            if let dictation {
                MicButton(
                    isRecording: dictation.isRecording,
                    isTranscribing: dictation.isTranscribing,
                    action: dictation.toggle
                )
                .disabled(dictation.isDisabled)
                // A beat of air before the send disc so the two verbs
                // don't read as one control.
                .padding(.trailing, 6)
            }

            sendButton
        }
    }

    private var usesInlineSend: Bool {
        inlineSend && attachments == nil && model == nil && dictation == nil
    }

    @ViewBuilder
    private var statusAndCancel: some View {
        if let status {
            Text(status.text)
                .font(Theme.current.typeCaption)
                .foregroundStyle(status.color)
                .lineLimit(1)
                .truncationMode(.tail)
        }

        if isBusy, let onCancel {
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Ink.faint)
                    .frame(width: Self.controlHeight, height: Self.controlHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cancel")
            .accessibilityLabel("Cancel request")
        }
    }

    /// The primary verb of the box. A graphite disc while there is nothing
    /// to send, cobalt the moment there is — the color change is the
    /// "ready" signal, so the disc never has to fade. No keyboard
    /// shortcut: Return inside the field submits, and ⌘↩ belongs to
    /// whatever review affordance the surface may be showing.
    private var sendButton: some View {
        Button(action: onSend) {
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(canSend ? Surface.canvas : Ink.faint)
                .frame(width: Self.controlHeight, height: Self.controlHeight)
                .background(
                    Circle()
                        .fill(canSend ? (style == .pill ? Ink.primary : Accent.solid) : Ink.primary.opacity(0.07))
                )
                .contentShape(Circle())
        }
        .animation(.easeOut(duration: 0.15), value: canSend)
        .buttonStyle(.plain)
        .disabled(!canSend)
        .help("Send")
        .accessibilityLabel("Send")
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard let attachments else { return }
        switch result {
        case .success(let urls):
            for url in urls where !attachments.wrappedValue.contains(url) {
                attachments.wrappedValue.append(url)
            }
        case .failure(let error):
            log.error("Composer attachment import failed: \(error)")
        }
    }

    // MARK: - Message assembly

    /// Inline size cap per attached text file. Enough for a source file or
    /// a spec; past it the block is truncated with a note so one big log
    /// can't crowd out the message.
    static let attachmentInlineCharacterCap = 16_000

    /// The message a model receives: the typed text first, then each
    /// attachment as a fenced block named by file. Files that don't decode
    /// as UTF-8 are named but not inlined, so the model still knows they
    /// were attached.
    static func message(text: String, attachments: [URL]) -> String {
        guard !attachments.isEmpty else { return text }
        var parts: [String] = []
        if !text.isEmpty { parts.append(text) }

        for url in attachments {
            let name = url.lastPathComponent
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            guard let contents = try? String(contentsOf: url, encoding: .utf8) else {
                log.info("Composer attachment not UTF-8 text, named only: \(name)")
                parts.append("Attached file `\(name)` (binary, not inlined).")
                continue
            }

            var body = contents
            var note = ""
            if body.count > attachmentInlineCharacterCap {
                body = String(body.prefix(attachmentInlineCharacterCap))
                note = "\n… (truncated to \(attachmentInlineCharacterCap) characters)"
            }
            let fence = url.pathExtension
            parts.append("Attached file `\(name)`:\n```\(fence)\n\(body)\(note)\n```")
        }

        return parts.joined(separator: "\n\n")
    }
}
