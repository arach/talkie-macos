//
//  CloudProviderViews.swift
//  Talkie macOS
//
//  Extracted from ModelsContentView.swift
//

import SwiftUI
import TalkieKit

private let logger = Log(.ui)

// MARK: - Expandable Cloud Provider Card (Showcase Style)

struct ExpandableCloudProviderCard: View {
    let providerId: String  // "openai", "anthropic", "gemini", "groq"
    let name: String
    let tagline: String
    let isConfigured: Bool
    let isExpanded: Bool
    let onToggle: () -> Void
    let onConfigure: () -> Void  // Deep link to Settings

    private let settings = SettingsManager.shared
    @State private var isHovered = false

    /// Models from centralized LLMConfig.json
    private var models: [LLMConfig.ModelConfig] {
        LLMConfig.shared.config(for: providerId)?.models ?? []
    }

    /// Default model ID for this provider
    private var defaultModelId: String? {
        LLMConfig.shared.config(for: providerId)?.defaultModel
    }

    /// Provider metadata (taglines, URLs)
    private var metadata: CloudProviderMetadata.Info? {
        CloudProviderMetadata.info(for: providerId)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header row
            Button(action: onToggle) {
                HStack(spacing: 12) {
                    // Provider icon
                    RoundedRectangle(cornerRadius: CornerRadius.xs)
                        .fill(providerColor.opacity(0.2))
                        .frame(width: 32, height: 32)
                        .overlay(
                            Text(String(name.prefix(1)))
                                .font(Theme.current.typeRowTitle)
                                .foregroundColor(providerColor)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(name)
                            .font(Theme.current.typeRowTitle)
                            .foregroundColor(settings.midnightTextPrimary)
                        Text("\(models.count) models")
                            .font(Theme.current.typeCaption)
                            .foregroundColor(settings.midnightTextTertiary)
                    }
                    Spacer(minLength: 12)

                    if isConfigured {
                        Label("Configured", systemImage: "checkmark.circle.fill")
                            .font(Theme.current.typeCaption)
                            .foregroundStyle(Theme.current.foregroundSecondary)
                    }

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(settings.midnightTextTertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .buttonStyle(.expandableRow)

            // Expanded content - model showcase
            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    Divider()
                        .background(settings.midnightBorder)
                        .padding(.horizontal, 16)

                    // Model rows
                    ForEach(models, id: \.id) { model in
                        CloudModelRow(
                            model: model,
                            isDefault: model.id == defaultModelId,
                            isConfigured: isConfigured,
                            providerColor: providerColor
                        )
                    }

                    // Footer with links and configure button
                    HStack {
                        // Links from CloudProviderMetadata
                        if let docsURL = metadata?.docsURL {
                            Button(action: { NSWorkspace.shared.open(docsURL) }) {
                                HStack(spacing: 4) {
                                    Text("Docs")
                                        .font(Theme.current.typeCaption)
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 8))
                                }
                                .foregroundColor(settings.midnightTextTertiary)
                            }
                            .buttonStyle(.plain)
                        }

                        if let pricingURL = metadata?.pricingURL {
                            Button(action: { NSWorkspace.shared.open(pricingURL) }) {
                                HStack(spacing: 4) {
                                    Text("Pricing")
                                        .font(Theme.current.typeCaption)
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 8))
                                }
                                .foregroundColor(settings.midnightTextTertiary)
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer()

                        // Configure button
                        if !isConfigured {
                            Button(action: onConfigure) {
                                HStack(spacing: 4) {
                                    Image(systemName: "key")
                                        .font(.system(size: 9))
                                    Text("Configure")
                                        .font(Theme.current.typeTechnicalLabel)
                                }
                                .foregroundColor(settings.midnightTextSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(settings.midnightButtonPrimary)
                                .cornerRadius(CornerRadius.xs)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.sm)
                .fill(isHovered ? settings.midnightSurfaceHover : settings.midnightSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.sm)
                .stroke(
                    isExpanded ? settings.midnightBorderActive : (isHovered ? settings.midnightBorderActive : settings.midnightBorder),
                    lineWidth: 1
                )
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .fixedSize(horizontal: false, vertical: true)  // Don't stretch in grid rows
    }

    private var providerColor: Color { Theme.current.foregroundSecondary }

}

// MARK: - Cloud Model Row

struct CloudModelRow: View {
    let model: LLMConfig.ModelConfig
    let isDefault: Bool
    let isConfigured: Bool
    let providerColor: Color

    private let settings = SettingsManager.shared
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 0) {
            // Model name column - fixed width for table alignment
            HStack(spacing: 6) {
                Text(model.displayName)
                    .font(Theme.current.typeRowTitle)
                    .foregroundColor(settings.midnightTextPrimary)

                if isDefault {
                    Text("★")
                        .font(Theme.current.typeCaption)
                        .foregroundColor(providerColor)
                }
            }
            .frame(width: 140, alignment: .leading)

            // Description column - fills remaining space
            if let description = model.description {
                Text("·")
                    .foregroundColor(settings.midnightTextTertiary)
                    .padding(.trailing, 8)

                Text(description)
                    .font(Theme.current.typeCaption)
                    .foregroundColor(settings.midnightTextTertiary)
                    .lineLimit(1)
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(isHovered ? settings.midnightSurfaceElevated : Color.clear)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.1)) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Legacy Compact Cloud Provider Row (kept for reference)

struct CompactCloudProviderRow: View {
    let name: String
    let provider: String
    let description: String
    let contextSize: String
    let ttft: String
    let isConfigured: Bool
    let isRecommended: Bool
    let isExpanded: Bool
    @Binding var apiKeyBinding: String
    let onToggle: () -> Void
    let onSave: () -> Void

    private let settings = SettingsManager.shared

    var body: some View {
        EmptyView()  // Deprecated - use ExpandableCloudProviderCard instead
    }
}
