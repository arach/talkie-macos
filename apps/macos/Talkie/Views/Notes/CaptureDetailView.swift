//
//  CaptureDetailView.swift
//  Talkie
//
//  Image-first detail surface for a single Capture (standalone screenshot).
//  Used by LibraryView when the selected item's type is .capture.
//
//  Captures are the low-ceremony bucket — "anything grabbed in passing."
//  The detail puts the image at center stage with a derived caption that
//  promotes the Capture to a Note the moment it gets edited.
//
//  Studio source of truth:
//    design/studio/components/studies/MacCaptureDetail.tsx
//
//  Palette: Scope editorial tokens resolved through the active Talkie
//  theme. Scope keeps the cool-gray paper canon; dark themes receive
//  readable themed paper/ink instead of static Scope inks.
//
//  Performance: everything derived from the capture (decoded assets, file
//  resolution, labels) is resolved once in `CaptureDetailInfo` when the
//  view is created, reusing the Library's media snapshot when it has one.
//  The hero image decodes off the main actor at display size; file size is
//  read in a task. `body` never touches the filesystem or JSON.
//

import AppKit
import ImageIO
import SwiftUI
import TalkieKit

private enum CapturePreviewMedia: Equatable {
    case image(URL)
    case video(URL)
    case file(URL, RecordingAttachment)
    case unavailable

    var url: URL? {
        switch self {
        case .image(let url), .video(let url), .file(let url, _):
            return url
        case .unavailable:
            return nil
        }
    }

    static func == (lhs: CapturePreviewMedia, rhs: CapturePreviewMedia) -> Bool {
        lhs.url == rhs.url
    }
}

private enum CaptureRailMetrics {
    static let minWidth: CGFloat = 200
    static let maxWidth: CGFloat = 300
    static let widthFraction: CGFloat = 0.18

    static let leadingPadding: CGFloat = 18
    static let trailingPadding: CGFloat = 24
    static let topPadding: CGFloat = 40
    static let bottomPadding: CGFloat = 28
    static let sectionSpacing: CGFloat = 22

    static let iconWidth: CGFloat = 16
    static let rowCornerRadius: CGFloat = 4
    static let rowMinHeight: CGFloat = 28
    static let rowHorizontalPadding: CGFloat = 8
    static let rowVerticalPadding: CGFloat = 5

    static let metaLabelWidth: CGFloat = 58
    static let visibleWorkflowCount = 4
}

private enum CaptureHeroMetrics {
    static let cornerRadius: CGFloat = 4
    /// Fit-mode decode ceiling. Covers a full-width 5K pane at 2x without
    /// decoding a 6K screenshot's full raster just to show it scaled down.
    static let fitMaxPixelSize = 2880
    static let passageMaxWidth: CGFloat = 720
}

// MARK: - Derived capture data

/// Everything the detail derives from a capture, resolved once per
/// selection. `TalkieObject.screenshots` & co. re-decode `assetsJSON` on
/// every access and the media resolver probes the filesystem, so none of
/// that may happen while SwiftUI evaluates `body`.
private struct CaptureDetailInfo {
    let shot: RecordingScreenshot?
    let clip: RecordingClip?
    let visualContext: RecordingVisualContext?
    let attachment: RecordingAttachment?
    let preview: CapturePreviewMedia
    let isTextCapture: Bool
    let pixelWidth: Int?
    let pixelHeight: Int?
    let sourceLabel: String
    let appName: String?
    let filename: String
    let headline: String
    let workflowAssetKind: WorkflowAssetKind?

    @MainActor
    init(capture: TalkieObject, snapshot: TalkieObjectMediaSnapshot?) {
        let assets = snapshot?.assets ?? capture.assets
        let shot = assets?.screenshots?.first
        let clip = assets?.clips?.first
        let visualContext = assets?.visualContexts?.first
        let attachments = assets?.attachments ?? []
        let primaryMedia = snapshot?.primaryMedia ?? CaptureMediaFileResolver.primaryMedia(in: assets)

        // Prefer the attachment that *is* the primary media; otherwise the
        // first attachment stands in as the hero file.
        let attachment: RecordingAttachment? = {
            guard !attachments.isEmpty else { return nil }
            if let mediaURL = primaryMedia?.url,
               let match = attachments.first(where: {
                   CaptureMediaFileResolver.attachmentURL(filename: $0.filename) == mediaURL
               }) {
                return match
            }
            return attachments.first
        }()

        let preview: CapturePreviewMedia
        switch primaryMedia {
        case .image(let url):
            preview = .image(url)
        case .video(let url):
            preview = .video(url)
        case .none:
            if let attachment, let url = CaptureMediaFileResolver.attachmentURL(filename: attachment.filename) {
                preview = .file(url, attachment)
            } else {
                preview = .unavailable
            }
        }
        let hasPreview = preview != .unavailable

        let isTextCapture: Bool = {
            if capture.type == .selection { return !hasPreview }
            if !hasPreview, let text = capture.text, !text.isEmpty { return true }
            return false
        }()

        let appName = [shot?.appName, clip?.appName, visualContext?.appName]
            .compactMap { $0 }
            .first { !$0.isEmpty }
        let windowTitle = [shot?.windowTitle, clip?.windowTitle, visualContext?.windowTitle]
            .compactMap { $0 }
            .first { !$0.isEmpty }

        let sourceLabel: String = {
            if let attachment {
                let label = Self.mediaLabel(for: attachment)
                return capture.type == .selection ? "Quick Selection · \(label)" : "Attachment · \(label)"
            }
            if isTextCapture { return "Quick Selection · text" }
            if let shot { return "Hyper+S · \(shot.captureMode)" }
            if let clip { return "Capture · \(clip.captureMode ?? "clip") video" }
            if let visualContext { return "Capture · \(visualContext.captureMode) video" }
            return "Capture · media"
        }()

        let filename: String = {
            if let attachment { return attachment.originalName }
            if let url = preview.url { return url.lastPathComponent }
            return shot?.filename
                ?? clip?.filename
                ?? visualContext?.sourceClipFilename
                ?? (isTextCapture ? "selection" : "capture")
        }()

        let workflowAssetKind: WorkflowAssetKind? = {
            if shot != nil { return .screenshot }
            if clip != nil || visualContext != nil { return .clip }
            if isTextCapture { return .text }
            switch attachment?.kind {
            case .image: return .image
            case .video: return .clip
            case .audio: return .audio
            case .pdf, .document, .other, .none: return nil
            }
        }()

        self.shot = shot
        self.clip = clip
        self.visualContext = visualContext
        self.attachment = attachment
        self.preview = preview
        self.isTextCapture = isTextCapture
        self.pixelWidth = shot?.width ?? clip?.width ?? visualContext?.width ?? attachment?.width
        self.pixelHeight = shot?.height ?? clip?.height ?? visualContext?.height ?? attachment?.height
        self.sourceLabel = sourceLabel
        self.appName = appName
        self.filename = filename
        // OCR isn't wired yet — the window title (or app) is the best caption.
        self.headline = isTextCapture
            ? capture.displayTitle
            : (windowTitle ?? appName.map { "From \($0)" } ?? capture.displayTitle)
        self.workflowAssetKind = workflowAssetKind
    }

    var aspectRatio: CGFloat {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else {
            return 16.0 / 10.0
        }
        return CGFloat(pixelWidth) / CGFloat(pixelHeight)
    }

    var dimensions: String? {
        guard let pixelWidth, let pixelHeight else { return nil }
        return "\(pixelWidth) × \(pixelHeight)"
    }

    static func mediaLabel(for attachment: RecordingAttachment) -> String {
        switch attachment.kind {
        case .image: return "image"
        case .video: return "video"
        case .audio: return "audio"
        case .pdf: return "PDF"
        case .document: return "document"
        case .other: return "attachment"
        }
    }
}

private enum CaptureDateFormat {
    static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d")
        return f
    }()

    static let time: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    static func dayLabel(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return day.string(from: date)
    }
}

// MARK: - View

struct CaptureDetailView: View {
    let capture: TalkieObject
    /// Library passes through so Delete from the rail can clear selection.
    var onDelete: (() -> Void)? = nil

    private let info: CaptureDetailInfo

    private var viewModel: RecordingsViewModel { .shared }
    private var workflowService: WorkflowService { .shared }

    // In-window markup takeover target (vs. the old floating panel).
    @State private var markupURL: URL?
    @State private var pendingWorkflow: Workflow?
    @State private var confirmingDelete = false
    @State private var fileBytes: Int64?

    init(capture: TalkieObject, onDelete: (() -> Void)? = nil) {
        self.capture = capture
        self.onDelete = onDelete
        self.info = CaptureDetailInfo(
            capture: capture,
            snapshot: RecordingsViewModel.shared.mediaSnapshots[capture.id]
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let marginWidth: CGFloat = max(
                CaptureRailMetrics.minWidth,
                min(CaptureRailMetrics.maxWidth, width * CaptureRailMetrics.widthFraction)
            )
            let bodyPad: CGFloat = width < 1300 ? 48 : (width * 0.05)

            HStack(alignment: .top, spacing: 0) {
                heroColumn(bodyPad: bodyPad)
                marginColumn(width: marginWidth)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(ThemedScopeCanvas.canvas)
        }
        .task(id: info.preview.url) { await loadFileSize() }
        .captureMarkupHost(url: $markupURL)
        .sheet(item: $pendingWorkflow) { workflow in
            CaptureWorkflowReviewSheet(workflow: workflow, recording: capture, screenshotFilename: info.shot?.filename)
        }
        .confirmationDialog(
            "Delete this capture?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive, action: deleteCapture)
        } message: {
            Text("\(info.filename) will be removed from Talkie.")
        }
    }

    // MARK: - Derived labels

    private var channelLabel: String {
        capture.type == .selection ? "SELECTION" : "CAPTURE"
    }

    private var dateLabel: String { CaptureDateFormat.dayLabel(capture.createdAt) }
    private var timeLabel: String { CaptureDateFormat.time.string(from: capture.createdAt) }

    private var fileSize: String? {
        if let attachment = info.attachment { return attachment.formattedSize }
        guard let fileBytes else { return nil }
        return ByteCountFormatter.string(fromByteCount: fileBytes, countStyle: .file)
    }

    private var byline: String {
        if info.isTextCapture {
            let words = capture.wordCount
            var parts = ["\(words) word\(words == 1 ? "" : "s")"]
            if let appName = info.appName { parts.append("from \(appName)") }
            return parts.joined(separator: " · ")
        }
        // The headline already names the app when there's no window title.
        return info.filename
    }

    private var captureWorkflows: [Workflow] {
        guard let kind = info.workflowAssetKind else { return [] }
        return workflowService.workflowsAccepting(capture.type, assetKind: kind, surface: .captureContextMenu)
    }

    private func loadFileSize() async {
        guard info.attachment == nil, let url = info.preview.url else { return }
        let bytes = await Task.detached(priority: .utility) { () -> Int64? in
            (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        }.value
        fileBytes = bytes
    }

    // MARK: - Hero column

    @ViewBuilder
    private func heroColumn(bodyPad: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Eyebrow — channel + when. The synthetic C-/S- sequence chip
            // is intentionally withheld until a real persistent display
            // ID exists.
            HStack(spacing: 10) {
                Text("· \(channelLabel)")
                    .font(TypeScale.channel)
                    .foregroundStyle(ThemedScopeAccent.capture)
                ThemedScopeRule(.subtle)
                Text("\(dateLabel) · \(timeLabel)")
                    .font(TypeScale.value)
                    .foregroundStyle(ThemedScopeInk.faint)
            }

            // Title — serif for authored/captioned material; the filename
            // is provenance and sits below as the byline.
            Text(info.headline)
                .font(TypeScale.heroCompact)
                .foregroundStyle(ThemedScopeInk.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .textSelection(.enabled)
            Text(byline)
                .font(TypeScale.value)
                .foregroundStyle(ThemedScopeInk.faint)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.top, 6)

            // Hero — fills the remaining height so tall screenshots and
            // long passages never push the caption action off the pane.
            Group {
                if info.isTextCapture {
                    textPassageHero
                } else {
                    mediaHeroStack
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 20)
            .layoutPriority(1)

            captionAction
                .padding(.top, 18)
        }
        .padding(.horizontal, bodyPad)
        .padding(.top, 40)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Promote-to-Note CTA. The capture stays in the same row in the
    /// library — it just changes shape, so the user can compose on top of
    /// it. Library re-routes to NoteDetailView because the type
    /// switched. ⌘E matches the note detail's Edit shortcut; ⌘N stays with
    /// New Window.
    private var captionAction: some View {
        HStack(spacing: 10) {
            Button(action: promoteToNote) {
                Text("＋ Add caption")
                    .font(TypeScale.channel)
                    .foregroundStyle(ThemedScopeAccent.brass)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(ThemedScopeAccent.amber.opacity(0.10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .stroke(ThemedScopeAccent.amber.opacity(0.40), lineWidth: 0.5)
                            )
                    )
            }
            .buttonStyle(.plain)
            .keyboardShortcut("e", modifiers: .command)
            .help("Turn this capture into a note (⌘E)")
            Text("⌘E")
                .font(TypeScale.chromeValue)
                .foregroundStyle(ThemedScopeInk.faint)
            Spacer(minLength: 0)
        }
    }

    private var textPassageParagraphs: [String] {
        let raw = capture.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return ["(empty selection)"] }
        return raw
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var textPassageHero: some View {
        // Captured passage as a quoted block. Scrolls inside the pane so a
        // long grab never overflows the column.
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(textPassageParagraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(TypeScale.body)
                        .foregroundStyle(ThemedScopeInk.primary)
                        .lineSpacing(5)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .textSelection(.enabled)
            .padding(24)
        }
        .frame(maxWidth: CaptureHeroMetrics.passageMaxWidth, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
                .fill(ThemedScopeCanvas.surface.opacity(0.55))
                .overlay(
                    RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
                        .stroke(ThemedScopeEdge.subtle, lineWidth: 0.5)
                )
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(ThemedScopeAccent.capture.opacity(0.45))
                .frame(width: 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var mediaHeroStack: some View {
        VStack(spacing: 12) {
            heroMedia
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            selectionTextNote
        }
    }

    @ViewBuilder
    private var heroMedia: some View {
        switch info.preview {
        case .image(let url):
            CaptureImageHero(
                url: url,
                aspectRatio: info.aspectRatio,
                pixelWidth: info.pixelWidth,
                pixelHeight: info.pixelHeight
            )
            // Drag the file out to other apps (Slack / Messages / Finder).
            // The pasteboard carries the on-disk URL so receivers treat it
            // as a real file, not bitmap data.
            .onDrag {
                TalkieInternalDrag.mark(NSItemProvider(contentsOf: url) ?? NSItemProvider(), sourceURL: url)
            }
        case .video(let url):
            CaptureVideoHero(url: url, aspectRatio: info.aspectRatio)
                .onDrag {
                    TalkieInternalDrag.mark(NSItemProvider(contentsOf: url) ?? NSItemProvider(), sourceURL: url)
                }
        case .file(let url, let attachment):
            attachmentFileHero(url: url, attachment: attachment)
                .onDrag {
                    TalkieInternalDrag.mark(NSItemProvider(contentsOf: url) ?? NSItemProvider(), sourceURL: url)
                }
        case .unavailable:
            unavailableMediaHero
        }
    }

    private func attachmentFileHero(url: URL, attachment: RecordingAttachment) -> some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 5)
                    .fill(ThemedScopeCanvas.surface.opacity(0.88))
                    .frame(width: 122, height: 86)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(ThemedScopeEdge.faint, lineWidth: 0.7)
                    )

                if attachment.kind == .audio {
                    CaptureAttachmentWaveform(seed: attachment.filename.hashValue)
                        .frame(width: 76, height: 34)
                } else {
                    Image(systemName: attachment.kind.icon)
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(ThemedScopeAccent.capture.opacity(0.80))
                }

                if let extensionLabel = extensionLabel(for: attachment) {
                    Text(extensionLabel)
                        .font(TypeScale.chrome)
                        .foregroundStyle(ThemedScopeInk.primary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 2)
                                .fill(ThemedScopeCanvas.canvas.opacity(0.92))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(ThemedScopeEdge.faint, lineWidth: 0.5)
                        )
                        .padding(8)
                        .frame(width: 122, height: 86, alignment: .topTrailing)
                }
            }

            VStack(spacing: 5) {
                Text(CaptureDetailInfo.mediaLabel(for: attachment))
                    .font(TypeScale.channel)
                    .foregroundStyle(ThemedScopeAccent.capture)
                Text(url.lastPathComponent == attachment.filename ? attachment.originalName : url.lastPathComponent)
                    .font(TypeScale.body.weight(.medium))
                    .foregroundStyle(ThemedScopeInk.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(attachment.formattedSize)
                    .font(TypeScale.value)
                    .foregroundStyle(ThemedScopeInk.faint)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 34)
        .frame(maxWidth: CaptureHeroMetrics.passageMaxWidth)
        .background(
            RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
                .fill(ThemedScopeCanvas.surface.opacity(0.55))
                .overlay(
                    RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
                        .stroke(ThemedScopeEdge.faint, lineWidth: 0.5)
                )
        )
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .help("Double-click to open")
    }

    @ViewBuilder
    private var selectionTextNote: some View {
        if capture.type == .selection,
           let text = capture.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            Text(text)
                .font(TypeScale.body)
                .foregroundStyle(ThemedScopeInk.subtle)
                .lineSpacing(4)
                .lineLimit(6)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(maxWidth: CaptureHeroMetrics.passageMaxWidth, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
                        .fill(ThemedScopeCanvas.surface.opacity(0.42))
                        .overlay(
                            RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
                                .stroke(ThemedScopeEdge.faint, lineWidth: 0.5)
                        )
                )
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(ThemedScopeAccent.capture.opacity(0.35))
                        .frame(width: 2)
                }
        }
    }

    private var unavailableMediaHero: some View {
        RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
            .fill(ThemedScopeCanvas.surface)
            .overlay(
                RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
                    .stroke(ThemedScopeEdge.faint, lineWidth: 0.5)
            )
            .aspectRatio(info.aspectRatio, contentMode: .fit)
            .overlay(
                VStack(spacing: 6) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(ThemedScopeInk.faint)
                    Text("Media file not found")
                        .font(TypeScale.note)
                        .foregroundStyle(ThemedScopeInk.subtle)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Margin rail

    @ViewBuilder
    private func marginColumn(width: CGFloat) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: CaptureRailMetrics.sectionSpacing) {
                actionsBlock
                workflowsBlock
                metaBlock(title: "Capture", rows: metaRows)
            }
            .padding(.leading, CaptureRailMetrics.leadingPadding)
            .padding(.trailing, CaptureRailMetrics.trailingPadding)
            .padding(.top, CaptureRailMetrics.topPadding)
            .padding(.bottom, CaptureRailMetrics.bottomPadding)
        }
        .scrollIndicators(.never)
        .frame(width: width, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .leading) {
            ThemedScopeRule(.subtle, axis: .vertical)
        }
    }

    private var metaRows: [(label: String, value: String, accent: Bool)] {
        var rows: [(String, String, Bool)] = [
            ("source", info.sourceLabel.replacing(" · ", with: "\n"), true),
        ]
        if let appName = info.appName { rows.append(("app", appName, false)) }
        rows.append(("captured", "\(dateLabel)\n\(timeLabel)", false))
        if let dimensions = info.dimensions { rows.append(("pixels", dimensions, false)) }
        rows.append(("size", fileSize ?? "—", false))
        return rows
    }

    @ViewBuilder
    private var actionsBlock: some View {
        railSection(title: "Actions") {
            CapRailAction(label: "Copy", icon: "doc.on.doc", isPrimary: true, action: copyCapture)
            switch info.preview {
            case .image:
                CapRailAction(label: "Markup", icon: "pencil.tip.crop.circle", action: openMarkup)
                CapRailAction(label: "Export", icon: "arrow.down.doc", action: exportCapture)
            case .video(let url):
                CapRailAction(label: "Edit video", icon: "slider.horizontal.3") {
                    NativeVideoTrimmerSession.open(mediaURL: url)
                }
            case .file, .unavailable:
                EmptyView()
            }
            if info.preview.url != nil {
                CapRailAction(label: "Open", icon: "arrow.up.right.square", action: openInDefault)
            }
            shareAction
            CapRailAction(
                label: capture.isPinned ? "Pinned" : "Pin",
                icon: capture.isPinned ? "pin.fill" : "pin",
                isActive: capture.isPinned,
                action: { Task { await viewModel.togglePin(capture) } }
            )
            ThemedScopeRule(.subtle)
                .padding(.vertical, 4)
            Menu {
                if info.preview.url != nil {
                    Button {
                        revealInFinder()
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                }
                if onDelete != nil {
                    Divider()
                    Button(role: .destructive) {
                        confirmingDelete = true
                    } label: {
                        Label("Delete Capture…", systemImage: "trash")
                    }
                }
            } label: {
                CapRailAction.menuLabel
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// ShareLink anchors the system picker on the row itself (the old
    /// NSSharingServicePicker call anchored at the window's corner).
    @ViewBuilder
    private var shareAction: some View {
        if let url = info.preview.url {
            ShareLink(item: url) { CapRailActionLabel(label: "Share", icon: "square.and.arrow.up") }
                .buttonStyle(.plain)
        } else if let text = capture.text, !text.isEmpty {
            ShareLink(item: text) { CapRailActionLabel(label: "Share", icon: "square.and.arrow.up") }
                .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var workflowsBlock: some View {
        let workflows = captureWorkflows
        let visibleCount = CaptureRailMetrics.visibleWorkflowCount
        if !workflows.isEmpty {
            railSection(title: "Workflows") {
                ForEach(Array(workflows.prefix(visibleCount))) { workflow in
                    CapWorkflowAction(
                        workflow: workflow,
                        isRunning: false,
                        action: { pendingWorkflow = workflow }
                    )
                }

                if workflows.count > visibleCount {
                    Menu {
                        ForEach(Array(workflows.dropFirst(visibleCount))) { workflow in
                            Button {
                                pendingWorkflow = workflow
                            } label: {
                                Label(workflow.name, systemImage: workflow.icon)
                            }
                        }
                    } label: {
                        CapRailMoreLabel(label: "\(workflows.count - visibleCount) more")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func railSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            railTitle(title)
                .padding(.bottom, 3)
            content()
        }
    }

    private func railTitle(_ title: String) -> some View {
        Text("· \(title)")
            .font(TypeScale.chrome)
            .foregroundStyle(ThemedScopeInk.faint)
    }

    private func metaBlock(title: String, rows: [(label: String, value: String, accent: Bool)]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            railTitle(title)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 8) {
                        Text(row.label)
                            .font(TypeScale.chrome)
                            .foregroundStyle(ThemedScopeInk.faint)
                            .frame(width: CaptureRailMetrics.metaLabelWidth, alignment: .leading)
                        Text(row.value)
                            .font(TypeScale.value)
                            .foregroundStyle(row.accent ? ThemedScopeAccent.capture : ThemedScopeInk.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func openInDefault() {
        guard let url = info.preview.url else { return }
        NSWorkspace.shared.open(url)
    }

    private func openMarkup() {
        guard case .image(let url) = info.preview else { return }
        CaptureMarkupCoordinator.shared.pendingMode = .markup
        markupURL = url
    }

    private func exportCapture() {
        guard case .image(let url) = info.preview else { return }
        CaptureMarkupCoordinator.shared.pendingMode = .export
        markupURL = url
    }

    private func copyCapture() {
        let pasteboard = NSPasteboard.general
        if info.isTextCapture, let text = capture.text, !text.isEmpty {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            ToastService.shared.showSuccess("Copied text")
            return
        }

        switch info.preview {
        case .image(let url):
            // Write the file URL alongside the bitmap so paste targets that
            // prefer files (Finder, Slack) get the original, not a re-encode.
            guard let image = NSImage(contentsOf: url) else { return }
            pasteboard.clearContents()
            pasteboard.writeObjects([image, url as NSURL])
            ToastService.shared.showSuccess("Copied image")
        case .video(let url), .file(let url, _):
            pasteboard.clearContents()
            pasteboard.writeObjects([url as NSURL])
            ToastService.shared.showSuccess("Copied file")
        case .unavailable:
            break
        }
    }

    private func revealInFinder() {
        guard let url = info.preview.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func deleteCapture() {
        Task {
            await viewModel.deleteRecording(capture)
            onDelete?()
        }
    }

    /// Promote this capture into a note so the user can author a
    /// caption / follow-on content. The screenshot stays attached;
    /// the library re-routes to NoteDetailView on the same id
    /// since the type now reads as `.note`.
    private func promoteToNote() {
        Task {
            do {
                var updated = capture
                updated.type = .note
                updated.lastModified = Date()
                let repository = TalkieObjectRepository()
                try await repository.saveRecording(updated)
                await viewModel.loadRecordings()
                ToastService.shared.showSuccess("Promoted to note")
            } catch {
                ToastService.shared.showError("Couldn't promote: \(error.localizedDescription)")
            }
        }
    }

    private func extensionLabel(for attachment: RecordingAttachment) -> String? {
        let originalExtension = (attachment.originalName as NSString).pathExtension
        let storedExtension = (attachment.filename as NSString).pathExtension
        let ext = originalExtension.isEmpty ? storedExtension : originalExtension
        guard !ext.isEmpty else { return nil }
        return String(ext.uppercased().prefix(5))
    }
}

// MARK: - Image hero

/// Screenshot hero with two modes: **fit** (default — the whole capture,
/// scaled into the pane) and **actual size** (1 image pixel per screen
/// pixel, scrollable). Click toggles. Decoding happens off the main actor:
/// fit mode decodes at display size, actual size decodes the full raster.
private struct CaptureImageHero: View {
    let url: URL
    let aspectRatio: CGFloat
    let pixelWidth: Int?
    let pixelHeight: Int?

    @Environment(\.displayScale) private var displayScale
    @State private var fitImage: NSImage?
    @State private var fullImage: NSImage?
    @State private var actualSize = false
    @State private var failed = false

    var body: some View {
        ZStack {
            if actualSize, let fullImage {
                actualSizeView(fullImage)
            } else {
                fitView
            }
        }
        .task(id: url) {
            fitImage = CaptureImageCache.image(for: url, maxPixelSize: CaptureHeroMetrics.fitMaxPixelSize)
            if fitImage == nil {
                fitImage = await CaptureImageCache.load(url, maxPixelSize: CaptureHeroMetrics.fitMaxPixelSize)
                failed = fitImage == nil
            }
        }
        .task(id: actualSize) {
            guard actualSize, fullImage == nil else { return }
            fullImage = await CaptureImageCache.load(url, maxPixelSize: nil)
            if fullImage == nil { actualSize = false }
        }
    }

    private var fitView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
                .fill(ThemedScopeCanvas.surface)
            if let fitImage {
                Image(nsImage: fitImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .transition(.opacity)
            } else if failed {
                Text("Couldn't read image")
                    .font(TypeScale.note)
                    .foregroundStyle(ThemedScopeInk.subtle)
            }
        }
        // The placeholder holds the capture's real aspect ratio, so the
        // pane doesn't jump when the decode lands.
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
                .stroke(ThemedScopeEdge.faint, lineWidth: 0.5)
        )
        .overlay(alignment: .bottomTrailing) { modeChip }
        .shadow(color: .black.opacity(0.08), radius: 12, y: 6)
        // Never upscale: small captures cap at one image pixel per point,
        // matching the markup editor's 100% ceiling.
        .frame(maxWidth: pixelWidth.map { CGFloat($0) }, maxHeight: pixelHeight.map { CGFloat($0) })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.15), value: fitImage != nil)
        .contentShape(Rectangle())
        .onTapGesture { if fitImage != nil { actualSize = true } }
        .help("Click to view at actual size")
    }

    private func actualSizeView(_ image: NSImage) -> some View {
        let scale = max(displayScale, 1)
        let size = CGSize(
            width: CGFloat(pixelWidth ?? Int(image.size.width)) / scale,
            height: CGFloat(pixelHeight ?? Int(image.size.height)) / scale
        )
        return ScrollView([.horizontal, .vertical]) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.none)
                .frame(width: size.width, height: size.height)
                .onTapGesture { actualSize = false }
        }
        .background(ThemedScopeCanvas.surface)
        .clipShape(RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: CaptureHeroMetrics.cornerRadius)
                .stroke(ThemedScopeEdge.faint, lineWidth: 0.5)
        )
        .overlay(alignment: .bottomTrailing) { modeChip }
        .help("Click to fit")
    }

    @ViewBuilder
    private var modeChip: some View {
        if fitImage != nil {
            Button {
                actualSize.toggle()
            } label: {
                Text(actualSize ? "1:1" : "FIT")
                    .font(TypeScale.chromeValue)
                    .foregroundStyle(ThemedScopeInk.muted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(ThemedScopeCanvas.canvas.opacity(0.9))
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .stroke(ThemedScopeEdge.faint, lineWidth: 0.5)
                            )
                    )
            }
            .buttonStyle(.plain)
            .padding(8)
            .help(actualSize ? "Fit to pane" : "View at actual size")
        }
    }
}

/// Small in-memory cache for decoded hero images, so moving back and forth
/// through the Library re-shows a capture instantly.
private enum CaptureImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 12
        return cache
    }()

    private static func key(_ url: URL, _ maxPixelSize: Int?) -> NSString {
        "\(url.path)#\(maxPixelSize.map(String.init) ?? "full")" as NSString
    }

    static func image(for url: URL, maxPixelSize: Int?) -> NSImage? {
        cache.object(forKey: key(url, maxPixelSize))
    }

    static func load(_ url: URL, maxPixelSize: Int?) async -> NSImage? {
        if let cached = image(for: url, maxPixelSize: maxPixelSize) { return cached }
        let box = await Task.detached(priority: .userInitiated) {
            CGImageBox(decode(url, maxPixelSize: maxPixelSize))
        }.value
        guard !Task.isCancelled, let cgImage = box.image else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.setObject(image, forKey: key(url, maxPixelSize))
        return image
    }

    private static func decode(_ url: URL, maxPixelSize: Int?) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        guard let maxPixelSize else {
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private final class CGImageBox: @unchecked Sendable {
        let image: CGImage?
        init(_ image: CGImage?) { self.image = image }
    }
}

private struct CaptureAttachmentWaveform: View {
    let seed: Int

    var body: some View {
        Canvas { ctx, size in
            var rng = SplitMix(seed: UInt64(bitPattern: Int64(seed)))
            let barCount = 15
            let gap: CGFloat = 2
            let barWidth = (size.width - gap * CGFloat(barCount - 1)) / CGFloat(barCount)
            for index in 0..<barCount {
                let x = CGFloat(index) * (barWidth + gap)
                let unit = CGFloat(rng.nextUnit())
                let height = max(5, size.height * (0.18 + unit * 0.76))
                let y = (size.height - height) / 2
                let rect = CGRect(x: x, y: y, width: barWidth, height: height)
                let path = Path(roundedRect: rect, cornerRadius: barWidth / 2)
                ctx.fill(path, with: .color(ThemedScopeAccent.capture.opacity(index % 3 == 0 ? 0.90 : 0.62)))
            }
        }
        .allowsHitTesting(false)
    }

    private struct SplitMix {
        var state: UInt64

        init(seed: UInt64) {
            state = seed == 0 ? 0xDEADBEEF : seed
        }

        mutating func nextUnit() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z = z ^ (z >> 31)
            return Double(z >> 11) / Double(UInt64(1) << 53)
        }
    }
}

private struct CaptureVideoHero: View {
    let url: URL
    let aspectRatio: CGFloat

    var body: some View {
        ZStack {
            Rectangle()
                .fill(ThemedScopeCanvas.surface)
            InlineClipPlayer(url: url)
                .id(url)
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(ThemedScopeEdge.faint, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.08), radius: 12, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Side-rail action row

private struct CapRailAction: View {
    let label: String
    let icon: String
    var isPrimary: Bool = false
    /// Sticky toggled state (Pin "on"). Distinct from `isPrimary`.
    var isActive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CapRailActionLabel(label: label, icon: icon, isPrimary: isPrimary, isActive: isActive)
        }
        .buttonStyle(.plain)
    }

    /// Reusable label for the rail's "More" menu button so the visual
    /// rhythm matches the rest of the rail rows.
    static var menuLabel: some View {
        CapRailMoreLabel(label: "More")
    }
}

/// Row chrome shared by rail buttons and the Share link. Owns its hover
/// state so a hovered row never re-evaluates the detail's body.
private struct CapRailActionLabel: View {
    let label: String
    let icon: String
    var isPrimary: Bool = false
    var isActive: Bool = false

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: (isPrimary || isActive) ? .semibold : .regular))
                .frame(width: CaptureRailMetrics.iconWidth, alignment: .center)
            Text(label)
                .font(TypeScale.body.weight((isPrimary || isActive) ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, CaptureRailMetrics.rowHorizontalPadding)
        .padding(.vertical, CaptureRailMetrics.rowVerticalPadding)
        .frame(maxWidth: .infinity, minHeight: CaptureRailMetrics.rowMinHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CaptureRailMetrics.rowCornerRadius)
                .fill(backgroundFill)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .animation(.easeOut(duration: 0.12), value: isActive)
    }

    private var foregroundColor: Color {
        if isActive { return ThemedScopeAccent.amber }
        if isPrimary { return hovered ? ThemedScopeAccent.amber : ThemedScopeAccent.brass }
        if hovered { return ThemedScopeInk.primary }
        return ThemedScopeInk.muted
    }

    private var backgroundFill: Color {
        if isActive { return ThemedScopeAccent.amber.opacity(hovered ? 0.18 : 0.1) }
        if isPrimary {
            return hovered ? ThemedScopeAccent.amber.opacity(0.14) : ThemedScopeAccent.amber.opacity(0.07)
        }
        return hovered ? ThemedScopeEdge.subtle : Color.clear
    }
}

private struct CapRailMoreLabel: View {
    let label: String

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .regular))
                .frame(width: CaptureRailMetrics.iconWidth, alignment: .center)
            Text(label)
                .font(TypeScale.body)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .foregroundStyle(ThemedScopeInk.muted)
        .padding(.horizontal, CaptureRailMetrics.rowHorizontalPadding)
        .padding(.vertical, CaptureRailMetrics.rowVerticalPadding)
        .frame(maxWidth: .infinity, minHeight: CaptureRailMetrics.rowMinHeight, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct CapWorkflowAction: View {
    let workflow: Workflow
    let isRunning: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: isRunning ? "hourglass" : workflow.icon)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: CaptureRailMetrics.iconWidth, alignment: .center)
                    .foregroundStyle(workflow.color.color)
                Text(workflow.name)
                    .font(TypeScale.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if workflow.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(workflow.color.color.opacity(0.75))
                }
            }
            .foregroundStyle(hovered || isRunning ? ThemedScopeInk.primary : ThemedScopeInk.muted)
            .padding(.horizontal, CaptureRailMetrics.rowHorizontalPadding)
            .padding(.vertical, CaptureRailMetrics.rowVerticalPadding)
            .frame(maxWidth: .infinity, minHeight: CaptureRailMetrics.rowMinHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: CaptureRailMetrics.rowCornerRadius)
                    .fill(isRunning ? workflow.color.color.opacity(0.14) : (hovered ? workflow.color.color.opacity(0.10) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: CaptureRailMetrics.rowCornerRadius)
                    .stroke(workflow.color.color.opacity(isRunning || hovered ? 0.24 : 0), lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isRunning)
        .onHover { hovered = $0 }
        .help(workflow.description.isEmpty ? workflow.name : workflow.description)
        .animation(.easeOut(duration: 0.12), value: hovered)
        .animation(.easeOut(duration: 0.12), value: isRunning)
    }
}
