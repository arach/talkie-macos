//
//  ModelInstallView.swift
//  Talkie macOS
//
//  Speech model step — auto-provisions the recommended on-device model
//  (Parakeet v3) so setup carries zero decisions and zero credentials.
//  The full catalog lives in the Models section; this step just gets the
//  default downloading while the user finishes setup.
//

import SwiftUI
import TalkieKit

struct ModelInstallView: View {
    let onNext: () -> Void
    @Bindable private var manager = OnboardingManager.shared
    @Environment(\.colorScheme) private var colorScheme

    private var colors: OnboardingColors {
        OnboardingColors.forScheme(colorScheme)
    }

    var body: some View {
        OnboardingStepLayout(
            colors: colors,
            title: "Speech model",
            subtitle: "Setting up on-device transcription",
            illustration: {
                Image(systemName: "waveform")
                    .font(.system(size: 40, weight: .medium))
                    .foregroundColor(colors.accent)
                    .frame(width: 72, height: 72)
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.md)
                            .fill(colors.accent.opacity(0.15))
                    )
            },
            content: {
                VStack(spacing: Spacing.md) {
                    ModelProvisionCard(colors: colors)
                        .frame(width: 420)

                    Text("Everything runs on this Mac — no account, no key, no cloud.")
                        .font(.system(size: 10))
                        .foregroundColor(colors.textTertiary.opacity(0.8))
                }
            },
            cta: {
                VStack(spacing: Spacing.xs) {
                    HStack {
                        Spacer()
                        OnboardingCTAButton(
                            colors: colors,
                            title: "Continue",
                            icon: "arrow.right",
                            action: onNext
                        )
                    }

                    Text(manager.isDownloadingModel
                         ? "Download keeps going in the background"
                         : "Swap models anytime in the Models section")
                        .font(.system(size: 9))
                        .foregroundColor(colors.textTertiary.opacity(0.7))
                }
            }
        )
        .task {
            await manager.checkModelInstalled()
            if !manager.isModelDownloaded && !manager.isDownloadingModel {
                await manager.downloadModel()
            }
        }
    }
}

// MARK: - Provision Card

private struct ModelProvisionCard: View {
    let colors: OnboardingColors
    @Bindable private var manager = OnboardingManager.shared

    private var statusLine: String {
        if manager.isModelDownloaded {
            return "Ready"
        } else if manager.isDownloadingModel {
            return manager.downloadStatus.isEmpty
                ? "Downloading… \(Int(manager.downloadProgress * 100))%"
                : manager.downloadStatus
        } else if manager.errorMessage != nil {
            return "Couldn't start the download"
        }
        return "Preparing…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.md) {
                // Model mark
                ZStack {
                    RoundedRectangle(cornerRadius: CornerRadius.sm)
                        .fill(colors.accent.opacity(0.12))
                        .frame(width: 44, height: 44)
                    Image(systemName: "bird.fill")
                        .font(.system(size: 20))
                        .foregroundColor(colors.accent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Parakeet v3")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(colors.textPrimary)
                        Text("Recommended")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundColor(colors.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .strokeBorder(colors.accent.opacity(0.5), lineWidth: 1)
                            )
                    }

                    Text("250 MB · 25 languages · on-device")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(colors.textSecondary)
                }

                Spacer()

                // Status indicator
                if manager.isModelDownloaded {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundColor(SemanticColor.success)
                } else if manager.isDownloadingModel {
                    BrailleSpinner(size: 14)
                        .foregroundColor(colors.accent)
                }
            }

            // Progress track
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(colors.border.opacity(0.4))
                        .frame(height: 4)

                    RoundedRectangle(cornerRadius: 2)
                        .fill(manager.isModelDownloaded ? SemanticColor.success : colors.accent)
                        .frame(width: geo.size.width * (manager.isModelDownloaded ? 1 : CGFloat(manager.downloadProgress)),
                               height: 4)
                        .animation(.easeInOut(duration: 0.3), value: manager.downloadProgress)
                        .animation(.easeInOut(duration: 0.3), value: manager.isModelDownloaded)
                }
            }
            .frame(height: 4)

            // Status line + retry on failure
            HStack {
                Text(statusLine)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(manager.errorMessage != nil ? SemanticColor.error : colors.textTertiary)

                Spacer()

                if manager.errorMessage != nil && !manager.isDownloadingModel {
                    Button("Retry") {
                        Task { await manager.downloadModel() }
                    }
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(colors.accent)
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.sm)
                .fill(colors.surfaceCard)
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.sm)
                        .strokeBorder(colors.border, lineWidth: 1)
                )
        )
    }
}

#Preview("Light") {
    ModelInstallView(onNext: {})
        .frame(width: 680, height: 520)
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    ModelInstallView(onNext: {})
        .frame(width: 680, height: 520)
        .preferredColorScheme(.dark)
}
