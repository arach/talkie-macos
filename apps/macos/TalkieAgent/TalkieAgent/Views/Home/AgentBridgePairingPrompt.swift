//
//  AgentBridgePairingPrompt.swift
//  TalkieAgent
//
//  In-flight Mac Bridge pairing banner for Agent Home. The system alert
//  can be skipped; this stays on every Agent surface until the request
//  is approved or declined.
//

import SwiftUI
import TalkieKit

struct AgentBridgePairingPrompt: View {
    @State private var inbox = BridgePairingInbox.shared
    @State private var busyDeviceIDs: Set<String> = []

    var body: some View {
        if !inbox.requests.isEmpty {
            VStack(alignment: .leading, spacing: OpsSpacing.sm) {
                ForEach(Array(inbox.requests.prefix(2))) { request in
                    requestCard(request)
                }

                if inbox.requests.count > 2 {
                    Text("+\(inbox.requests.count - 2) more in Mac Bridge settings")
                        .font(OpsType.ui(OpsSize.xs, weight: .medium))
                        .foregroundStyle(OpsInk.muted)
                        .padding(.leading, 4)
                }
            }
            .frame(maxWidth: 640)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func requestCard(_ request: BridgePairingInbox.Request) -> some View {
        let isBusy = busyDeviceIDs.contains(request.deviceId)

        return HStack(alignment: .top, spacing: OpsSpacing.lg) {
            Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                .font(OpsType.ui(OpsSize.lg, weight: .semibold))
                .foregroundStyle(AgentTheme.accent)
                .frame(width: 40, height: 40)
                .background(OpsSurface.tintFill(AgentTheme.accent), in: .rect(cornerRadius: OpsRadius.standard))

            VStack(alignment: .leading, spacing: 4) {
                Text("Pair \(request.name)?")
                    .font(OpsType.ui(OpsSize.sm, weight: .semibold))
                    .foregroundStyle(OpsInk.ink)

                Text(detailLine(for: request))
                    .font(OpsType.ui(OpsSize.xs))
                    .foregroundStyle(OpsInk.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: OpsSpacing.lg)

            HStack(spacing: OpsSpacing.sm) {
                Button("Decline", role: .cancel) {
                    respond(to: request, action: "reject")
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)

                Button("Approve") {
                    respond(to: request, action: "approve")
                }
                .buttonStyle(.borderedProminent)
                .tint(AgentTheme.accent)
                .disabled(isBusy)

                Button("Devices", systemImage: "arrow.right") {
                    AgentHomeController.shared.showBridgeSettings()
                }
                .buttonStyle(.borderless)
                .help("Open Mac Bridge settings")
            }
            .controlSize(.small)
        }
        .padding(14)
        .background(.regularMaterial, in: .rect(cornerRadius: OpsRadius.card))
        .overlay {
            RoundedRectangle(cornerRadius: OpsRadius.card, style: .continuous)
                .stroke(OpsHairline.standard, lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.18), radius: 18, y: 8)
    }

    private func detailLine(for request: BridgePairingInbox.Request) -> String {
        var parts: [String] = []
        if request.isExistingDevice {
            parts.append("Already paired. This request refreshes Mac Bridge access.")
        } else {
            parts.append("New device asking for Mac Bridge on this Mac.")
        }
        if let requestedAt = request.requestedAt {
            parts.append("Requested \(TalkieDate.relativeCompact(requestedAt)).")
        }
        return parts.joined(separator: " ")
    }

    private func respond(to request: BridgePairingInbox.Request, action: String) {
        busyDeviceIDs.insert(request.deviceId)
        Task {
            let succeeded: Bool
            if action == "approve" {
                succeeded = await TalkieAgentServerSupervisor.shared.approvePairing(request.deviceId)
            } else {
                succeeded = await TalkieAgentServerSupervisor.shared.rejectPairing(request.deviceId)
            }
            if !succeeded {
                AgentHomeController.shared.showBridgeSettings()
            }
            busyDeviceIDs.remove(request.deviceId)
        }
    }
}
