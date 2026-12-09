//
//  BridgeSettingsSection.swift
//  TalkieAgent
//
//  Agent-owned Mac Bridge status, paired devices, and lifecycle controls.
//

import Foundation
import Observation
import SwiftUI
import TalkieKit

struct BridgeSettingsSection: View {
    @State private var model = BridgeSettingsModel()
    @State private var pairingInbox = BridgePairingInbox.shared

    var body: some View {
        SettingsPageContainer {
            SettingsPageHeader(
                icon: "bolt.horizontal.fill",
                title: "Mac bridge",
                subtitle: "Keep iPhone and iPad connected to this Mac through the Agent-managed bridge.",
                badge: pairingInbox.requests.isEmpty
                    ? nil
                    : (pairingInbox.requests.count == 1 ? "PAIRING REQUEST" : "PAIRING REQUESTS")
            )
        } content: {
            BridgeStatusOverview(model: model)
            if !pairingInbox.requests.isEmpty {
                BridgePendingPairingsList(
                    requests: pairingInbox.requests,
                    onApprove: { id in await model.approve(id) },
                    onReject: { id in await model.reject(id) }
                )
            }
            BridgeDevicesList(devices: model.devices)
            BridgeRuntimeDetails(model: model)
        }
        .task {
            await model.refreshLoop()
        }
    }
}

@MainActor @Observable
private final class BridgeSettingsModel {
    var status: TalkieAgentServerStatus = .stopped
    var health: BridgeHealthSnapshot?
    var devices: [BridgeDeviceSnapshot] = []
    var isRefreshing = false
    var isPerformingAction = false

    var effectiveProcessState: TalkieAgentServerStatus.ProcessState {
        health == nil ? status.processState : .running
    }

    var hasPassingHealth: Bool {
        health != nil || status.lastHealthCheckOk
    }

    var statusLabel: String {
        switch effectiveProcessState {
        case .running where hasPassingHealth: return "Ready"
        case .running: return "Checking"
        case .starting: return "Starting"
        case .degraded: return "Degraded"
        case .error: return "Error"
        case .stopped: return "Stopped"
        }
    }

    var ownsBridgeProcess: Bool {
        status.pid != nil
    }

    func refreshLoop() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(3))
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        status = TalkieAgentServerSupervisor.shared.currentStatus
        async let refreshedHealth = Self.fetchHealth()
        async let refreshedDevices = Self.readDevices()
        health = await refreshedHealth
        devices = await refreshedDevices
        status = TalkieAgentServerSupervisor.shared.currentStatus
    }

    func start() async {
        guard !isPerformingAction else { return }
        isPerformingAction = true
        defer { isPerformingAction = false }
        await TalkieAgentServerSupervisor.shared.start()
        await refresh()
    }

    func stop() async {
        guard !isPerformingAction, ownsBridgeProcess else { return }
        isPerformingAction = true
        defer { isPerformingAction = false }
        await TalkieAgentServerSupervisor.shared.stop()
        await refresh()
    }

    func restart() async {
        guard !isPerformingAction, ownsBridgeProcess else { return }
        isPerformingAction = true
        defer { isPerformingAction = false }
        await TalkieAgentServerSupervisor.shared.restart()
        await refresh()
    }

    func approve(_ deviceID: String) async {
        _ = await TalkieAgentServerSupervisor.shared.approvePairing(deviceID)
        await refresh()
    }

    func reject(_ deviceID: String) async {
        _ = await TalkieAgentServerSupervisor.shared.rejectPairing(deviceID)
        await refresh()
    }

    @concurrent
    private static func fetchHealth() async -> BridgeHealthSnapshot? {
        guard let url = URL(string: "http://127.0.0.1:\(TalkieNetworkPorts.gateway)/health") else {
            return nil
        }

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 2
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse,
                  response.statusCode == 200 else {
                return nil
            }
            return try JSONDecoder().decode(BridgeHealthSnapshot.self, from: data)
        } catch {
            return nil
        }
    }

    @concurrent
    private static func readDevices() async -> [BridgeDeviceSnapshot] {
        let registryURL = TalkieEnvironment.current.appSupportDirectory
            .appending(path: "Bridge", directoryHint: .isDirectory)
            .appending(path: ".config", directoryHint: .isDirectory)
            .appending(path: "devices.json")

        guard let data = try? Data(contentsOf: registryURL),
              let registry = try? JSONDecoder().decode(BridgeDeviceRegistry.self, from: data) else {
            return []
        }
        return registry.devices
    }
}

private struct BridgeStatusOverview: View {
    let model: BridgeSettingsModel

    private var tint: Color {
        switch model.effectiveProcessState {
        case .running where model.hasPassingHealth: return SemanticColor.success
        case .running, .starting: return SemanticColor.info
        case .degraded: return SemanticColor.warning
        case .error: return SemanticColor.error
        case .stopped: return AgentTheme.textMuted
        }
    }

    private var icon: String {
        switch model.effectiveProcessState {
        case .running where model.hasPassingHealth: return "bolt.horizontal.fill"
        case .running, .starting: return "bolt.horizontal"
        case .degraded: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .stopped: return "bolt.slash"
        }
    }

    private var title: String {
        switch model.effectiveProcessState {
        case .running where model.hasPassingHealth:
            return "Ready — \(model.devices.count) paired \(model.devices.count == 1 ? "device" : "devices")"
        case .running: return "Bridge is checking its connection"
        case .starting: return "Starting Mac Bridge"
        case .degraded: return "Mac Bridge needs attention"
        case .error: return "Mac Bridge could not start"
        case .stopped: return "Mac Bridge is off"
        }
    }

    private var detail: String {
        switch model.effectiveProcessState {
        case .running where model.hasPassingHealth:
            return model.devices.isEmpty
                ? "Pair a device from Talkie on iPhone or iPad."
                : ""
        case .running:
            return "The process is running while Agent verifies bridge health."
        case .starting:
            return "Agent is launching the bridge and waiting for its health check."
        case .degraded:
            return model.status.lastError ?? "The bridge is running, but its latest health check failed."
        case .error:
            return model.status.lastError ?? "Check the runtime details below, then try starting the bridge again."
        case .stopped:
            return "Start the bridge to make this Mac available to paired Talkie devices."
        }
    }

    var body: some View {
        SettingsCard(title: "Status") {
            HStack(alignment: .top, spacing: OpsSpacing.xl) {
                Image(systemName: icon)
                    .font(OpsType.ui(OpsSize.xl, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: OpsSpacing.sm) {
                    Text(title)
                        .font(SettingsType.sectionTitle)
                        .foregroundStyle(OpsInk.ink)

                    if !detail.isEmpty {
                        Text(detail)
                            .font(SettingsType.caption)
                            .foregroundStyle(OpsInk.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: OpsSpacing.lg)

                BridgeLifecycleControls(model: model)
            }
        }
    }
}

private struct BridgeLifecycleControls: View {
    let model: BridgeSettingsModel

    var body: some View {
        HStack(spacing: OpsSpacing.sm) {
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task { await model.refresh() }
            }
            .settingsRoutineAction()
            .disabled(model.isRefreshing || model.isPerformingAction)

            switch model.effectiveProcessState {
            case .stopped, .error:
                Button("Start Bridge", systemImage: "play.fill") {
                    Task { await model.start() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isPerformingAction)

            case .running where model.ownsBridgeProcess, .degraded where model.ownsBridgeProcess:
                Menu("Manage", systemImage: "ellipsis.circle") {
                    Button("Restart Bridge", systemImage: "arrow.clockwise") {
                        Task { await model.restart() }
                    }
                    Button("Stop Bridge", systemImage: "stop.fill", role: .destructive) {
                        Task { await model.stop() }
                    }
                }
                .menuStyle(.borderlessButton)
                .disabled(model.isPerformingAction)

            case .starting:
                ProgressView()
                    .controlSize(.small)

            default:
                EmptyView()
            }
        }
        .controlSize(.small)
    }
}

private struct BridgeRuntimeDetails: View {
    let model: BridgeSettingsModel

    private var address: String {
        guard let hostname = model.health?.hostname,
              let port = model.health?.port else {
            return "127.0.0.1:\(TalkieNetworkPorts.gateway)"
        }
        return "\(hostname):\(port)"
    }

    private var processLabel: String {
        if let pid = model.status.pid { return "PID \(pid)" }
        if model.effectiveProcessState == .running { return "Adopted process" }
        return "Not running"
    }

    private var uptimeLabel: String {
        guard let uptime = model.status.uptime else { return "—" }
        let totalMinutes = max(0, Int(uptime) / 60)
        let days = totalMinutes / 1_440
        let hours = (totalMinutes % 1_440) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    var body: some View {
        SettingsCard {
            DisclosureGroup("Connection details") {
                Grid(horizontalSpacing: OpsSpacing.xxxl, verticalSpacing: OpsSpacing.lg) {
                    GridRow {
                        BridgeRuntimeValue(label: "Address", value: address, monospaced: true)
                        BridgeRuntimeValue(label: "Process", value: processLabel, monospaced: true)
                    }
                    GridRow {
                        BridgeRuntimeValue(label: "Mode", value: model.health?.mode?.capitalized ?? "Nearby")
                        BridgeRuntimeValue(label: "Uptime", value: uptimeLabel, monospaced: true)
                    }
                    GridRow {
                        BridgeRuntimeValue(label: "Pairing", value: model.health?.pairingReady == true ? "Ready" : "Not ready")
                        BridgeRuntimeValue(label: "Ownership", value: model.ownsBridgeProcess ? "Managed by Agent" : (model.effectiveProcessState == .running ? "External process" : "Not running"))
                    }
                    GridRow {
                        BridgeRuntimeValue(
                            label: "Health check",
                            value: model.hasPassingHealth ? "Passing" : "Pending"
                        )
                        BridgeRuntimeValue(
                            label: "Restarts",
                            value: "\(model.status.restartCount)",
                            monospaced: true
                        )
                    }
                }
                .padding(.top, OpsSpacing.lg)
            }
            .font(SettingsType.rowTitle)
            .tint(AgentTheme.textSecondary)
        }
    }
}

private struct BridgeRuntimeValue: View {
    let label: String
    let value: String
    var monospaced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(SettingsType.caption)
                .foregroundStyle(OpsInk.dim)
            Text(value)
                .font(monospaced ? SettingsType.technical : SettingsType.body)
                .foregroundStyle(OpsInk.ink)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BridgePendingPairingsList: View {
    let requests: [BridgePairingInbox.Request]
    let onApprove: (String) async -> Void
    let onReject: (String) async -> Void
    @State private var busyDeviceIDs: Set<String> = []

    var body: some View {
        SettingsCard(title: requests.count == 1 ? "PAIRING REQUEST" : "PAIRING REQUESTS") {
            VStack(alignment: .leading, spacing: OpsSpacing.lg) {
                ForEach(requests) { request in
                    pendingRow(request)
                    if request.id != requests.last?.id {
                        OpsDivider(color: OpsHairline.subtle)
                    }
                }
            }
        }
    }

    private func pendingRow(_ request: BridgePairingInbox.Request) -> some View {
        let isBusy = busyDeviceIDs.contains(request.deviceId)

        return HStack(alignment: .top, spacing: OpsSpacing.md) {
            Image(systemName: "iphone.badge.plus")
                .font(OpsType.ui(OpsSize.base, weight: .medium))
                .foregroundStyle(AgentTheme.accent)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 4) {
                Text(request.name)
                    .font(SettingsType.rowTitle)
                    .foregroundStyle(OpsInk.ink)

                Text(detailLine(for: request))
                    .font(SettingsType.caption)
                    .foregroundStyle(OpsInk.muted)
                    .fixedSize(horizontal: false, vertical: true)

                Text(shortDeviceID(request.deviceId))
                    .font(SettingsType.technical)
                    .foregroundStyle(OpsInk.dim)
                    .textSelection(.enabled)
            }

            Spacer(minLength: OpsSpacing.lg)

            HStack(spacing: OpsSpacing.sm) {
                Button("Decline", role: .cancel) {
                    respond(request.deviceId, action: onReject)
                }
                .settingsRoutineAction()
                .disabled(isBusy)

                Button("Approve") {
                    respond(request.deviceId, action: onApprove)
                }
                .buttonStyle(.borderedProminent)
                .tint(AgentTheme.accent)
                .disabled(isBusy)
            }
            .controlSize(.small)
        }
        .padding(.vertical, OpsSpacing.sm)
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

    private func shortDeviceID(_ deviceID: String) -> String {
        let compact = deviceID.replacing("talkie-", with: "")
        if compact.count <= 18 { return compact }
        return "\(compact.prefix(8))…\(compact.suffix(6))"
    }

    private func respond(_ deviceID: String, action: @escaping (String) async -> Void) {
        busyDeviceIDs.insert(deviceID)
        Task {
            await action(deviceID)
            busyDeviceIDs.remove(deviceID)
        }
    }
}

private struct BridgeDevicesList: View {
    let devices: [BridgeDeviceSnapshot]

    var body: some View {
        SettingsCard(title: "Paired devices") {
            if devices.isEmpty {
                HStack(spacing: OpsSpacing.lg) {
                    Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                        .font(OpsType.ui(OpsSize.xl))
                        .foregroundStyle(OpsInk.dim)
                        .frame(width: 42)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("No paired devices")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(OpsInk.ink)
                        Text("Open Talkie on iPhone or iPad and choose this Mac to begin pairing.")
                            .font(SettingsType.body)
                            .foregroundStyle(OpsInk.muted)
                    }
                }
                .padding(.vertical, OpsSpacing.sm)
            } else {
                ForEach(devices) { device in
                    HStack(spacing: OpsSpacing.md) {
                        Image(systemName: "iphone.gen3")
                            .font(OpsType.ui(OpsSize.base, weight: .medium))
                            .foregroundStyle(AgentTheme.textSecondary)
                            .frame(width: 26)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.name)
                                .font(SettingsType.rowTitle)
                                .foregroundStyle(OpsInk.ink)
                            Text(device.lastSeenLabel)
                                .font(SettingsType.caption)
                                .foregroundStyle(OpsInk.muted)
                        }

                        Spacer()

                        Text("Paired")
                            .font(SettingsType.caption)
                            .foregroundStyle(AgentTheme.textSecondary)
                    }
                    .padding(.vertical, OpsSpacing.sm)

                    if device.id != devices.last?.id {
                        OpsDivider(color: OpsHairline.subtle)
                    }
                }
            }
        }
    }
}

private struct BridgeHealthSnapshot: Decodable, Sendable {
    let hostname: String?
    let port: Int?
    let mode: String?
    let pairingReady: Bool?
}

private struct BridgeDeviceRegistry: Decodable, Sendable {
    let devices: [BridgeDeviceSnapshot]

    private enum CodingKeys: String, CodingKey {
        case devices
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        devices = try container.decodeIfPresent([BridgeDeviceSnapshot].self, forKey: .devices) ?? []
    }
}

private struct BridgeDeviceSnapshot: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let lastSeen: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case lastSeen
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? "unknown-device"
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Talkie Device"
        lastSeen = try container.decodeIfPresent(String.self, forKey: .lastSeen)
    }

    var lastSeenLabel: String {
        guard let lastSeen,
              let date = ISO8601DateFormatter().date(from: lastSeen) else {
            return "Paired with this Mac"
        }
        return "Last seen \(date.formatted(.relative(presentation: .named)))"
    }
}
