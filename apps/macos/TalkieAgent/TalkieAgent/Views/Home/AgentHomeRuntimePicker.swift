//
//  AgentHomeRuntimePicker.swift
//  TalkieAgent
//
//  The Agent Home composer's runtime catalog, in the shape HudsonUI's
//  `HudRuntimePicker` takes: a harness rail from the live roster, Auto + the
//  curated models per harness beside it, and the effort ladder as the footer.
//  The panel itself — chip, scrim, grow-out-of-the-chip presenter — is
//  Hudson's; this file only says what Talkie can run.
//
//  Selection is three strings persisted by the host (empty = auto/default);
//  the wire format is AgentChannel.executorRuntimeId / executorModelId /
//  executorEffort, which the node runtime already resolves. Hudson's
//  `HudRuntimeSelection` carries the same three strings, so the bridge is a
//  binding, not a translation.
//

import SwiftUI
import HudsonUI
import TalkieKit

// MARK: - Catalog

struct AgentRuntimeModelChoice: Identifiable, Equatable {
    /// Wire id passed to the harness; empty string means "Auto" (the
    /// harness picks its own default).
    let value: String
    let label: String
    let detail: String?

    var id: String { value }
}

struct AgentRuntimeEffortChoice: Identifiable, Equatable {
    let value: String
    let label: String
    let detail: String

    var id: String { value }
}

/// Curated model choices per harness. Mirrors the Scout session catalog —
/// the runtime accepts any id, so these are conveniences, not limits.
enum AgentRuntimeCatalog {
    static let autoChoice = AgentRuntimeModelChoice(
        value: "",
        label: "Auto",
        detail: "Harness default"
    )

    static let efforts: [AgentRuntimeEffortChoice] = [
        .init(value: "low", label: "Low", detail: "Quick pass"),
        .init(value: "medium", label: "Medium", detail: "Default"),
        .init(value: "high", label: "High", detail: "Deeper pass"),
        .init(value: "xhigh", label: "XHigh", detail: "Highest supported"),
    ]

    static func models(forAdapter adapterType: String?) -> [AgentRuntimeModelChoice] {
        switch normalizedAdapter(adapterType) {
        case "claude-code":
            return [
                .init(value: "fable", label: "Fable", detail: "Alias"),
                .init(value: "opus", label: "Opus", detail: "Alias"),
                .init(value: "claude-opus-5", label: "Opus 5", detail: "Pinned"),
                .init(value: "sonnet", label: "Sonnet", detail: "Alias"),
                .init(value: "claude-sonnet-4-6", label: "Sonnet 4.6", detail: "Pinned"),
                .init(value: "haiku", label: "Haiku", detail: "Alias"),
                .init(value: "claude-haiku-4-5", label: "Haiku 4.5", detail: "Pinned"),
            ]
        case "codex":
            return [
                .init(value: "gpt-5.6-sol", label: "GPT-5.6 Sol", detail: "Frontier"),
                .init(value: "gpt-5.6-terra", label: "GPT-5.6 Terra", detail: "Frontier"),
                .init(value: "gpt-5.6-luna", label: "GPT-5.6 Luna", detail: "Efficient"),
                .init(value: "gpt-5.5", label: "GPT-5.5", detail: nil),
                .init(value: "gpt-5.5-mini", label: "GPT-5.5 mini", detail: "Fast"),
            ]
        default:
            return []
        }
    }

    static func isValidModel(_ value: String, forAdapter adapterType: String?) -> Bool {
        value.isEmpty || models(forAdapter: adapterType).contains { $0.value == value }
    }

    /// Same aliasing the node runtime applies (normalizeAdapterType).
    private static func normalizedAdapter(_ value: String?) -> String? {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "codex", "openai", "gpt":
            return "codex"
        case "claude", "claude-code", "anthropic":
            return "claude-code"
        case "opencode", "open-code":
            return "opencode"
        case "pi", "pisdk":
            return "pi"
        case "echo":
            return "echo"
        default:
            return value
        }
    }
}

// MARK: - Harness choices

struct AgentHomeHarnessChoice: Identifiable, Equatable {
    let id: String
    let name: String
    let adapterType: String
    let isAvailable: Bool
    let isPreferred: Bool
}

/// Harness rows for the rail. The live roster when the runtime answers;
/// the known adapter set (dimmed) when it is offline, so a selection can
/// still be staged.
func agentHomeHarnessChoices(from agents: [AgentRuntimeAgentSnapshot]) -> [AgentHomeHarnessChoice] {
    if agents.isEmpty {
        return [
            .init(id: "codex", name: "Codex", adapterType: "codex", isAvailable: false, isPreferred: false),
            .init(id: "claude-code", name: "Claude Code", adapterType: "claude-code", isAvailable: false, isPreferred: false),
            .init(id: "opencode", name: "OpenCode", adapterType: "opencode", isAvailable: false, isPreferred: false),
            .init(id: "pi", name: "Pi", adapterType: "pi", isAvailable: false, isPreferred: false),
            .init(id: "echo", name: "Echo", adapterType: "echo", isAvailable: false, isPreferred: false),
        ]
    }
    return agents.map {
        AgentHomeHarnessChoice(
            id: $0.id,
            name: $0.name,
            adapterType: $0.adapterType,
            isAvailable: $0.isAvailable,
            isPreferred: $0.isPreferred ?? false
        )
    }
}

/// The harness the composer is pointed at: explicit selection, else the
/// runtime's preferred agent, else the first row.
func agentHomeActiveHarness(
    in choices: [AgentHomeHarnessChoice],
    selectedId: String?
) -> AgentHomeHarnessChoice? {
    if let selectedId, let match = choices.first(where: { $0.id == selectedId }) {
        return match
    }
    return choices.first(where: { $0.isPreferred }) ?? choices.first
}

// MARK: - Hudson catalog bridge

/// Scout's rail glyphs for the harnesses Talkie also knows, so the two apps
/// read the same monogram grammar; anything else takes its initial.
private func agentHomeRuntimeMonogram(adapterType: String) -> String? {
    switch adapterType {
    case "claude-code": return "✳"
    case "codex": return "◈"
    default: return nil
    }
}

/// The wire id for "harness default" — an empty model or effort string is
/// dropped from the invocation so the runtime picks its own.
let agentHomeRuntimeAutoId = ""

/// Harness rail + model lists for `HudRuntimePicker`. The live roster when the
/// runtime answers; the known adapter set (dimmed, still pickable) when it is
/// offline, so a selection can be staged. Every harness leads with Auto as its
/// default, which is what an empty stored model id already means.
func agentHomeRuntimeHarnesses(from agents: [AgentRuntimeAgentSnapshot]) -> [HudRuntimeHarness] {
    agentHomeHarnessChoices(from: agents).map { choice in
        let auto = HudRuntimeModel(
            id: agentHomeRuntimeAutoId,
            label: AgentRuntimeCatalog.autoChoice.label,
            sublabel: "default",
            isDefault: true
        )
        let curated = AgentRuntimeCatalog.models(forAdapter: choice.adapterType).map { model in
            HudRuntimeModel(id: model.value, label: model.label, sublabel: model.detail?.lowercased() ?? "")
        }
        return HudRuntimeHarness(
            id: choice.id,
            label: choice.name,
            monogram: agentHomeRuntimeMonogram(adapterType: choice.adapterType),
            models: [auto] + curated,
            isAvailable: choice.isAvailable
        )
    }
}

/// Auto (harness default) plus the curated ladder. Medium is the rung a pick
/// falls back to, matching the stored default.
let agentHomeRuntimeEfforts: [HudRuntimeEffort] =
    [HudRuntimeEffort(id: agentHomeRuntimeAutoId, label: "Auto")]
    + AgentRuntimeCatalog.efforts.map { effort in
        HudRuntimeEffort(id: effort.value, label: effort.label, isDefault: effort.value == "medium")
    }
