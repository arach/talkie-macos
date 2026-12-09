//
//  WorkflowStepPanel.swift
//  Talkie macOS
//
//  Cream-phosphor "instrument bay" rendering of a workflow step. Each
//  step type gets its own per-type body. LLM is the hero — rendered as
//  a dark bichromatic panel embedded in the cream desk, mirroring the
//  homepage's Agent Handoff panel. The other types stay on cream with
//  channel-tag chrome and graticule backing.
//
//  Read presentation for WorkflowStepCard and WorkflowStepEditor.
//

import SwiftUI
import TalkieKit
import WFKit

// MARK: - Scope display font helper

/// Cormorant Garamond display font, with serif fallback. Sparse use
/// inside step cards — only the LLM hero's amber phosphor stat readout
/// reaches for it. Editor cards stay primarily monospaced chrome.
private enum StepFont {
    private static let regularCandidates = [
        "CormorantGaramond-Regular",
        "Cormorant Garamond",
        "CormorantGaramond",
    ]
    private static let mediumCandidates = [
        "CormorantGaramond-Medium",
        "Cormorant Garamond Medium",
    ]

    static func display(size: CGFloat, medium: Bool = false) -> Font {
        TypeScale.display(size: size, weight: medium ? .medium : .regular)
    }
}

// MARK: - Public card

struct WorkflowStepPanel: View {
    let step: WorkflowStep
    let stepNumber: Int
    /// Total steps in the workflow. Used to render the per-step
    /// pipeline strip (S1 → S2 → S3). Defaults to 0, in which case the
    /// strip is hidden.
    let totalSteps: Int

    init(step: WorkflowStep, stepNumber: Int, totalSteps: Int = 0) {
        self.step = step
        self.stepNumber = stepNumber
        self.totalSteps = totalSteps
    }

    /// LLM is the hero — the only step rendered as a dark bichromatic
    /// instrument bay. Everything else stays on cream with subtler
    /// instrument chrome.
    private var isHero: Bool {
        if case .llm = step.config { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if totalSteps > 1 {
                pipelineStrip
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
            }

            headerStrip
                .padding(.horizontal, 14)
                .padding(.top, totalSteps > 1 ? 8 : 12)
                .padding(.bottom, 10)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Stroke.faint).frame(height: 1)
                }

            // Body
            Group {
                if isHero, case .llm(let cfg) = step.config {
                    LLMHeroBody(config: cfg, stepNumber: stepNumber)
                } else {
                    creamBody
                        .padding(14)
                }
            }

            footerStrip
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .overlay(alignment: .top) {
                    Rectangle().fill(Stroke.faint).frame(height: 1)
                }
        }
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Surface.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Stroke.normal, lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            if !step.isEnabled {
                Rectangle()
                    .fill(Ink.subtle.opacity(0.5))
                    .frame(width: 2)
            } else if isHero {
                Rectangle()
                    .fill(Accent.solid)
                    .frame(width: 2)
            }
        }
        .opacity(step.isEnabled ? 1.0 : 0.7)
    }

    // MARK: - Pipeline strip

    private var pipelineStrip: some View {
        HStack(spacing: 6) {
            ForEach(1...max(totalSteps, 1), id: \.self) { idx in
                pipelineToken(for: idx)
                if idx < totalSteps {
                    Rectangle()
                        .fill(idx < stepNumber ? Accent.solid.opacity(0.55) : Stroke.faint)
                        .frame(width: 10, height: 1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func pipelineToken(for idx: Int) -> some View {
        let active = idx == stepNumber
        return Text(String(format: "S%d", idx))
            .font(TypeScale.chrome)
            .foregroundStyle(active ? Accent.solid : Ink.subtle)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 2)
                    .fill(active ? Accent.wash : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(active ? Accent.solid.opacity(0.45) : Stroke.subtle, lineWidth: 0.5)
            )
    }

    // MARK: - Header

    private var headerStrip: some View {
        HStack(spacing: 10) {
            ChannelLabel(String(format: "S%02d", stepNumber),
                         color: isHero ? Accent.solid : Ink.faint,
                         strokeColor: isHero ? Accent.solid.opacity(0.4) : Stroke.normal)

            Image(systemName: step.type.icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isHero ? Accent.solid : Ink.muted)

            VStack(alignment: .leading, spacing: 1) {
                Text(step.type.displayName)
                    .font(TypeScale.eyebrow)
                    .foregroundStyle(Ink.primary)
                Text(step.type.description)
                    .font(TypeScale.chrome)
                    .foregroundStyle(Ink.faint)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if !step.isEnabled {
                    statusPin("Disabled", color: Ink.subtle)
                } else if isHero {
                    statusPin("Live", color: Accent.solid, dot: true)
                }
                statusPin(step.type.category.rawValue, color: Ink.subtle)
            }
        }
    }

    private func statusPin(_ text: String, color: Color, dot: Bool = false) -> some View {
        HStack(spacing: 4) {
            if dot {
                PhosphorDot(color: color, size: 5)
            }
            Text(text)
                .font(TypeScale.chrome)
                .foregroundStyle(color)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .overlay(
            RoundedRectangle(cornerRadius: 2)
                .stroke(color.opacity(0.35), lineWidth: 0.5)
        )
    }

    // MARK: - Cream body (everything except LLM)

    @ViewBuilder
    private var creamBody: some View {
        ZStack(alignment: .topLeading) {
            GraticuleBackground(pitch: 22, color: Accent.faint, opacity: 0.35)
                .allowsHitTesting(false)

            switch step.config {
            case .shell(let cfg):
                ShellScopeBody(config: cfg)
            case .webhook(let cfg):
                WebhookScopeBody(config: cfg)
            case .email(let cfg):
                EmailScopeBody(config: cfg)
            case .notification(let cfg):
                NotificationScopeBody(config: cfg)
            case .iOSPush(let cfg):
                iOSPushScopeBody(config: cfg)
            case .clipboard(let cfg):
                ClipboardScopeBody(config: cfg)
            case .saveFile(let cfg):
                SaveFileScopeBody(config: cfg)
            case .createNote(let cfg):
                VStack(alignment: .leading, spacing: 6) {
                    Text(cfg.title ?? "Talkie note").font(TypeScale.eyebrow)
                    Text(cfg.content).font(TypeScale.chrome).foregroundStyle(Ink.subtle).lineLimit(3)
                }
            case .conditional(let cfg):
                ConditionalScopeBody(config: cfg)
            case .transform(let cfg):
                TransformScopeBody(config: cfg)
            case .transcribe(let cfg):
                TranscribeScopeBody(config: cfg)
            case .speak(let cfg):
                SpeakScopeBody(config: cfg)
            case .cloudUpload(let cfg):
                CloudUploadScopeBody(config: cfg)
            case .trigger(let cfg):
                TriggerScopeBody(config: cfg)
            case .intentExtract(let cfg):
                IntentExtractScopeBody(config: cfg)
            case .executeWorkflows(let cfg):
                ExecuteWorkflowsScopeBody(config: cfg)
            case .appleReminders(let cfg):
                AppleRemindersScopeBody(config: cfg)
            case .appleNotes:
                UnavailableScopeBody(message: "Apple Notes removed — replace this step.")
            case .appleCalendar:
                UnavailableScopeBody(message: "Calendar removed — replace this step.")
            case .llm:
                // Should not occur — hero path handles LLM.
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
    }

    // MARK: - Footer

    private var footerStrip: some View {
        HStack(spacing: 12) {
            footerKV("OUT", step.outputKey.isEmpty ? "—" : "{{\(step.outputKey)}}")
            if let condition = step.condition, !condition.expression.isEmpty {
                Rectangle().fill(Stroke.faint).frame(width: 1, height: 10)
                footerKV("IF", condition.expression)
            }
            Spacer(minLength: 0)
            Text(String(format: "TRIG · S%02d / %@", stepNumber, step.type.rawValue))
                .font(TypeScale.chrome)
                .foregroundStyle(Ink.subtle)
        }
    }

    private func footerKV(_ key: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(TypeScale.chrome)
                .foregroundStyle(Ink.subtle)
            Text(value)
                .font(TypeScale.chrome)
                .foregroundStyle(Ink.faint)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - LLM Hero (dark instrument bay)

private struct LLMHeroBody: View {
    let config: LLMStepConfig
    let stepNumber: Int

    private var providerName: String {
        config.provider?.displayName ?? "Auto route"
    }

    private var modelName: String {
        config.selectedModel?.name ?? config.modelId ?? "auto"
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(DarkPanel.bg)
            GraticuleBackground(pitch: 22, color: DarkPanel.traceFaint, opacity: 0.55)
                .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 0) {
                bayHeader

                HStack(alignment: .top, spacing: 0) {
                    statTile(value: providerName, label: "Provider", isText: true)
                    tileDivider
                    statTile(value: modelName, label: "Model", isText: true)
                    tileDivider
                    statTile(value: String(format: "%.1f", config.temperature), label: "Temp", isText: false)
                    tileDivider
                    statTile(value: "\(config.maxTokens)", label: "Max tok", isText: false)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Rectangle().fill(DarkPanel.Edge.faint).frame(height: 1)

                promptBlock
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                if let sys = config.systemPrompt, !sys.isEmpty {
                    Rectangle().fill(DarkPanel.Edge.faint).frame(height: 1)
                    systemBlock(sys)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
            }
        }
    }

    private var bayHeader: some View {
        HStack(spacing: 8) {
            PhosphorDot(color: DarkPanel.trace, size: 5)
            Text(String(format: "Running · S%02d / Talkie.LLM", stepNumber))
                .font(TypeScale.chrome)
                .foregroundStyle(DarkPanel.inkFaint)
            Spacer()
            Text(config.isAutoRouted ? "Auto route · cheapest available" : "Locked provider · direct path")
                .font(TypeScale.chrome)
                .foregroundStyle(DarkPanel.inkSubtle)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DarkPanel.Edge.faint).frame(height: 1)
        }
    }

    private var tileDivider: some View {
        Rectangle()
            .fill(DarkPanel.Edge.faint)
            .frame(width: 1)
            .padding(.vertical, 6)
    }

    private func statTile(value: String, label: String, isText: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if isText {
                    Text(value.isEmpty ? "—" : value)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(DarkPanel.trace)
                        .shadow(color: DarkPanel.traceGlow, radius: 3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(value)
                        .font(StepFont.display(size: 24, medium: true))
                        .foregroundStyle(DarkPanel.trace)
                        .shadow(color: DarkPanel.traceGlow, radius: 4)
                }
            }
            Text(label)
                .font(TypeScale.chrome)
                .foregroundStyle(DarkPanel.inkFaint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
    }

    private var promptBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("· Prompt")
                    .font(TypeScale.eyebrow)
                    .foregroundStyle(DarkPanel.trace)
                    .shadow(color: DarkPanel.traceGlow, radius: 3)
                Spacer()
                Text("CH-01 input")
                    .font(TypeScale.chrome)
                    .foregroundStyle(DarkPanel.inkSubtle)
            }
            Text(config.prompt.isEmpty ? "(no prompt set)" : config.prompt)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(config.prompt.isEmpty ? DarkPanel.inkSubtle : DarkPanel.inkDim)
                .lineLimit(4)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func systemBlock(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("· System")
                .font(TypeScale.eyebrow)
                .foregroundStyle(DarkPanel.traceDim)
            Text(text)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(DarkPanel.inkMuted)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Shared cream-body primitives

/// Two-column key/value row, monospaced. The workhorse layout for
/// most step bodies.
private struct StepRow: View {
    let label: String
    let value: String
    var mono: Bool = true
    var emphasis: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(TypeScale.channel)
                .foregroundStyle(Ink.faint)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(mono ? .system(size: 11, design: .monospaced) : .system(size: 11))
                .foregroundStyle(emphasis ? Ink.primary : Ink.dim)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Inline pill — like DetailBadge but on the Scope vocabulary.
private struct StepPill: View {
    let text: String
    var amber: Bool = false

    var body: some View {
        Text(text)
            .font(TypeScale.channel)
            .foregroundStyle(amber ? Accent.solid : Ink.faint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(amber ? Accent.wash : Color.clear)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(amber ? Accent.solid.opacity(0.4) : Stroke.faint, lineWidth: 0.5)
            )
    }
}

/// Lined "instrument readout" surrounding a primary chunk of text
/// (a command, URL, content template, etc.).
private struct StepReadout: View {
    let text: String
    var placeholder: String = "(empty)"

    var body: some View {
        Text(text.isEmpty ? placeholder : text)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(text.isEmpty ? Ink.subtle : Ink.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(Surface.canvas)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(Stroke.faint, lineWidth: 0.5)
            )
            .lineLimit(3)
    }
}

// MARK: - Per-type cream bodies

private struct ShellScopeBody: View {
    let config: ShellStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StepPill(text: "CLI", amber: true)
                StepPill(text: "\(config.timeout)s")
                if config.stdin != nil {
                    StepPill(text: "Stdin")
                }
                if !config.environment.isEmpty {
                    StepPill(text: "ENV · \(config.environment.count)")
                }
                Spacer(minLength: 0)
            }

            StepReadout(text: "$ \(config.executable) \(config.arguments.joined(separator: " "))")

            if let cwd = config.workingDirectory, !cwd.isEmpty {
                StepRow(label: "CWD", value: cwd)
            }

            let validation = config.validate()
            if !validation.valid {
                HStack(spacing: 6) {
                    PhosphorDot(color: Accent.solid, size: 5)
                    Text(validation.errors.first ?? "Validation failed")
                        .font(TypeScale.channel)
                        .foregroundStyle(Accent.solid)
                }
            }
        }
    }
}

private struct WebhookScopeBody: View {
    let config: WebhookStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StepPill(text: config.method.rawValue, amber: true)
                if config.includeTranscript { StepPill(text: "Transcript") }
                if config.includeMetadata { StepPill(text: "Meta") }
                if config.auth != nil { StepPill(text: "Auth") }
                Spacer(minLength: 0)
            }
            StepReadout(text: config.url, placeholder: "(no endpoint)")
            if !config.headers.isEmpty {
                StepRow(label: "Headers", value: config.headers.keys.sorted().joined(separator: ", "))
            }
        }
    }
}

private struct EmailScopeBody: View {
    let config: EmailStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if config.isHTML { StepPill(text: "HTML", amber: true) } else { StepPill(text: "Plain") }
                Spacer(minLength: 0)
            }
            StepRow(label: "TO", value: config.to.isEmpty ? "—" : config.to, emphasis: true)
            if let cc = config.cc, !cc.isEmpty { StepRow(label: "CC", value: cc) }
            if let bcc = config.bcc, !bcc.isEmpty { StepRow(label: "BCC", value: bcc) }
            StepRow(label: "Subject", value: config.subject.isEmpty ? "—" : config.subject)
            if !config.body.isEmpty {
                Text(config.body)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Ink.muted)
                    .lineLimit(2)
                    .padding(.top, 2)
            }
        }
    }
}

private struct NotificationScopeBody: View {
    let config: NotificationStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if config.sound { StepPill(text: "Sound", amber: true) } else { StepPill(text: "Silent") }
                if config.actionLabel != nil { StepPill(text: "Action") }
                Spacer(minLength: 0)
            }
            StepRow(label: "Title", value: config.title.isEmpty ? "—" : config.title, emphasis: true)
            if !config.body.isEmpty {
                StepRow(label: "Body", value: config.body)
            }
        }
    }
}

private struct iOSPushScopeBody: View {
    let config: iOSPushStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                StepPill(text: "iOS", amber: true)
                if config.sound { StepPill(text: "Sound") }
                if config.includeOutput { StepPill(text: "Payload") }
                Spacer(minLength: 0)
            }
            StepRow(label: "Title", value: config.title.isEmpty ? "—" : config.title, emphasis: true)
            if !config.body.isEmpty {
                StepRow(label: "Body", value: config.body)
            }
        }
    }
}

private struct ClipboardScopeBody: View {
    let config: ClipboardStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                StepPill(text: "Pasteboard", amber: true)
                Spacer(minLength: 0)
            }
            StepReadout(text: config.content)
        }
    }
}

private struct SaveFileScopeBody: View {
    let config: SaveFileStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                StepPill(text: "Disk", amber: true)
                if config.appendIfExists { StepPill(text: "Append") } else { StepPill(text: "Overwrite") }
                Spacer(minLength: 0)
            }
            StepRow(label: "File", value: config.filename, emphasis: true)
            if let dir = config.directory, !dir.isEmpty {
                StepRow(label: "DIR", value: dir)
            }
            if !config.content.isEmpty {
                StepReadout(text: config.content)
            }
        }
    }
}

private struct ConditionalScopeBody: View {
    let config: ConditionalStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StepPill(text: "Branch", amber: true)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("IF")
                        .font(TypeScale.eyebrow)
                        .foregroundStyle(Accent.solid)
                    Text(config.condition.isEmpty ? "(no condition)" : config.condition)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(config.condition.isEmpty ? Ink.subtle : Ink.primary)
                        .lineLimit(2)
                }
            }
            HStack(spacing: 14) {
                branchTile(label: "THEN", count: config.thenSteps.count)
                SignalPath(color: Accent.solid, width: 22)
                branchTile(label: "ELSE", count: config.elseSteps.count)
                Spacer(minLength: 0)
            }
        }
    }

    private func branchTile(label: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(TypeScale.channel)
                .foregroundStyle(Ink.faint)
            Text("\(count)")
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(Ink.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .overlay(
            RoundedRectangle(cornerRadius: 2)
                .stroke(Stroke.normal, lineWidth: 0.5)
        )
    }
}

private struct TransformScopeBody: View {
    let config: TransformStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                StepPill(text: config.operation.rawValue, amber: true)
                if !config.parameters.isEmpty {
                    StepPill(text: "Param · \(config.parameters.count)")
                }
                Spacer(minLength: 0)
            }
            Text(config.operation.description)
                .font(.system(size: 11))
                .foregroundStyle(Ink.muted)
            if !config.parameters.isEmpty {
                StepRow(label: "Params",
                         value: config.parameters.keys.sorted().joined(separator: ", "))
            }
        }
    }
}

private struct TranscribeScopeBody: View {
    let config: TranscribeStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StepPill(text: config.qualityTier.displayName, amber: true)
                StepPill(text: config.qualityTier == .fast ? "APPLE" : "ENGINE")
                if config.overwriteExisting { StepPill(text: "Overwrite") }
                if config.saveAsVersion { StepPill(text: "Versioned") }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Image(systemName: config.qualityTier.icon)
                    .font(.system(size: 14))
                    .foregroundStyle(Accent.solid)
                VStack(alignment: .leading, spacing: 2) {
                    Text(config.qualityTier.description)
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.dim)
                    Text("Primary · \(config.primaryModel)")
                        .font(TypeScale.chrome)
                        .foregroundStyle(Ink.faint)
                }
            }
            if let fallback = config.effectiveFallbackModel {
                StepRow(label: "Fallback", value: fallback)
            }
        }
    }
}

private struct SpeakScopeBody: View {
    let config: SpeakStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StepPill(text: config.provider.displayName, amber: true)
                if config.playImmediately { StepPill(text: "Play now") }
                if config.saveToFile { StepPill(text: "Save") }
                if config.useCache { StepPill(text: "Cache") }
                Spacer(minLength: 0)
            }
            HStack(spacing: 14) {
                statColumn(label: "Rate", value: String(format: "%.2f", config.rate))
                statColumn(label: "Pitch", value: String(format: "%.2f", config.pitch))
                if let voice = config.voice, !voice.isEmpty {
                    statColumn(label: "Voice", value: voice)
                }
                Spacer(minLength: 0)
            }
            StepReadout(text: config.text)
        }
    }

    private func statColumn(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(Ink.primary)
            Text(label)
                .font(TypeScale.chrome)
                .foregroundStyle(Ink.faint)
        }
    }
}

private struct CloudUploadScopeBody: View {
    let config: CloudUploadStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StepPill(text: config.provider.displayName, amber: true)
                StepPill(text: config.contentType)
                if config.credentialId != nil { StepPill(text: "Cred · OK") }
                Spacer(minLength: 0)
            }
            StepRow(label: "Bucket", value: config.bucket.isEmpty ? "—" : config.bucket, emphasis: true)
            if let region = config.region, !region.isEmpty {
                StepRow(label: "Region", value: region)
            }
            if let endpoint = config.endpoint, !endpoint.isEmpty {
                StepRow(label: "Endpoint", value: endpoint)
            }
            StepReadout(text: config.pathTemplate)
        }
    }
}

private struct TriggerScopeBody: View {
    let config: TriggerStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StepPill(text: "Trigger", amber: true)
                StepPill(text: config.searchLocation.rawValue)
                if config.caseSensitive { StepPill(text: "CASE") }
                if config.stopIfNoMatch { StepPill(text: "Gate") }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("· Phrases")
                    .font(TypeScale.eyebrow)
                    .foregroundStyle(Accent.solid)
                if config.phrases.isEmpty {
                    Text("(none)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Ink.subtle)
                } else {
                    FlowingPhrases(phrases: config.phrases)
                }
            }
            StepRow(label: "Window", value: "\(config.contextWindowSize) words")
        }
    }
}

private struct FlowingPhrases: View {
    let phrases: [String]

    var body: some View {
        // Lightweight wrapping — VStack of HStacks chunked at 3 per row.
        let chunks = phrases.chunked(into: 3)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(chunks.enumerated()), id: \.offset) { _, chunk in
                HStack(spacing: 6) {
                    ForEach(chunk, id: \.self) { phrase in
                        Text("\u{201C}\(phrase)\u{201D}")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Ink.primary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Accent.wash)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2)
                                    .stroke(Accent.solid.opacity(0.3), lineWidth: 0.5)
                            )
                    }
                }
            }
        }
    }
}

private struct IntentExtractScopeBody: View {
    let config: IntentExtractStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StepPill(text: config.extractionMethod.rawValue, amber: true)
                StepPill(text: String(format: "Conf ≥ %.0f%%", config.confidenceThreshold * 100))
                Spacer(minLength: 0)
            }
            StepRow(label: "Input", value: config.inputKey)
            HStack(spacing: 6) {
                Text("\(config.recognizedIntents.filter { $0.isEnabled }.count)")
                    .font(.system(size: 18, weight: .medium, design: .monospaced))
                    .foregroundStyle(Ink.primary)
                Text("ACTIVE INTENT\(config.recognizedIntents.filter { $0.isEnabled }.count == 1 ? "" : "S")")
                    .font(TypeScale.channel)
                    .foregroundStyle(Ink.faint)
                Spacer(minLength: 0)
            }
        }
    }
}

private struct ExecuteWorkflowsScopeBody: View {
    let config: ExecuteWorkflowsStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StepPill(text: config.parallel ? "Parallel" : "Sequential", amber: true)
                if config.stopOnError { StepPill(text: "Stop on err") }
                Spacer(minLength: 0)
            }
            StepRow(label: "Intents", value: config.intentsKey)
            HStack(spacing: 8) {
                SignalPath(color: Accent.solid, width: 32)
                Text("Fan-out")
                    .font(TypeScale.channel)
                    .foregroundStyle(Ink.faint)
            }
        }
    }
}

private struct AppleRemindersScopeBody: View {
    let config: AppleRemindersStepConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                StepPill(text: "Reminders", amber: true)
                if config.priority != .none { StepPill(text: "P · \(config.priority.displayName)") }
                if config.dueDate != nil { StepPill(text: "DUE") }
                Spacer(minLength: 0)
            }
            if let list = config.listName, !list.isEmpty {
                StepRow(label: "List", value: list)
            }
            StepRow(label: "Title", value: config.title.isEmpty ? "—" : config.title, emphasis: true)
            if let notes = config.notes, !notes.isEmpty {
                StepRow(label: "Notes", value: notes)
            }
        }
    }
}

private struct UnavailableScopeBody: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            PhosphorDot(color: Accent.solid, size: 5)
            Text(message)
                .font(TypeScale.channel)
                .foregroundStyle(Accent.solid)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Array chunk helper

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
