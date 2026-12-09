//
//  CloudRecordingManager.swift
//  TalkieAgent
//
//  Account-mediated Cloud Recording state and API transport. Provider
//  configuration never resides in the Agent; it receives only short-lived,
//  object-specific upload capabilities.
//

import Foundation
import Observation
import TalkieKit

private let log = Log(.sync)

@MainActor
@Observable
final class CloudRecordingManager {
    static let shared = CloudRecordingManager()

    private(set) var status: CloudRecordingStatus?
    private(set) var isRefreshing = false
    private(set) var isUpdating = false
    private(set) var localPendingSegmentCount = 0
    private(set) var errorMessage: String?

    private let client = CloudRecordingAPIClient()
    private let uploadQueue = CloudRecordingUploadQueue()
    @ObservationIgnored
    private var retryTask: Task<Void, Never>?
    @ObservationIgnored
    private var isProcessingUploads = false
    @ObservationIgnored
    private var needsUploadProcessing = false

    private init() {
        status = Self.cachedStatus()
        Task { @MainActor [weak self] in
            await self?.refresh()
            await self?.processPendingUploads()
        }
    }

    var isEnabled: Bool {
        status?.enabled == true
    }

    var canChangeEnabledState: Bool {
        !isUpdating && (isEnabled || status?.availability == .available)
    }

    var pendingSegmentCount: Int {
        max(localPendingSegmentCount, status?.pendingSegmentCount ?? 0)
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let nextStatus = try await client.fetchStatus()
            apply(nextStatus)
        } catch {
            errorMessage = error.localizedDescription
            log.warning("Cloud Recording status refresh failed: \(error.localizedDescription)")
        }
    }

    func setEnabled(_ enabled: Bool) async {
        guard !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }

        do {
            let nextStatus = try await client.setEnabled(enabled)
            apply(nextStatus)
            if enabled {
                await processPendingUploads()
            }
        } catch {
            errorMessage = error.localizedDescription
            log.warning("Cloud Recording enrollment update failed: \(error.localizedDescription)")
        }
    }

    func setLocalPendingSegmentCount(_ count: Int) {
        localPendingSegmentCount = max(0, count)
    }

    func reportUploadFailure(_ error: Error) {
        errorMessage = error.localizedDescription
    }

    func reportVerifiedUpload(at date: Date) {
        errorMessage = nil
        guard var nextStatus = status else { return }
        nextStatus.lastSuccessfulUpload = date
        nextStatus.refreshedAt = Date()
        apply(nextStatus)
    }

    func enqueueSegment(
        localSessionID: UUID,
        sessionStartedAt: Date,
        segmentIndex: Int,
        startMs: Int,
        durationMs: Int,
        files: [CloudRecordingCaptureFile]
    ) async {
        do {
            try await uploadQueue.stageAndEnqueue(
                localSessionID: localSessionID,
                sessionStartedAt: sessionStartedAt,
                segmentIndex: segmentIndex,
                startMs: startMs,
                durationMs: durationMs,
                files: files
            )
            await updatePendingCount()
            Task { @MainActor [weak self] in
                await self?.processPendingUploads()
            }
        } catch {
            reportUploadFailure(error)
            log.warning("Cloud Recording could not stage a completed segment: \(error.localizedDescription)")
        }
    }

    func finishSession(localSessionID: UUID, startedAt: Date) async {
        do {
            try await uploadQueue.requestSessionFinish(
                localSessionID: localSessionID,
                startedAt: startedAt
            )
            Task { @MainActor [weak self] in
                await self?.processPendingUploads()
            }
        } catch {
            reportUploadFailure(error)
            log.warning("Cloud Recording could not finish its session: \(error.localizedDescription)")
        }
    }

    func processPendingUploads() async {
        if isProcessingUploads {
            needsUploadProcessing = true
            return
        }
        isProcessingUploads = true
        defer {
            isProcessingUploads = false
            if needsUploadProcessing {
                needsUploadProcessing = false
                Task { @MainActor [weak self] in
                    await self?.processPendingUploads()
                }
            }
        }

        await updatePendingCount()
        let hasFinishRequests = await uploadQueue.hasFinishRequests
        guard localPendingSegmentCount > 0 || hasFinishRequests else {
            return
        }

        retryTask?.cancel()
        retryTask = nil
        do {
            let report = try await uploadQueue.processPending(using: client)
            if let lastVerifiedAt = report.lastVerifiedAt {
                reportVerifiedUpload(at: lastVerifiedAt)
            }
            await updatePendingCount()
            await refresh()
        } catch {
            reportUploadFailure(error)
            await updatePendingCount()
            scheduleRetry()
            log.warning("Cloud Recording retry queue paused: \(error.localizedDescription)")
        }
    }

    private func updatePendingCount() async {
        setLocalPendingSegmentCount(await uploadQueue.pendingSegmentCount)
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            self?.retryTask = nil
            await self?.processPendingUploads()
        }
    }

    private func apply(_ nextStatus: CloudRecordingStatus) {
        status = nextStatus
        errorMessage = nextStatus.lastError
        Self.cache(nextStatus)
    }

    private static func cache(_ status: CloudRecordingStatus) {
        let store = TalkieSharedSettings
        store.set(status.availability.rawValue, forKey: AgentSettingsKey.cloudRecordingAvailability)
        store.set(status.verifiedUsageBytes, forKey: AgentSettingsKey.cloudRecordingVerifiedUsageBytes)
        store.set(status.capBytes, forKey: AgentSettingsKey.cloudRecordingCapBytes)
        store.set(status.pendingSegmentCount, forKey: AgentSettingsKey.cloudRecordingPendingSegmentCount)
        store.set(status.lastSuccessfulUpload, forKey: AgentSettingsKey.cloudRecordingLastSuccessfulUpload)
        store.set(status.lastError, forKey: AgentSettingsKey.cloudRecordingLastError)
        store.set(status.refreshedAt, forKey: AgentSettingsKey.cloudRecordingStatusRefreshedAt)
        store.set(status.enabled, forKey: AgentSettingsKey.cloudRecordingEnabled)
    }

    private static func cachedStatus() -> CloudRecordingStatus? {
        let store = TalkieSharedSettings
        guard let rawAvailability = store.string(
            forKey: AgentSettingsKey.cloudRecordingAvailability
        ), let availability = CloudRecordingAvailability(rawValue: rawAvailability),
        let refreshedAt = store.object(
            forKey: AgentSettingsKey.cloudRecordingStatusRefreshedAt
        ) as? Date else {
            return nil
        }

        return CloudRecordingStatus(
            availability: availability,
            enabled: store.bool(forKey: AgentSettingsKey.cloudRecordingEnabled),
            verifiedUsageBytes: (store.object(
                forKey: AgentSettingsKey.cloudRecordingVerifiedUsageBytes
            ) as? NSNumber)?.int64Value ?? 0,
            capBytes: (store.object(
                forKey: AgentSettingsKey.cloudRecordingCapBytes
            ) as? NSNumber)?.int64Value ?? CloudRecordingPolicy.defaultRemoteCapBytes,
            pendingSegmentCount: store.integer(
                forKey: AgentSettingsKey.cloudRecordingPendingSegmentCount
            ),
            lastSuccessfulUpload: store.object(
                forKey: AgentSettingsKey.cloudRecordingLastSuccessfulUpload
            ) as? Date,
            lastError: store.string(forKey: AgentSettingsKey.cloudRecordingLastError),
            refreshedAt: refreshedAt
        )
    }
}

struct CloudRecordingAPIClient: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchStatus() async throws -> CloudRecordingStatus {
        try await request(path: "api/recording-storage", method: "GET")
    }

    func setEnabled(_ enabled: Bool) async throws -> CloudRecordingStatus {
        try await request(
            path: "api/recording-storage",
            method: "PUT",
            body: ["enabled": enabled]
        )
    }

    func createSession(
        localSessionID: UUID,
        startedAt: Date
    ) async throws -> CloudRecordingServiceSession {
        let response: CloudRecordingCreateSessionResponse = try await request(
            path: "api/recording-sessions",
            method: "POST",
            body: [
                "localSessionId": localSessionID.uuidString.lowercased(),
                "startedAt": Self.formatDate(startedAt),
                "segmentDurationSeconds": Int(CloudRecordingPolicy.segmentDurationSeconds)
            ]
        )
        return response.session
    }

    func declareSegment(
        sessionID: String,
        segmentIndex: Int,
        startMs: Int,
        durationMs: Int,
        files: [CloudRecordingPendingFile]
    ) async throws -> CloudRecordingSegmentDeclaration {
        let objects = files.map { file in
            [
                "id": file.role.rawValue,
                "role": file.role.rawValue,
                "byteCount": file.byteCount,
                "timelineStartMs": file.timelineStartMs ?? startMs,
                "contentType": file.contentType
            ] as [String: Any]
        }
        let response: CloudRecordingDeclareSegmentResponse = try await request(
            path: "api/recording-sessions/\(sessionID)/segments",
            method: "POST",
            body: [
                "segmentIndex": segmentIndex,
                "startMs": startMs,
                "durationMs": durationMs,
                "objects": objects
            ]
        )
        return CloudRecordingSegmentDeclaration(
            objects: response.segment.objects,
            uploads: response.uploads
        )
    }

    func upload(_ file: CloudRecordingPendingFile, using grant: CloudRecordingUploadGrant) async throws {
        guard grant.method == "PUT", let url = URL(string: grant.uploadURL) else {
            throw CloudRecordingClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = grant.method
        for (key, value) in grant.requiredHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (_, response) = try await session.upload(for: request, fromFile: file.localURL)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            throw CloudRecordingClientError.uploadFailed(
                (response as? HTTPURLResponse)?.statusCode ?? -1
            )
        }
    }

    func completeSegment(sessionID: String, segmentIndex: Int) async throws {
        let _: CloudRecordingSegmentResponse = try await request(
            path: "api/recording-sessions/\(sessionID)/segments/\(segmentIndex)/complete",
            method: "POST",
            body: [:]
        )
    }

    func finishSession(sessionID: String) async throws {
        let _: CloudRecordingFinishSessionResponse = try await request(
            path: "api/recording-sessions/\(sessionID)/finish",
            method: "POST",
            body: [:]
        )
    }

    private func request<Response: Decodable>(
        path: String,
        method: String,
        body: [String: Any]? = nil
    ) async throws -> Response {
        guard let token = TalkieSharedKeychain.shared.read(
            account: TalkieSharedKeychain.authSessionTokenAccount
        ), !token.isEmpty else {
            throw CloudRecordingClientError.signedOut
        }
        guard let baseURL = URL(string: TalkieEnvironment.current.apiBaseURL) else {
            throw CloudRecordingClientError.invalidConfiguration
        }

        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw CloudRecordingClientError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let payload = try? JSONDecoder().decode(CloudRecordingErrorResponse.self, from: data)
            throw CloudRecordingClientError.server(
                status: httpResponse.statusCode,
                message: payload?.error ?? "Cloud Recording request failed."
            )
        }

        return try Self.makeDecoder().decode(Response.self, from: data)
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = makeFractionalDateFormatter().date(from: value)
                ?? ISO8601DateFormatter().date(from: value) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date."
            )
        }
        return decoder
    }

    private static func makeFractionalDateFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    private static func formatDate(_ date: Date) -> String {
        makeFractionalDateFormatter().string(from: date)
    }
}

struct CloudRecordingServiceSession: Decodable, Sendable {
    let id: String
}

private struct CloudRecordingCreateSessionResponse: Decodable {
    let session: CloudRecordingServiceSession
}

struct CloudRecordingUploadGrant: Decodable, Sendable {
    let objectID: String
    let method: String
    let uploadURL: String
    let requiredHeaders: [String: String]
    let expiresAt: Date

    enum CodingKeys: String, CodingKey {
        case objectID = "objectId"
        case method
        case uploadURL = "uploadUrl"
        case requiredHeaders
        case expiresAt
    }
}

struct CloudRecordingSegmentDeclaration: Sendable {
    let objects: [CloudRecordingDeclaredObject]
    let uploads: [CloudRecordingUploadGrant]
}

struct CloudRecordingDeclaredObject: Decodable, Sendable {
    enum VerificationStatus: String, Decodable, Sendable {
        case pending
        case verified
        case failed
    }

    let id: String
    let verificationStatus: VerificationStatus
}

private struct CloudRecordingDeclareSegmentResponse: Decodable {
    let segment: CloudRecordingDeclaredSegment
    let uploads: [CloudRecordingUploadGrant]
}

private struct CloudRecordingDeclaredSegment: Decodable {
    let objects: [CloudRecordingDeclaredObject]
}

private struct CloudRecordingSegmentResponse: Decodable {
    let segment: CloudRecordingOpaqueRecord
}

private struct CloudRecordingFinishSessionResponse: Decodable {
    let session: CloudRecordingOpaqueRecord
}

private struct CloudRecordingOpaqueRecord: Decodable {
    let id: String
}

private struct CloudRecordingErrorResponse: Decodable {
    let error: String
}

enum CloudRecordingClientError: LocalizedError {
    case signedOut
    case invalidConfiguration
    case invalidResponse
    case uploadFailed(Int)
    case server(status: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .signedOut:
            return "Sign in to Talkie to use Cloud Recording."
        case .invalidConfiguration:
            return "Talkie Cloud Recording is not configured."
        case .invalidResponse:
            return "Talkie returned an invalid Cloud Recording response."
        case .uploadFailed(let status):
            return "Cloud Recording upload failed (HTTP \(status))."
        case .server(_, let message):
            return message
        }
    }
}
