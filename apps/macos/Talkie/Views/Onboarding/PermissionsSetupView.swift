//
//  PermissionsSetupView.swift
//  Talkie macOS
//
//  Permissions setup step for onboarding
//  Minimal path: one permission (microphone) is all setup asks for.
//  Dictation and app-context permissions are deferred to the unlock card
//  on the final step — and to the moment each feature is first used.
//

import SwiftUI

struct PermissionsSetupView: View {
    let onNext: () -> Void
    @Bindable private var manager = OnboardingManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var isPulsing = false

    private var colors: OnboardingColors {
        OnboardingColors.forScheme(colorScheme)
    }

    private var requiredPermissionsGranted: Bool {
        manager.hasMicrophonePermission
    }

    var body: some View {
        OnboardingStepLayout(
            colors: colors,
            title: "Microphone",
            subtitle: "The only permission setup needs",
            illustration: {
                ZStack {
                    // Subtle pulse ring
                    Circle()
                        .fill(colors.accent.opacity(0.08))
                        .frame(width: 96, height: 96)
                        .scaleEffect(isPulsing ? 1.15 : 1.0)
                        .opacity(isPulsing ? 0.3 : 0.6)

                    // Main circle with light fill
                    Circle()
                        .fill(colors.accent.opacity(0.12))
                        .frame(width: 80, height: 80)

                    // Mic icon
                    Image(systemName: "mic.fill")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundColor(colors.accent)
                }
                .onAppear {
                    withAnimation(.easeInOut(duration: 2.0).repeatForever(autoreverses: true)) {
                        isPulsing = true
                    }
                }
            },
            content: {
                VStack(spacing: Spacing.md) {
                    PermissionRow(
                        colors: colors,
                        icon: "mic.fill",
                        title: "Microphone Access",
                        description: "So Talkie can hear you and transcribe what you say",
                        isGranted: manager.hasMicrophonePermission,
                        actionTitle: "Grant Access",
                        isRequired: true,
                        action: {
                            Task {
                                await manager.requestMicrophonePermission()
                            }
                        }
                    )
                    .frame(width: 420)

                    // What we are NOT asking for
                    VStack(spacing: Spacing.sm) {
                        Text("That's the whole list. Everything else waits until the feature needs it:")
                            .font(.system(size: 11))
                            .foregroundColor(colors.textSecondary)
                            .multilineTextAlignment(.center)

                        VStack(alignment: .leading, spacing: 6) {
                            DeferredPermissionRow(
                                colors: colors,
                                title: "Dictation into other apps",
                                detail: "asks for Agent mic + accessibility when you enable it"
                            )
                            DeferredPermissionRow(
                                colors: colors,
                                title: "Screen & context capture",
                                detail: "asks when you first capture or run a workflow"
                            )
                            DeferredPermissionRow(
                                colors: colors,
                                title: "AI provider keys",
                                detail: "optional — Apple Intelligence runs on-device, no key needed"
                            )
                        }
                    }
                    .padding(.top, Spacing.xs)
                }
            },
            cta: {
                HStack {
                    Spacer()
                    OnboardingCTAButton(
                        colors: colors,
                        title: "Continue",
                        icon: "arrow.right",
                        isEnabled: requiredPermissionsGranted,
                        action: onNext
                    )
                }
            }
        )
        .onAppear {
            manager.checkMicrophonePermission()
            if !manager.hasMicrophonePermission {
                manager.startMicrophonePolling()
            }
        }
    }
}

// MARK: - Deferred Permission Row

/// A permission we are deliberately not asking for yet.
private struct DeferredPermissionRow: View {
    let colors: OnboardingColors
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: "clock")
                .font(.system(size: 9))
                .foregroundColor(colors.textTertiary)
                .frame(width: 14)

            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(colors.textSecondary)

            Text("·")
                .foregroundColor(colors.textTertiary.opacity(0.6))

            Text(detail)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(colors.textTertiary)

            Spacer()
        }
        .frame(width: 420)
    }
}

// MARK: - Permission Row

private struct PermissionRow: View {
    let colors: OnboardingColors
    let icon: String
    let title: String
    let description: String
    let isGranted: Bool
    let actionTitle: String
    var isRequired: Bool = true
    let action: () -> Void

    @State private var isHovered = false

    // Neutral pending color - not alarming
    private var pendingColor: Color {
        colors.textSecondary
    }

    var body: some View {
        HStack(spacing: Spacing.md) {
            // Icon with color coding - green when granted, neutral when pending
            ZStack {
                Circle()
                    .fill(isGranted ? Color.green.opacity(0.15) : pendingColor.opacity(0.1))
                    .frame(width: 32, height: 32)

                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundColor(isGranted ? .green : pendingColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(colors.textPrimary)

                    // Badge - neutral styling for pending, don't use alarming red
                    if !isGranted {
                        Text(isRequired ? "Required" : "Optional")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundColor(isRequired ? colors.textSecondary : colors.textTertiary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .strokeBorder(isRequired ? colors.textSecondary.opacity(0.3) : colors.textTertiary.opacity(0.3), lineWidth: 1)
                            )
                    }
                }

                Text(description)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(colors.textTertiary)
            }

            Spacer()

            if isGranted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(.green)
            } else {
                // Outlined button style - looks more like an actionable button
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(isHovered ? .white : colors.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: CornerRadius.xs)
                                .fill(isHovered ? colors.accent : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CornerRadius.xs)
                                .strokeBorder(colors.accent, lineWidth: 1.5)
                        )
                }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
            }
        }
        .padding(Spacing.sm)
        .background(colors.surfaceCard)
        .cornerRadius(CornerRadius.sm)
        .frame(minHeight: 48)
    }
}

#Preview("Light") {
    PermissionsSetupView(onNext: {})
        .frame(width: 680, height: 520)
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    PermissionsSetupView(onNext: {})
        .frame(width: 680, height: 520)
        .preferredColorScheme(.dark)
}
