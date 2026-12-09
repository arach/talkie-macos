//
//  DesignShowcase.swift
//  TalkieKit
//
//  Visual exercise of the Scope tokens + components. Not shipped — its
//  only consumer is the Xcode preview / DesignMode harness. Edit and
//  re-preview to dial values.
//

import SwiftUI

/// Standalone preview surface that exercises every Scope primitive on
/// a single panel. Open this file in Xcode to see live rendering.
public struct DesignShowcase: View {
    public init() {}

    public var body: some View {
        ZStack {
            Surface.canvas.ignoresSafeArea()
            GraticuleBackground(pitch: 48, color: Accent.faint, opacity: 0.40)

            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    headerSection
                    cardsSection
                    panelSection
                    inkSection
                    edgeSection
                    typeSection
                }
                .padding(40)
            }
        }
        .frame(minWidth: 720, minHeight: 800)
    }

    // MARK: Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Eyebrow("Scope · Cream Phosphor")
            Text("Lab instrument vocabulary.")
                .font(TypeScale.display(size: 36, weight: .regular))
                .foregroundStyle(Ink.primary)
            Text("Tokens and primitives ported from the usetalkie.com homepage. Layered on top of the existing TalkieTheme — not a replacement.")
                .font(.system(size: 14))
                .foregroundStyle(Ink.muted)
                .frame(maxWidth: 520, alignment: .leading)
            Separator()
                .padding(.top, 12)
        }
    }

    // MARK: Cards

    private var cardsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Eyebrow("Capture Modes")
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)],
                spacing: 16
            ) {
                CaptureCard(
                    eyebrow: "Capture",
                    channel: "CH-01",
                    title: "Catch it before it changes.",
                    copy: "Record on iPhone, Watch, or Mac. Transcript stays in one place."
                )
                CaptureCard(
                    eyebrow: "Dictation",
                    channel: "CH-02",
                    title: "Speak straight into the work.",
                    copy: "Hotkey on Mac. Dictate into whatever app you’re already in."
                )
            }
        }
    }

    // MARK: Dark panel embedded in cream page

    private var panelSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Agent Handoff")
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(DarkPanel.bg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(DarkPanel.Edge.normal, lineWidth: 1)
                    )
                GraticuleBackground(pitch: 24, color: DarkPanel.traceFaint, opacity: 0.55)
                    .mask(RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 0) {
                    panelHeader
                    Spacer()
                    panelFooter
                }
                .padding(.vertical, 10)
            }
            .frame(height: 180)
            .shadow(color: .black.opacity(0.18), radius: 30, y: 18)
        }
    }

    private var panelHeader: some View {
        HStack(spacing: 8) {
            PhosphorDot(color: DarkPanel.trace, size: 6)
            Text("Running · AG-01 / voice.in")
                .font(TypeScale.chrome)
                .foregroundStyle(DarkPanel.inkFaint)
            Spacer()
            Text("Spec · on  10.23AM · mono")
                .font(TypeScale.chrome)
                .foregroundStyle(DarkPanel.inkSubtle)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DarkPanel.Edge.faint).frame(height: 1)
        }
    }

    private var panelFooter: some View {
        HStack {
            Text("· Trig · live · signal path · local only")
                .font(TypeScale.chrome)
                .foregroundStyle(DarkPanel.inkFaint)
            Spacer()
            Text("Scout · Codex · handoff ·")
                .font(TypeScale.chrome)
                .foregroundStyle(DarkPanel.inkSubtle)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .overlay(alignment: .top) {
            Rectangle().fill(DarkPanel.Edge.faint).frame(height: 1)
        }
    }

    // MARK: Ink ramp

    private var inkSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Ink Ramp")
            VStack(alignment: .leading, spacing: 4) {
                Text("Primary — headline / highest contrast").foregroundStyle(Ink.primary)
                Text("Dim — subhead / body lead").foregroundStyle(Ink.dim)
                Text("Muted — paragraph body").foregroundStyle(Ink.muted)
                Text("Faint — captions / secondary").foregroundStyle(Ink.faint)
                Text("Subtle — metadata / chrome").foregroundStyle(Ink.subtle)
            }
            .font(.system(size: 13))
        }
    }

    // MARK: Edge ramp

    private var edgeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Edge Ramp")
            HStack(spacing: 12) {
                edgeSwatch("strong", color: Stroke.strong)
                edgeSwatch("normal", color: Stroke.normal)
                edgeSwatch("faint",  color: Stroke.faint)
                edgeSwatch("subtle", color: Stroke.subtle)
            }
        }
    }

    private func edgeSwatch(_ label: String, color: Color) -> some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 6)
                .stroke(color, lineWidth: 1)
                .frame(width: 110, height: 60)
            ChannelLabel(label)
        }
    }

    // MARK: Type specimens

    private var typeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Type Specimens")
            VStack(alignment: .leading, spacing: 8) {
                Text("· Eyebrow 10pt mono semibold")
                    .font(TypeScale.eyebrow)
                    .foregroundStyle(Accent.solid)
                HStack(spacing: 10) {
                    ChannelLabel("CH-01")
                    ChannelLabel("AG-01")
                    ChannelLabel("U1")
                    ChannelLabel("Run", color: Accent.solid)
                }
                Text("CHROME · 8pt mono · TECHNICAL METADATA")
                    .font(TypeScale.chrome)
                    .foregroundStyle(Ink.faint)
            }
        }
    }
}

// MARK: - Capture card (homepage parity)

private struct CaptureCard: View {
    let eyebrow: String
    let channel: String
    let title: String
    let copy: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Surface.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Stroke.normal, lineWidth: 1)
                )
            GraticuleBackground(pitch: 24, color: Accent.faint, opacity: 0.50)
                .mask(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    HStack(spacing: 10) {
                        amberSquare
                        Text(eyebrow)
                            .font(TypeScale.channel)
                            .foregroundStyle(Ink.faint)
                    }
                    Spacer()
                    Text(channel)
                        .font(TypeScale.channel)
                        .foregroundStyle(Ink.subtle)
                }

                Rectangle().fill(Stroke.subtle).frame(height: 1)

                Text(title)
                    .font(TypeScale.display(size: 18, weight: .regular))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(2)

                Text(copy)
                    .font(.system(size: 13))
                    .foregroundStyle(Ink.muted)
                    .lineLimit(3)

                HStack(spacing: 4) {
                    Text("Explore")
                        .font(TypeScale.channel)
                        .foregroundStyle(Ink.faint)
                    Text("→")
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.faint)
                }
                .padding(.top, 4)
            }
            .padding(18)
        }
        .frame(minHeight: 200)
    }

    private var amberSquare: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Accent.wash)
            .frame(width: 30, height: 30)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Stroke.normal, lineWidth: 1)
            )
            .overlay(
                Image(systemName: "mic.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Accent.solid)
            )
    }
}

#Preview("Scope Showcase") {
    DesignShowcase()
}
