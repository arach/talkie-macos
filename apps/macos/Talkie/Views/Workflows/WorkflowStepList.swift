//
//  WorkflowStepList.swift
//  Talkie macOS
//

import SwiftUI
import Foundation
import TalkieKit

struct WorkflowStepList: View {
    let workflow: WorkflowDefinition

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(workflow.steps.enumerated()), id: \.element.id) { idx, step in
                WorkflowStepRow(index: idx, step: step, first: idx == 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 24)
    }
}

private struct WorkflowStepRow: View {
    let index: Int
    let step: WorkflowStep
    let first: Bool

    private var stepNumber: String {
        let number = index + 1
        return number < 10 ? "0\(number)" : "\(number)"
    }

    private var headline: String {
        step.outputKey.isEmpty ? step.type.displayName : step.outputKey
    }

    private var details: StepDetails { step.stepDetails }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !first { SectionRule(.row) }

            VStack(alignment: .leading, spacing: 10) {
                // Headline row: N° · name · kind · disabled?
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(stepNumber)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Ink.subtle)
                        .frame(width: 20, alignment: .leading)

                    Text(headline)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Ink.primary)

                    Text("·")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Ink.subtle)

                    Text(step.type.displayName.lowercased())
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Ink.muted)

                    if !step.isEnabled {
                        Text("disabled")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Ink.subtle)
                    }

                    Spacer()
                }

                // Config summary (provider · model · params)
                if let summary = details.summaryLine {
                    HStack(alignment: .top, spacing: 8) {
                        Spacer().frame(width: 20)
                        Text(summary)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Ink.muted)
                            .lineLimit(2)
                            .truncationMode(.tail)
                    }
                }

                // WHEN clause
                if let cond = step.condition {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Spacer().frame(width: 20)
                        Text("when")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Ink.subtle)
                        Text(cond.expression)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Ink.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                // IN bindings
                ForEach(Array(details.inputs.enumerated()), id: \.offset) { _, token in
                    WorkflowBindingLine(direction: "in", token: token, type: nil, note: nil)
                }

                // OUT binding
                if !step.outputKey.isEmpty {
                    WorkflowBindingLine(
                        direction: "out",
                        token: step.outputKey,
                        type: details.outputTypeTag,
                        note: nil
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }
}

private struct WorkflowBindingLine: View {
    let direction: String
    let token: String
    let type: String?
    let note: String?

    private var arrow: String { direction == "in" ? "←" : "→" }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Spacer().frame(width: 20)
            Text(direction)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Ink.subtle)
                .frame(width: 22, alignment: .leading)
            Text(arrow)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Ink.subtle)
            WorkflowTokenChip(text: token)
            if let type {
                WorkflowTypeTag(text: type)
            }
            if let note {
                Text("· \(note)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Ink.faint)
                    .lineLimit(1)
            }
            Spacer()
        }
    }
}

private struct WorkflowTokenChip: View {
    let text: String

    var body: some View {
        Text("{\(text)}")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Ink.muted)
    }
}

private struct WorkflowTypeTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 9, design: .monospaced))
            .foregroundStyle(Ink.subtle)
    }
}

// MARK: - Step detail extraction
//
// Pulls a one-line summary, template-input tokens, and an output
// type tag out of a WorkflowStep's config. This is enough for the
// step row to render with the same density as the studio donor
// without modelling per-kind detail panes yet.

private struct StepDetails {
    let summaryLine: String?
    let inputs: [String]
    let outputTypeTag: String
}

private extension WorkflowStep {
    var stepDetails: StepDetails {
        switch config {
        case .llm(let c):
            let provider = c.provider?.displayName ?? (c.autoRoute ? "auto" : "—")
            let model: String = {
                if let id = c.modelId, !id.isEmpty { return id }
                if let tier = c.costTier { return tier.displayName }
                return "auto"
            }()
            let summary = "\(provider) · \(model) · temp \(formatNum(c.temperature)) · max \(c.maxTokens)"
            var sources = [c.prompt]
            if let s = c.systemPrompt { sources.append(s) }
            return StepDetails(
                summaryLine: summary,
                inputs: templateTokens(from: sources),
                outputTypeTag: "TXT"
            )

        case .shell(let c):
            let exe = (c.executable as NSString).lastPathComponent
            let summary = "\(exe) · timeout \(c.timeout)s\(c.captureStderr ? " · +stderr" : "")"
            var sources = c.arguments
            if let s = c.stdin { sources.append(s) }
            if let p = c.promptTemplate { sources.append(p) }
            return StepDetails(
                summaryLine: summary,
                inputs: templateTokens(from: sources),
                outputTypeTag: "TXT"
            )

        case .transcribe(let c):
            let summary = "\(c.qualityTier.displayName) · \(c.primaryModel)"
            return StepDetails(
                summaryLine: summary,
                inputs: ["AUDIO"],
                outputTypeTag: "TXT"
            )

        case .speak(let c):
            let voice = c.voice ?? "default"
            let summary = "\(c.provider.displayName) · voice \(voice) · rate \(formatNum(Double(c.rate)))"
            return StepDetails(
                summaryLine: summary,
                inputs: templateTokens(from: [c.text]),
                outputTypeTag: "Audio"
            )

        case .trigger(let c):
            let head = c.phrases.first ?? ""
            let summary = "phrases [\(c.phrases.count)] · '\(head)' · \(c.searchLocation.displayName)"
            return StepDetails(
                summaryLine: summary,
                inputs: ["TRANSCRIPT"],
                outputTypeTag: "EVT"
            )

        case .intentExtract(let c):
            let summary = "input '\(c.inputKey)'"
            return StepDetails(
                summaryLine: summary,
                inputs: [c.inputKey],
                outputTypeTag: "JSON"
            )

        case .webhook(let c):
            let summary = "\(c.method.rawValue) \(c.url)"
            return StepDetails(
                summaryLine: summary,
                inputs: templateTokens(from: [c.url, c.bodyTemplate ?? ""]),
                outputTypeTag: "JSON"
            )

        case .conditional(let c):
            return StepDetails(
                summaryLine: "if \(c.condition)",
                inputs: templateTokens(from: [c.condition]),
                outputTypeTag: "BOOL"
            )

        case .transform(let c):
            return StepDetails(
                summaryLine: "transform · \(c.operation.rawValue)",
                inputs: templateTokens(from: Array(c.parameters.values)),
                outputTypeTag: "TXT"
            )

        default:
            return StepDetails(
                summaryLine: nil,
                inputs: [],
                outputTypeTag: defaultOutputTag(for: type)
            )
        }
    }
}

private func formatNum(_ value: Double) -> String {
    let style = FloatingPointFormatStyle<Double>.number
        .locale(Locale(identifier: "en_US_POSIX"))
        .grouping(.never)

    if value == value.rounded() {
        return value.formatted(style.precision(.fractionLength(0)))
    }

    return value.formatted(style.precision(.fractionLength(0...2)))
}

private func templateTokens(from sources: [String]) -> [String] {
    var seen = Set<String>()
    var ordered: [String] = []
    let pattern = try? NSRegularExpression(pattern: "\\{\\{\\s*([A-Za-z0-9_.]+)\\s*\\}\\}")
    for src in sources where !src.isEmpty {
        let range = NSRange(src.startIndex..., in: src)
        pattern?.enumerateMatches(in: src, range: range) { match, _, _ in
            guard let m = match,
                  let r = Range(m.range(at: 1), in: src) else { return }
            let token = String(src[r])
            if !seen.contains(token) {
                seen.insert(token)
                ordered.append(token)
            }
        }
    }
    return ordered
}

private func defaultOutputTag(for type: WorkflowStep.StepType) -> String {
    switch type {
    case .transcribe, .speak: return "TXT"
    case .clipboard, .saveFile, .createNote: return "TXT"
    case .webhook, .intentExtract, .conditional: return "JSON"
    case .notification, .iOSPush, .email, .appleNotes, .appleReminders, .appleCalendar: return "EVT"
    case .cloudUpload: return "URL"
    default: return "TXT"
    }
}
