//
//  TextRole.swift
//  TalkieKit
//
//  One type ladder for the Mac app. Views pick a role; the ladder owns
//  the size, weight and face. `Theme.type*` and the matching `TypeScale`
//  roles are aliases of these, so a change here moves every screen.
//
//  Two candidate ladders live side by side until one is picked on the
//  Studio page `/type-ladder`:
//
//    current   today's Theme.type* values, consolidated (no visual change)
//    proposed  the 2026-11-14 typography review
//
//  Whole points only. The user's UI text size setting moves every role
//  by whole points (`TextSizeStep`), never by a fractional scale.
//

import SwiftUI

/// What a piece of text is, not how big it is.
public enum TextRole: String, CaseIterable, Sendable {
    /// Stat numerals and hero figures.
    case display
    /// The page title: one per screen.
    case title
    /// Section headers inside a page. One idiom on every screen.
    case section
    /// Row and card titles inside a section.
    case rowTitle
    /// Dense UI copy: settings rows, controls, descriptions.
    case body
    /// Reading text: notes, transcripts, Learn.
    case reading
    /// Supporting copy beside a row title.
    case secondary
    /// Captions, footnotes, metadata words.
    case caption
    /// Field and stat labels. Sentence case, never mono.
    case label
    /// Numerals, timestamps, durations, counts. Mono.
    case value
    /// Paths, commands, console text. Mono.
    case code
}

public enum TextFace: String, Sendable {
    case sans
    case mono
}

public struct TextSpec: Equatable, Sendable {
    public let size: CGFloat
    public let weight: Font.Weight
    public let face: TextFace

    public init(_ size: CGFloat, _ weight: Font.Weight = .regular, _ face: TextFace = .sans) {
        self.size = size
        self.weight = weight
        self.face = face
    }
}

/// A complete ladder: one spec per role.
public struct TypeLadder: Sendable {
    public let name: String
    private let specs: [TextRole: TextSpec]

    public init(name: String, specs: [TextRole: TextSpec]) {
        precondition(Set(specs.keys) == Set(TextRole.allCases), "TypeLadder \(name) must define every role")
        precondition(specs.values.allSatisfy { $0.size == $0.size.rounded() }, "TypeLadder \(name): whole points only")
        self.name = name
        self.specs = specs
    }

    public subscript(role: TextRole) -> TextSpec { specs[role]! }

    /// Today's Theme.type* values. The top came down a step on 2026-11-14
    /// (display 28→24, title 22→20); the rest of the ladder holds.
    public static let current = TypeLadder(name: "current", specs: [
        .display:   TextSpec(24),
        .title:     TextSpec(20, .medium),
        .section:   TextSpec(14, .semibold),
        .rowTitle:  TextSpec(12),
        .body:      TextSpec(13),
        .reading:   TextSpec(13),
        .secondary: TextSpec(12),
        .caption:   TextSpec(11),
        .label:     TextSpec(11, .semibold),
        .value:     TextSpec(11, .regular, .mono),
        .code:      TextSpec(13, .regular, .mono),
    ])

    /// The 2026-11-14 typography review.
    public static let proposed = TypeLadder(name: "proposed", specs: [
        .display:   TextSpec(24),
        .title:     TextSpec(20, .semibold),
        .section:   TextSpec(15, .semibold),
        .rowTitle:  TextSpec(13, .medium),
        .body:      TextSpec(13),
        .reading:   TextSpec(14),
        .secondary: TextSpec(12),
        .caption:   TextSpec(11),
        .label:     TextSpec(11, .semibold),
        .value:     TextSpec(11, .regular, .mono),
        .code:      TextSpec(12, .regular, .mono),
    ])

    /// The ladder the app renders with. Switching is this one line.
    public static let active: TypeLadder = .current
}

/// The UI text size setting, as whole-point steps.
public enum TextSizeStep: Int, Sendable {
    case small = -1
    case medium = 0
    case large = 1
}

public extension TextRole {
    var spec: TextSpec { TypeLadder.active[self] }

    /// Point size after the user's size step, never below 9.
    func size(step: TextSizeStep = .medium) -> CGFloat {
        max(9, spec.size + CGFloat(step.rawValue))
    }

    /// System font for this role. Pass `weight` only for emphasis inside
    /// running text; hierarchy comes from the role.
    func font(step: TextSizeStep = .medium, weight: Font.Weight? = nil) -> Font {
        let spec = spec
        let design: Font.Design = spec.face == .mono ? .monospaced : .default
        return .system(size: size(step: step), weight: weight ?? spec.weight, design: design)
    }
}

// MARK: - Environment

private struct TextSizeStepKey: EnvironmentKey {
    static let defaultValue: TextSizeStep = .medium
}

public extension EnvironmentValues {
    /// The UI text size step. Set once at the window root.
    var textSizeStep: TextSizeStep {
        get { self[TextSizeStepKey.self] }
        set { self[TextSizeStepKey.self] = newValue }
    }
}

private struct TextRoleModifier: ViewModifier {
    let role: TextRole
    let weight: Font.Weight?
    @Environment(\.textSizeStep) private var step

    func body(content: Content) -> some View {
        content.font(role.font(step: step, weight: weight))
    }
}

public extension View {
    /// Set text by role. Prefer this to `.font(.system(size:))`.
    func textRole(_ role: TextRole, weight: Font.Weight? = nil) -> some View {
        modifier(TextRoleModifier(role: role, weight: weight))
    }
}

// MARK: - Shared pieces

/// The one section header. Sentence case, `section` role, optional
/// trailing accessory (a link, a count).
public struct SectionHeader<Trailing: View>: View {
    private let title: String
    private let trailing: Trailing

    public init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .textRole(.section)
                .foregroundStyle(Ink.primary)
            Spacer(minLength: 8)
            trailing
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

public extension SectionHeader where Trailing == EmptyView {
    init(_ title: String) {
        self.init(title) { EmptyView() }
    }
}

/// The one stat idiom: a sans numeral with tabular digits over a
/// sentence-case label. Mono spread "17m 17s" apart and split the idiom.
/// `.page` sets the numeral at the display size; `.compact` at the title
/// size for a row of readouts in a narrow pane.
public struct StatReadout: View {
    public enum Scale: Sendable { case page, compact }

    private let value: String
    private let label: String
    private let scale: Scale

    public init(_ value: String, label: String, scale: Scale = .page) {
        self.value = value
        self.label = label
        self.scale = scale
    }

    private var numeralFont: Font {
        switch scale {
        case .page:
            return .system(size: TextRole.display.spec.size, weight: .regular)
        case .compact:
            return .system(size: TextRole.title.spec.size, weight: .regular)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(numeralFont)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(Ink.primary)
            Text(label)
                .textRole(.caption)
                .foregroundStyle(Ink.faint)
        }
        .accessibilityElement(children: .combine)
    }
}
