import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// A deterministic content column. Only its surface and edge rule extend into
/// the native titlebar; controls continue to respect the window safe area.
public struct ResizableContentColumn<Content: View>: View {
    @Environment(\.sidebarTopContentInset) private var topContentInset
    @Binding private var width: Double
    private let widthRange: ClosedRange<CGFloat>
    private let surface: Color
    private let divider: Color
    private let dividerWidth: CGFloat
    private let accessibilityLabel: String
    private let content: Content
    @GestureState private var translation: CGFloat = 0
    @State private var cursorIsPushed = false

    public init(
        width: Binding<Double>,
        widthRange: ClosedRange<CGFloat>,
        surface: Color,
        divider: Color,
        dividerWidth: CGFloat = BorderWidth.thin,
        accessibilityLabel: String,
        @ViewBuilder content: () -> Content
    ) {
        self._width = width
        self.widthRange = widthRange
        self.surface = surface
        self.divider = divider
        self.dividerWidth = dividerWidth
        self.accessibilityLabel = accessibilityLabel
        self.content = content()
    }

    private func clamped(_ value: CGFloat) -> CGFloat {
        min(widthRange.upperBound, max(widthRange.lowerBound, value))
    }

    public var body: some View {
        content
            .environment(\.sidebarTopContentInset, 0)
            .padding(.top, topContentInset)
            .frame(width: clamped(clamped(width) + translation))
            .frame(maxHeight: .infinity)
            .background {
                surface
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .trailing) {
                // Keep the structural edge above child backgrounds. The
                // column starts under the page header like every other page.
                Rectangle()
                    .fill(divider)
                    .frame(width: dividerWidth)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .trailing) {
                Color.clear
                    .frame(width: 10)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .updating($translation) { value, state, _ in
                                state = value.translation.width
                            }
                            .onEnded { value in
                                width = clamped(clamped(width) + value.translation.width)
                            }
                    )
                    .allowsHitTesting(widthRange.lowerBound != widthRange.upperBound)
                    .onHover { hovering in setResizeCursor(hovering) }
                    .accessibilityElement()
                    .accessibilityHidden(widthRange.lowerBound == widthRange.upperBound)
                    .accessibilityLabel(Text(accessibilityLabel))
                    .accessibilityValue(Text(clamped(width), format: .number.precision(.fractionLength(0))))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: width = clamped(width + 20)
                        case .decrement: width = clamped(width - 20)
                        @unknown default: break
                        }
                    }
            }
            .onDisappear { setResizeCursor(false) }
    }

    private func setResizeCursor(_ hovering: Bool) {
        #if canImport(AppKit)
        guard hovering != cursorIsPushed else { return }
        cursorIsPushed = hovering
        if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        #endif
    }
}
