//
//  CompleteView.swift
//  Talkie macOS
//
//  Completion step for onboarding
//  Design: Minimal, calm, task-focused
//

import SwiftUI
import TalkieKit

struct CompleteView: View {
    let onComplete: () -> Void
    @Bindable private var manager = OnboardingManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var animateGradient = false

    private var colors: OnboardingColors {
        OnboardingColors.forScheme(colorScheme)
    }

    /// Environment-aware starter shortcut (⌥⌘T in prod, ⌃⌥⌘T in dev)
    private var starterShortcut: String {
        HotkeyConfig.default.displayString
    }

    var body: some View {
        OnboardingStepLayout(
            colors: colors,
            title: "You're all set!",
            subtitle: "Here's what happens next",
            illustration: {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    SemanticColor.success.opacity(0.2),
                                    SemanticColor.success.opacity(0.1),
                                    SemanticColor.success.opacity(0)
                                ],
                                center: .center,
                                startRadius: 10,
                                endRadius: 50
                            )
                        )
                        .frame(width: 100, height: 100)

                    Circle()
                        .fill(SemanticColor.success.opacity(0.15))
                        .frame(width: 72, height: 72)

                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 56, weight: .medium))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [SemanticColor.success, SemanticColor.success.opacity(0.7)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .scaleEffect(animateGradient ? 1.0 : 0.8)
                        .opacity(animateGradient ? 1.0 : 0.6)
                }
                .onAppear {
                    withAnimation(.spring(response: 0.6, dampingFraction: 0.7)) {
                        animateGradient = true
                    }
                }
            },
            content: {
                VStack(spacing: Spacing.md) {
                    // Primary action — the first memo
                    FirstMemoCard(colors: colors, starterShortcut: starterShortcut)

                    // Deferred unlocks — features that ask for their permissions
                    // at the moment they're enabled, not before.
                    DeferredUnlocksCard(colors: colors)
                }
            },
            cta: {
                HStack {
                    Spacer()
                    OnboardingCTAButton(
                        colors: colors,
                        title: "Start talking",
                        icon: "checkmark",
                        action: onComplete
                    )
                }
            }
        )
    }
}

// MARK: - First Memo Card

private struct FirstMemoCard: View {
    let colors: OnboardingColors
    let starterShortcut: String

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: 6) {
                Image(systemName: "waveform.badge.mic")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(colors.accent)
                Text("Your first memo")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(colors.textSecondary)
            }

            HStack(spacing: Spacing.md) {
                ShortcutCard(
                    colors: colors,
                    keys: "R",
                    label: "Press R in Talkie to record"
                )

                Text("or")
                    .font(.system(size: 10))
                    .foregroundColor(colors.textTertiary)

                ShortcutCard(
                    colors: colors,
                    keys: starterShortcut,
                    label: "from anywhere"
                )
            }

            Text("Tap the record button or press R with Talkie focused — your voice lands in the library, already transcribed. The \(starterShortcut) shortcut works from any app; the first time you use it, macOS will ask for the Agent microphone once.")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(colors.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.sm)
                .fill(colors.surfaceCard)
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.sm)
                        .strokeBorder(colors.accent.opacity(0.25), lineWidth: 1)
                )
        )
        .frame(width: 420)
    }
}

// MARK: - Deferred Unlocks Card

/// Features that aren't set up yet — each carries its own permissions,
/// asked for only when the user turns the feature on.
private struct DeferredUnlocksCard: View {
    let colors: OnboardingColors

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("When you want more")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(colors.textTertiary)

            UnlockRow(
                colors: colors,
                icon: "keyboard",
                title: "Dictate into any app",
                detail: "Hold Right ⌃ while you talk — text lands where your cursor is. Asks for Agent mic + accessibility when enabled.",
                actionTitle: "Set up",
                action: {
                    // TalkieAgent's settings window owns its permissions
                    ServiceManager.shared.live.showSettings()
                }
            )

            UnlockRow(
                colors: colors,
                icon: "apple.intelligence",
                title: "AI commands",
                detail: "Apple Intelligence runs on-device — no key needed. Add a provider for bigger models.",
                actionTitle: "Models",
                action: {
                    NavigationState.shared.navigateToSettings(.models)
                    OnboardingManager.shared.completeOnboarding()
                }
            )
        }
        .padding(Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.sm)
                .fill(colors.surfaceCard.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.sm)
                        .strokeBorder(colors.border.opacity(0.5), lineWidth: 1)
                )
        )
        .frame(width: 420)
    }
}

private struct UnlockRow: View {
    let colors: OnboardingColors
    let icon: String
    let title: String
    let detail: String
    let actionTitle: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundColor(colors.textSecondary)
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(colors.textPrimary)

                Text(detail)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(colors.textTertiary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Button(action: action) {
                Text(actionTitle)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(isHovered ? .white : colors.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.xs)
                            .fill(isHovered ? colors.accent : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: CornerRadius.xs)
                            .strokeBorder(colors.accent, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
        }
    }
}

// MARK: - Shortcut Card

private struct ShortcutCard: View {
    let colors: OnboardingColors
    let keys: String
    let label: String

    var body: some View {
        VStack(spacing: Spacing.xs) {
            // Keycap
            ZStack {
                RoundedRectangle(cornerRadius: CornerRadius.sm)
                    .fill(colors.surfaceCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: CornerRadius.sm)
                            .strokeBorder(colors.border, lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.1), radius: 2, y: 1)

                Text(keys)
                    .font(.system(size: 16, weight: .semibold, design: .monospaced))
                    .foregroundColor(colors.accent)
            }
            .frame(width: keys.count > 2 ? 72 : 44, height: 40)

            Text(label)
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(colors.textTertiary)
                .multilineTextAlignment(.center)
        }
    }
}

#Preview("Light") {
    CompleteView(onComplete: {})
        .frame(width: 680, height: 520)
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    CompleteView(onComplete: {})
        .frame(width: 680, height: 520)
        .preferredColorScheme(.dark)
}
