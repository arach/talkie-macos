//
//  AccountSettings.swift
//  Talkie macOS
//
//  Account and authentication settings.
//

import SwiftUI
import TalkieKit

private let log = Log(.ui)

// MARK: - Account Settings View

struct AccountSettingsView: View {
    @State private var auth = AuthManager.shared
    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "person.circle",
                title: "Account",
                subtitle: "Sign in for AI Polish, priority support and beta features."
            )
        } content: {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                if !auth.isSignedIn && !auth.isLoading {
                    ConnectAccountButton {
                        Task {
                            do {
                                try await auth.signIn()
                            } catch AuthError.cancelled {
                                // The user cancelled sign-in.
                            } catch {
                                log.error("Sign in failed: \(error)")
                                auth.error = error.localizedDescription
                            }
                        }
                    }
                }

                if let error = auth.error, !auth.isLoading {
                    Text(error)
                        .font(Theme.current.typeCaption)
                        .foregroundStyle(SemanticColor.error)
                }

                // Sign in progress (if loading)
                if auth.isLoading {
                    signInProgressSection
                }

                // Account details (if signed in)
                if auth.isSignedIn {
                    accountDetails
                }
            }
        }
    }

    // MARK: - Account Details

    private var accountDetails: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            // User info
            if let user = auth.user {
                GlassCard {
                    HStack(spacing: Spacing.md) {
                        Circle()
                            .fill(Theme.current.accent.opacity(0.2))
                            .frame(width: 44, height: 44)
                            .overlay {
                                Text(avatarInitial)
                                    .font(Theme.current.typeSectionTitle)
                                    .foregroundColor(Theme.current.accent)
                            }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(user.email ?? "Signed In")
                                .font(Theme.current.typeRowTitle)
                                .foregroundColor(Theme.current.foreground)

                            Text(user.plan.rawValue.capitalized)
                                .font(Theme.current.typeCaption)
                                .foregroundColor(Theme.current.foregroundMuted)
                        }

                        Spacer()

                        SignOutButton {
                            auth.signOut()
                        }
                    }
                    .padding(Spacing.md)
                }
            }

            // Features
            GlassCard {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    Text("Your features")
                        .font(Theme.current.typeTechnicalLabel)
                        .foregroundColor(Theme.current.foregroundSecondary)

                    if let user = auth.user {
                        VStack(alignment: .leading, spacing: Spacing.sm) {
                            featureRow("AI Polish", enabled: user.features.contains(.aiPolish))
                            featureRow("Priority Support", enabled: user.features.contains(.prioritySupport))
                            featureRow("Beta Features", enabled: user.features.contains(.betaFeatures))
                        }

                    }
                }
                .padding(Spacing.md)
            }
        }
    }

    // MARK: - Sign In Progress

    private var signInProgressSection: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.sm) {
                    BrailleSpinner()
                        .font(Theme.current.typeBody)
                        .foregroundColor(Theme.current.accent)

                    Text("Signing in...")
                        .font(Theme.current.typeRowTitle)
                        .foregroundColor(Theme.current.foreground)
                }

                VStack(alignment: .leading, spacing: Spacing.sm) {
                    ForEach(auth.authSteps) { step in
                        authStepRow(step)
                    }
                }

                if let error = auth.error {
                    HStack(spacing: Spacing.xs) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(SemanticColor.error)
                        Text(error)
                            .font(Theme.current.typeCaption)
                            .foregroundColor(SemanticColor.error)
                    }
                    .padding(.top, Spacing.xs)
                }
            }
            .padding(Spacing.md)
        }
        .frame(maxWidth: 400)
    }

    private func authStepRow(_ step: AuthStep) -> some View {
        // Check if this is a browser/external action step
        let isBrowserStep = step.name.lowercased().contains("browser")

        return HStack(spacing: Spacing.sm) {
            Group {
                switch step.status {
                case .pending:
                    Image(systemName: "circle")
                        .foregroundColor(Theme.current.foregroundMuted)
                case .inProgress:
                    if isBrowserStep {
                        // External action - show arrow.up.forward instead of spinner
                        Image(systemName: "arrow.up.forward.circle.fill")
                            .foregroundColor(Theme.current.accent)
                    } else {
                        BrailleSpinner(speed: 0.06)
                            .font(.system(size: 10))
                            .foregroundColor(Theme.current.accent)
                    }
                case .completed:
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(SemanticColor.positive)
                case .failed:
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(SemanticColor.error)
                }
            }
            .font(.system(size: 12))
            .frame(width: 16)

            Text(step.name)
                .font(Theme.current.typeCaption)
                .foregroundColor(step.status == .pending ? Theme.current.foregroundMuted : Theme.current.foregroundSecondary)

            Spacer()

            if let detail = step.detail {
                Text(detail)
                    .font(Theme.current.typeCaption)
                    .foregroundColor(isBrowserStep && step.status == .inProgress ? Theme.current.accent : Theme.current.foregroundMuted)
            }
        }
    }

    // MARK: - Helper Views

    private func featureRow(_ name: String, enabled: Bool) -> some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                .foregroundColor(enabled ? SemanticColor.positive : Theme.current.foregroundMuted)
                .font(.system(size: 14))

            Text(name)
                .font(Theme.current.typeCaption)
                .foregroundColor(enabled ? Theme.current.foreground : Theme.current.foregroundMuted)
        }
    }

    private var avatarInitial: String {
        guard let email = auth.user?.email, let first = email.first else { return "?" }
        return String(first).uppercased()
    }
}

// MARK: - Interactive Buttons with Hover States

/// Connect account button with clear hover feedback
private struct ConnectAccountButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text("Connect Talkie Account")
                .font(Theme.current.typeRowTitle)
                .foregroundStyle(Theme.current.foreground)
                .padding(.horizontal, Spacing.md)
                .padding(.vertical, 5)
                .background(isHovered ? Theme.current.surface2 : Color.clear, in: .rect(cornerRadius: CornerRadius.xs))
                .overlay(
                    RoundedRectangle(cornerRadius: CornerRadius.xs)
                        .strokeBorder(Theme.current.divider, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }
}

/// Sign out button with clear hover feedback
private struct SignOutButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text("Sign Out")
                .font(Theme.current.typeCaption)
                .foregroundColor(isHovered ? Theme.current.foreground : Theme.current.foregroundMuted)
                .padding(.horizontal, Spacing.sm)
                .padding(.vertical, Spacing.xs)
                .background(isHovered ? Theme.current.backgroundTertiary.opacity(0.8) : Theme.current.backgroundTertiary.opacity(0.5))
                .cornerRadius(CornerRadius.xs)
                .overlay {
                    RoundedRectangle(cornerRadius: CornerRadius.xs)
                        .stroke(isHovered ? Theme.current.border : Color.clear, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Preview

#Preview {
    AccountSettingsView()
        .frame(width: 600, height: 700)
        .environment(SettingsManager.shared)
}
