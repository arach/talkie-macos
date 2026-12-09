import AppKit
import SwiftUI

/// Settings demos have no work to do while their pixels cannot be seen.
/// Keep a still frame when inactive, clipped, covered, or reducing motion.
struct PreviewAnimationTimeline<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPresented = false
    @State private var isVisible = false
    @ViewBuilder var content: (Date) -> Content

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.033, paused: !isPresented || !isVisible || reduceMotion)) { context in
            content(context.date)
        }
        .background {
            PreviewVisibilityReader { isVisible = $0 }
                .accessibilityHidden(true)
        }
        .onAppear { isPresented = true }
        .onDisappear { isPresented = false }
    }
}

/// SwiftUI appearance alone does not describe clipping or NSWindow occlusion.
/// This bridge reports changes from AppKit notifications, never a polling timer.
private struct PreviewVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> PreviewVisibilityView {
        let view = PreviewVisibilityView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: PreviewVisibilityView, context: Context) {
        view.onChange = onChange
        view.scheduleUpdate()
    }

    static func dismantleNSView(_ view: PreviewVisibilityView, coordinator: ()) {
        view.onChange = nil
        view.stopObserving()
    }
}

private final class PreviewVisibilityView: NSView {
    var onChange: ((Bool) -> Void)?
    private var lastVisibility = false
    private var updateTask: Task<Void, Never>?
    private var observedClipViews: [ObjectIdentifier] = []

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeVisibilityChanges()
        scheduleUpdate()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        observeVisibilityChanges()
        scheduleUpdate()
    }

    override func viewDidHide() {
        super.viewDidHide()
        scheduleUpdate()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        scheduleUpdate()
    }

    override func layout() {
        super.layout()
        if clipViews.map(ObjectIdentifier.init) != observedClipViews {
            observeVisibilityChanges()
        }
        scheduleUpdate()
    }

    private var clipViews: [NSClipView] {
        var result: [NSClipView] = []
        var ancestor = superview
        while let view = ancestor {
            if let clip = view as? NSClipView { result.append(clip) }
            ancestor = view.superview
        }
        return result
    }

    private func observeVisibilityChanges() {
        stopObserving()
        guard let window else { return }
        let center = NotificationCenter.default
        let selector = #selector(visibilityDidChange)
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            center.addObserver(self, selector: selector, name: name, object: NSApp)
        }
        center.addObserver(self, selector: selector, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        let clips = clipViews
        observedClipViews = clips.map(ObjectIdentifier.init)
        for clip in clips {
            clip.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: selector, name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    func stopObserving() {
        NotificationCenter.default.removeObserver(self)
        observedClipViews = []
        updateTask?.cancel()
        updateTask = nil
    }

    @objc private func visibilityDidChange(_ notification: Notification) {
        scheduleUpdate()
    }

    func scheduleUpdate() {
        guard updateTask == nil else { return }
        updateTask = Task { @MainActor [weak self] in
            // Never publish SwiftUI state from inside an AppKit layout pass.
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            self.updateTask = nil
            let isVisible = NSApp.isActive
                && self.window?.occlusionState.contains(.visible) == true
                && !self.isHiddenOrHasHiddenAncestor
                && !self.visibleRect.isEmpty
            guard isVisible != self.lastVisibility else { return }
            self.lastVisibility = isVisible
            self.onChange?(isVisible)
        }
    }
}
